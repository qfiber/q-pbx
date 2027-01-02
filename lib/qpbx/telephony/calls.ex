defmodule QPBX.Telephony.Calls do
  @moduledoc """
  Routes event socket events to call processes: a call parked by our dialplan
  (`qpbx_call=true`) gets a process (`QPBX.Telephony.Call`, one per call, under a dynamic
  supervisor); later events for its channel go to that process.
  """
  alias QPBX.Telephony.Call

  @registry QPBX.Telephony.Registry
  @supervisor QPBX.Telephony.CallSupervisor

  # A conference room's event names a member's channel too: it goes to the room, not the call.
  def dispatch(%{"Event-Subclass" => "conference::maintenance"} = event),
    do: QPBX.Telephony.Rooms.event(event)

  def dispatch(%{"Unique-ID" => uuid, "Event-Name" => name} = event) do
    case Registry.lookup(@registry, uuid) do
      [{pid, _}] ->
        send(pid, {:event, name, event})

      [] when name == "CHANNEL_PARK" ->
        if event["variable_qpbx_call"] == "true",
          do: DynamicSupervisor.start_child(@supervisor, {Call, event})

      [] ->
        :ok
    end

    :ok
  end

  # A background job's result: a wake-up call's to its try (Wakeups.Attempt), a placed call's
  # (Reach, a queue callback) to the process placing it, a woken app's to its call (PushJoin);
  # failures logged.
  def dispatch(%{"Event-Name" => "BACKGROUND_JOB", "_body" => body} = e) do
    # A variable of its own, never text inside another (a caller's name): fs_text/1 drops "{" and ",".
    case Regex.run(
           ~r/[{,]qpbx_(wakeup|placed|push_leg)=([0-9a-f-]{36})/,
           e["Job-Command-Arg"] || ""
         ) do
      [_, "wakeup", id] -> QPBX.Telephony.Wakeups.Attempt.job(id, body)
      [_, "placed", id] -> QPBX.Telephony.Placed.job(id, body)
      [_, "push_leg", id] -> QPBX.Telephony.PushJoin.job(id, body, e["QPBX-Media-Host"])
      nil -> :ok
    end

    with "-ERR" <> reason <- body do
      require Logger
      Logger.warning("freeswitch: #{e["Job-Command"]} failed:#{String.trim(reason)}")
    end

    :ok
  end

  def dispatch(_event), do: :ok

  def via(uuid), do: {:via, Registry, {@registry, uuid}}

  @doc "Extension ids currently on an answered call (call waiting)."
  def in_use do
    Registry.select(QPBX.Telephony.InUse, [{{:"$1", :_, :_}, [{:is_binary, :"$1"}], [:"$1"]}])
    |> MapSet.new()
  end

  def mark_in_use(ext_id), do: Registry.register(QPBX.Telephony.InUse, ext_id, nil)

  @doc "Marks an extension as on an emergency call, for as long as the calling process lives."
  def mark_emergency(ext_id),
    do: Registry.register(QPBX.Telephony.InUse, {:emergency, ext_id}, nil)

  @doc "Whether one of these extensions is on an emergency call now."
  def on_emergency?(ext_ids),
    do: Enum.any?(ext_ids, &(Registry.lookup(QPBX.Telephony.InUse, {:emergency, &1}) != []))

  def count, do: DynamicSupervisor.count_children(@supervisor).active

  @doc "A live call's summary (`QPBX.Telephony.Call.summary/1`), or nil."
  def summary(call_id) when is_binary(call_id) do
    case Registry.lookup(@registry, call_id) do
      [{pid, _}] -> safe_summary(pid)
      [] -> nil
    end
  end

  def summary(_), do: nil

  @doc """
  Claims a call that is ringing (not answered) in `tenant_id`: ringing extension `ext_id`, or
  any extension when nil. The call gives itself up (`QPBX.Telephony.Call`) and returns its
  channel to intercept: `{:ok, uuid}` or `:none`. `by`: the number picking it up, for its path.
  """
  # shortcut: asks each live call in turn; index ringing calls by tenant if a node carries
  # thousands of calls at once.
  def claim_ringing(tenant_id, ext_id, except, by) do
    @registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.reject(fn {uuid, _} -> uuid == except end)
    |> Enum.find_value(:none, fn {_, pid} ->
      try do
        case GenServer.call(pid, {:claim, tenant_id, ext_id, by}, 1_000) do
          {:ok, uuid} -> {:ok, uuid}
          _ -> nil
        end
      catch
        :exit, _ -> nil
      end
    end)
  end

  @doc "Starts or stops recording a live call (on demand): `{:ok, recording?}` or `:none`."
  def record(call_id, want) do
    case Registry.lookup(@registry, call_id) do
      [{pid, _}] -> GenServer.call(pid, {:record, want}, 2_000)
      [] -> :none
    end
  catch
    :exit, _ -> :none
  end

  @doc "Summaries of every live call on this node."
  def summaries do
    @registry
    |> Registry.select([{{:_, :"$1", :_}, [], [:"$1"]}])
    |> Enum.map(&safe_summary/1)
    |> Enum.reject(&is_nil/1)
  end

  # A call that ends while asked is simply not live any more.
  defp safe_summary(pid) do
    GenServer.call(pid, :summary, 1_000)
  catch
    :exit, _ -> nil
  end
end
