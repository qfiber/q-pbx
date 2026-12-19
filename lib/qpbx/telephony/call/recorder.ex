defmodule QPBX.Telephony.Call.Recorder do
  @moduledoc """
  Recording on a call (`QPBX.Core.RecordingPolicies`), for the call process. When a dial
  starts, the rule for it is settled (the extension called, the calling one, the route, the
  tenant; only with the plan's `recording` feature): `always` records from the moment the call
  is connected; `on_demand` binds `*1` on both sides (FreeSWITCH `bind_meta_app`, which must be
  set before the bridge) to a CUSTOM `qpbx::record` event that starts or stops it; the API does
  the same. Each stretch recorded is one MP3 file in the private temporary folder, stored by
  `QPBX.Telephony.Recordings.store/2` when the call ends. A ring group's step knows each
  member's rule; the one that applies is the answering member's, read from its leg
  (`qpbx_callee`) when the call connects (*1 is bound beforehand if any member is on demand).

  An emergency call is recorded only when the platform allows it (`Call.Emergency`).

  State in the call: `rec: %{mode, members, bound, current: nil | %{path, started_at}, done:
  [...]}`; `members` (a ring group's step, until it connects): `%{number => mode, :other =>
  mode}`.
  """
  require Logger
  alias QPBX.Storage
  alias QPBX.Telephony.{Cache, Media, Recordings}
  alias QPBX.Telephony.Call.{Emergency, Trail}
  alias QPBX.Telephony.ESL.Connection

  @doc "Before a dial: the rule for it, and *1 bound when it is (or a ring group member's is) on demand."
  def prepare(%{tenant_id: tid} = s, action) when is_binary(tid) do
    unrecorded? = Emergency.unrecorded?(s, action)
    # A recorded call sent on to an emergency number stops here.
    s = if unrecorded?, do: stop(s), else: s
    rec = s.rec || %{mode: nil, bound: false, current: nil, done: []}
    {mode, members} = if unrecorded?, do: {"never", nil}, else: modes(tid, s, action)
    rec = rec |> Map.put(:mode, mode) |> Map.put(:members, members)
    on_demand = mode == "on_demand" or (is_map(members) and "on_demand" in Map.values(members))

    rec =
      if on_demand and not rec.bound do
        # "i": run at once (inline); otherwise FreeSWITCH queues it until the bridge lets go,
        # seconds later.
        for {listen, respond} <- [{"a", "si"}, {"b", "oi"}],
            do:
              Connection.execute(
                s.call.uuid,
                "bind_meta_app",
                # A CUSTOM event (without Event-Name the subclass is not one).
                "1 #{listen} #{respond} event::Event-Name=CUSTOM,Event-Subclass=qpbx::record",
                Ecto.UUID.generate()
              )

        %{rec | bound: true}
      else
        rec
      end

    %{s | rec: rec}
  end

  def prepare(s, _action), do: s

  @doc """
  Connected (`event`: the bridge): an `always` call starts recording. A ring group's step
  first takes the rule of the member that answered.
  """
  def connected(%{rec: %{members: members} = rec} = s, event) when is_map(members) do
    mode = Map.get(members, answering(event), members[:other])
    connected(%{s | rec: %{rec | mode: mode, members: nil}}, event)
  end

  def connected(%{rec: %{mode: "always", current: nil}} = s, _event), do: start(s)
  def connected(s, _event), do: s

  @doc "The extension number on the leg that answered (set on each phone's leg by the router)."
  def answering(event) do
    with b when is_binary(b) <- event["Other-Leg-Unique-ID"] || event["Bridge-B-Unique-ID"],
         {:ok, v} when is_binary(v) <- Connection.api(b, "uuid_getvar #{b} qpbx_callee") do
      String.trim(v)
    else
      _ -> nil
    end
  end

  @doc """
  *1 or the API: starts or stops (on demand only; `always` cannot be stopped). A press reaches
  both sides' bindings (the keys pass through the bridge), so a second toggle within two
  seconds of the last is the same press and ignored.
  """
  def toggle(%{rec: %{mode: "on_demand"} = rec} = s) do
    now = System.monotonic_time(:millisecond)

    # Monotonic time can be negative: no earlier toggle is nil, not a number.
    last = Map.get(rec, :toggled)

    if last && now - last < 2_000 do
      s
    else
      s = %{s | rec: Map.put(rec, :toggled, now)}
      if rec.current, do: stop(s), else: start(s)
    end
  end

  def toggle(s), do: s

  @doc "Starts recording, unless it may carry an emergency call (`Call.Emergency`)."
  def start(%{rec: %{current: nil}} = s),
    do: if(Emergency.unrecorded?(s, s.action || %{}), do: s, else: record(s))

  def start(s), do: s

  @doc "One of the call's extensions is on an emergency call now: stops, unless those are recorded."
  def protect(s), do: if(Emergency.unrecorded?(s, s.action || %{}), do: stop(s), else: s)

  # sobelow_skip ["Traversal.FileModule"]
  # The folder is the configured temporary one; the file name a fresh UUID.
  defp record(%{rec: rec} = s) do
    path = Path.join(Storage.temp_dir(), "call-#{Ecto.UUID.generate()}.mp3")
    File.mkdir_p!(Storage.temp_dir())

    case record(s.call.uuid, path, 2) do
      :ok ->
        Logger.info("call #{s.call.uuid}: recording")
        s = %{s | rec: %{rec | current: %{path: path, started_at: DateTime.utc_now()}}}
        Trail.add(s, %{type: "recording"})

      {:error, why} ->
        Logger.error("call #{s.call.uuid}: recording did not start: #{inspect(why)}")
        s
    end
  end

  # uuid_record, then a check that the recording is attached to the call (FreeSWITCH lists it
  # among the channel's media bugs). Once a start was accepted but nothing was ever written;
  # this tries again and logs what FreeSWITCH said.
  defp record(uuid, path, tries) do
    with {:ok, "+OK" <> _} <- Connection.api(uuid, "uuid_record #{uuid} start #{path}"),
         {:ok, bugs} <- Connection.api(uuid, "uuid_buglist #{uuid}"),
         true <- String.contains?(bugs, path) || {:missing, bugs} do
      :ok
    else
      {:missing, bugs} when tries > 1 ->
        Logger.warning(
          "call #{uuid}: recording accepted but not attached, again: #{inspect(bugs)}"
        )

        record(uuid, path, tries - 1)

      other ->
        {:error, other}
    end
  end

  def stop(%{rec: %{current: %{path: path} = cur} = rec} = s) do
    Connection.api(s.call.uuid, "uuid_record #{s.call.uuid} stop #{path}")

    Trail.add(%{s | rec: %{rec | current: nil, done: [cur | rec.done]}}, %{
      type: "recording_stopped"
    })
  end

  def stop(s), do: s

  def recording?(%{rec: %{current: %{}}}), do: true
  def recording?(_), do: false

  @doc "The call ended: every stretch recorded is stored (in the background)."
  def finish(%{rec: %{} = rec} = s) do
    parts = if rec.current, do: [rec.current | rec.done], else: rec.done

    if parts != [] do
      info = %{
        tenant_id: s.tenant_id,
        call_id: s.call.uuid,
        direction: s.direction,
        from: s.call.caller,
        to: s.call.destination,
        extension_ids:
          Enum.uniq(Enum.reject([s.caller_ext && s.caller_ext.id | s.rung], &is_nil/1)),
        format: "mp3"
      }

      media = s.call[:media]
      Task.start(fn -> Enum.each(Enum.reverse(parts), &keep(&1, info, media)) end)
    end

    s
  end

  def finish(s), do: s

  defp keep(part, info, media) do
    Media.written(media, part.path)

    with :ok <- Media.pull(media, part.path),
         {:ok, _} <- Recordings.store(part.path, Map.put(info, :started_at, part.started_at)) do
      :ok
    else
      other -> Logger.warning("call #{info.call_id}: recording not kept: #{inspect(other)}")
    end
  end

  # The rule for this dial, `{mode, nil}`; a ring group's step: `{"never", members}` until it
  # connects. "never" without the plan's recording feature.
  defp modes(tid, s, action) do
    case Cache.tenant(tid) do
      %{tenant: tenant, recording: policies} ->
        if QPBX.Core.plan_feature?(tenant, "recording"),
          do: rules(policies, s, action),
          else: {"never", nil}

      _ ->
        {"never", nil}
    end
  end

  defp rules(policies, s, action) do
    caller = s.caller_ext && s.caller_ext.id
    route = get_in(action, [:trunk_call, :route_id])
    rule = &QPBX.Core.recording_mode_for(policies, &1, caller, route)

    case action[:ring_exts] do
      %{} = exts when map_size(exts) > 0 ->
        members = Map.new(exts, fn {number, id} -> {number, rule.(id)} end)
        {"never", Map.put(members, :other, rule.(nil))}

      _ ->
        {rule.(action[:ext_id]), nil}
    end
  end
end
