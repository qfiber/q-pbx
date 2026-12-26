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

  What the other party hears before the call is connected, an announcement (`announcement/1`) or
  an extension's message to whoever it calls (`answered_leg/1`), is recorded on their own
  channel as it plays, when the call is or may be one always recorded, and joined in front of the
  recording (#99). Files no recording took are removed when the call ends.

  An emergency call is recorded only when the platform allows it (`Call.Emergency`).

  State in the call: `rec: %{mode, members, bound, current: nil | %{path, started_at, heard}, done:
  [...], playing, heard, legs}`; `playing`: the announcement's file while it plays; `heard`: files
  of what was played so far; `legs`: files the legs of dials write; `members` (a ring group's step, until it connects): `%{number => mode, :other =>
  mode}`.
  """
  require Logger
  alias QPBX.Storage
  alias QPBX.Telephony.{Cache, Media, Recordings}
  alias QPBX.Telephony.Call.{Emergency, Trail}
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Recordings.Mp3

  @none %{
    mode: nil,
    bound: false,
    current: nil,
    done: [],
    playing: nil,
    heard: [],
    legs: []
  }

  @doc """
  An announcement is about to play: `{applications before it, s}`. Whom the call reaches is not
  known yet: it is recorded when any rule of the company records every call.
  """
  def announcement(s) do
    if s.rec[:current] == nil and any_always?(s.tenant_id) and
         not Emergency.unrecorded?(s, s.action || %{}) do
      path = new_file()
      rec = s.rec || @none
      {[{"record_session", path}], %{s | rec: %{rec | playing: path, heard: rec.heard ++ [path]}}}
    else
      {[], s}
    end
  end

  @doc "The announcement ended."
  def announcement_ended(%{rec: %{playing: path} = rec} = s) when is_binary(path) do
    Connection.api(s.call.uuid, "uuid_record #{s.call.uuid} stop #{path}")
    %{s | rec: %{rec | playing: nil}}
  end

  def announcement_ended(s), do: s

  defp any_always?(tid) do
    case Cache.tenant(tid) do
      %{tenant: tenant, recording: %{tenant: mode, extensions: exts, routes: routes}} ->
        QPBX.Core.plan_feature?(tenant, "recording") and
          "always" in [mode | Map.values(exts) ++ Map.values(routes)]

      _ ->
        false
    end
  end

  @doc "Whether whoever answers this dial is recorded from the start: its rule, or a recording under way."
  def recorded?(%{tenant_id: tid} = s, action),
    do:
      is_binary(tid) and not Emergency.unrecorded?(s, action) and
        (recording?(s) or match?({"always", _}, modes(tid, s, action)))

  @doc """
  `{variables, s}` for a leg that plays a message to whoever answers, before connecting: it records
  itself from its answer, to its own file (several may answer). FreeSWITCH runs every variable
  whose name starts with `execute_on_answer`; that name alone is the minutes' cap
  (`Call.Limits.limit_duration/2`).
  """
  def answered_leg(s) do
    path = new_file()
    rec = s.rec || @none

    {",execute_on_answer_heard=record_session:#{path},qpbx_heard=#{path}",
     %{s | rec: %{rec | legs: [path | rec.legs]}}}
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The folder is the configured temporary one; the file name a fresh UUID.
  defp new_file do
    File.mkdir_p!(Storage.temp_dir())
    Path.join(Storage.temp_dir(), "call-#{Ecto.UUID.generate()}.mp3")
  end

  @doc "Before a dial: the rule for it, and *1 bound when it is (or a ring group member's is) on demand."
  def prepare(%{tenant_id: tid} = s, action) when is_binary(tid) do
    unrecorded? = Emergency.unrecorded?(s, action)
    # A recorded call sent on to an emergency number stops here.
    s = if unrecorded?, do: stop(s), else: s
    rec = s.rec || @none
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
  def connected(s, event) do
    under_way? = recording?(s)
    s |> announcement_ended() |> begin(event) |> leg_heard(event, under_way?)
  end

  defp begin(%{rec: %{members: members} = rec} = s, event) when is_map(members) do
    mode = Map.get(members, answering(event), members[:other])
    begin(%{s | rec: %{rec | mode: mode, members: nil}}, event)
  end

  defp begin(%{rec: %{mode: "always", current: nil}} = s, _event) do
    case start(s) do
      %{rec: %{current: %{} = cur} = rec} = s ->
        %{s | rec: %{rec | current: %{cur | heard: rec.heard}, heard: []}}

      s ->
        s
    end
  end

  defp begin(s, _event), do: s

  # What the leg that answered heard before: its own recording ends here, whatever the rule says.
  # A recording under way (the call was transferred) ends too: the message opens a new one.
  defp leg_heard(%{rec: %{legs: [_ | _]}} = s, event, under_way?) do
    path = leg_var(event, "qpbx_heard")

    if path in s.rec.legs do
      s = if under_way?, do: s |> stop() |> start(), else: s
      b = other_leg(event)
      Connection.api(b, "uuid_record #{b} stop #{path}")
      took(s, path)
    else
      s
    end
  end

  defp leg_heard(s, _event, _under_way?), do: s

  defp took(%{rec: %{current: %{} = cur} = rec} = s, path),
    do: %{
      s
      | rec: %{rec | current: %{cur | heard: cur.heard ++ [path]}, legs: rec.legs -- [path]}
    }

  defp took(s, _path), do: s

  @doc "The extension number on the leg that answered (set on each phone's leg by the router)."
  def answering(event), do: leg_var(event, "qpbx_callee")

  defp other_leg(event), do: event["Other-Leg-Unique-ID"] || event["Bridge-B-Unique-ID"]

  defp leg_var(event, name) do
    with b when is_binary(b) <- other_leg(event),
         {:ok, v} when is_binary(v) <- Connection.api(b, "uuid_getvar #{b} #{name}") do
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

  defp record(%{rec: rec} = s) do
    path = new_file()

    case record(s.call.uuid, path, 2) do
      :ok ->
        Logger.info("call #{s.call.uuid}: recording")
        s = %{s | rec: %{rec | current: %{path: path, started_at: DateTime.utc_now(), heard: []}}}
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

    media = s.call[:media]
    unused = rec.heard ++ rec.legs

    if unused != [],
      do: Task.start(fn -> Enum.each(unused, &Media.delete(media || "127.0.0.1", &1)) end)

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

      Task.start(fn -> Enum.each(Enum.reverse(parts), &keep(&1, info, media)) end)
    end

    s
  end

  def finish(s), do: s

  defp keep(part, info, media) do
    Media.written(media, part.path)

    with :ok <- Media.pull(media, part.path),
         _ = join(part, info, media),
         {:ok, _} <- Recordings.store(part.path, Map.put(info, :started_at, part.started_at)) do
      :ok
    else
      other -> Logger.warning("call #{info.call_id}: recording not kept: #{inspect(other)}")
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  # Our own files (`new_file/0`). The call is kept whatever happens to what was heard before it.
  defp join(part, info, media) do
    files = heard(part, info, media)

    with {:error, why} <- Mp3.prepend(part.path, files) do
      Logger.warning("call #{info.call_id}: message not in its recording: #{inspect(why)}")
      Enum.each(files, &File.rm/1)
    end
  end

  # The files of what was heard before it, those that are there.
  defp heard(part, info, media) do
    Enum.filter(part.heard, fn path ->
      Media.written(media, path)

      case Media.pull(media, path) do
        :ok ->
          Media.size(nil, path) > 0 || log_missing(info)

        other ->
          Logger.warning("call #{info.call_id}: message not in its recording: #{inspect(other)}")
          false
      end
    end)
  end

  defp log_missing(info) do
    Logger.warning("call #{info.call_id}: message not in its recording: nothing was written")
    false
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
