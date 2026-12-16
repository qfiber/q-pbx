defmodule QPBX.Telephony.Call.Trail do
  @moduledoc """
  The steps a call takes, for its record (`QPBX.Telephony.CallPath`, #21). Routing decides several
  at once and leaves them on the action it returns (`via/2`); `QPBX.Telephony.Call.Steps.run/2`
  takes them when that action runs, so a branch never reached adds nothing. The call process adds
  the rest as they happen, newest first in its state's `path`, and stores them at the end.

  A step is a map: `type`, `at` and what that type says:

    * `number` (`number`), `incoming_rule` (`name`), `time_condition` (`id`, `name`, `result`
      open or closed), `ring_group`, `queue`, `ivr`, `announcement`, `conference`,
      `voice_agent` (`id`, `name`), `fax` (`id`)
    * `ivr_key` (`key`, nil: nothing pressed; `result` ok or invalid), `queue_overflow` (`name`),
      `queue_callback` (`name`, `number`: hung up to be called back on it)
    * `unavailable` (`number`, `reason` dnd or on_call), `forward` (`number`, `to`, `reason`
      always, busy or no_answer)
    * `ring`: `numbers` rung at once, `trunk` (a carrier's name), `result` answered, busy,
      no_answer, failed, cancelled (the caller hung up), picked_up or redirected, `by` who
      answered or picked it up, `to` a redirect's target
    * `transfer` (`to`), `park` (`slot`), `retrieve` (`slot`, `by`), `park_timeout` (`to`)
    * `voicemail` (`number`), `page` (`numbers`), `feature` (`number`), `pickup`
    * `recording`, `recording_stopped`, `refused` (`cause`, `name` of a dial rule)
  """
  require Logger
  alias QPBX.Repo
  alias QPBX.Telephony.{Cache, CallPath}
  alias QPBX.Telephony.Call.Recorder

  # A caller waiting long in a queue rings its agents many times: past this many, the newest step
  # replaces the last one, so the end of the path is still right.
  @max 200

  @doc "Routing's: `action` was reached through `step`."
  @spec via(map, map) :: map
  def via(action, step), do: Map.update(action, :via, [step], &[step | &1])

  @doc "The call took this step, or these in order."
  def add(s, steps) when is_list(steps), do: Enum.reduce(steps, s, &add(&2, &1))

  def add(s, step) do
    path = s[:path] || []
    path = if length(path) >= @max, do: tl(path), else: path
    at = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    Map.put(s, :path, [Map.put(step, :at, at) | path])
  end

  @doc "A dial starts. The same phones dialled again (a woken mobile app) are the same step."
  def ringing(s, action) do
    numbers = callees(action.dial)

    case s[:path] do
      [%{type: "ring", numbers: ^numbers, result: nil} | _] ->
        s

      _ when numbers == [] ->
        # The echo test.
        add(s, %{type: "feature", number: s.call.destination})

      _ ->
        add(s, %{type: "ring", numbers: numbers, trunk: trunk(action), result: nil, by: nil})
    end
  end

  @doc "The numbers a dial string rings (set on every leg by the router)."
  def callees(dial),
    do:
      ~r/qpbx_callee=([^,\]]+)/
      |> Regex.scan(dial, capture: :all_but_first)
      |> Enum.concat()
      |> Enum.uniq()

  defp trunk(%{trunk_id: id}) when is_binary(id) do
    case Cache.platform().trunks[id] do
      %{name: name} -> name
      _ -> nil
    end
  end

  defp trunk(_action), do: nil

  @doc "Connected (`event`: the bridge): who answered the dial under way."
  def answered(%{path: [%{type: "ring", result: nil, numbers: numbers} | _]} = s, event) do
    by =
      case numbers do
        [only] -> only
        _ -> Recorder.answering(event)
      end

    result(s, "answered", %{by: by})
  end

  def answered(s, _event), do: s

  @doc "How the dial under way ended; nothing when it already has a result."
  def result(s, result, more \\ %{})

  def result(%{path: [%{type: "ring", result: nil} = ring | rest]} = s, result, more),
    do: %{s | path: [ring |> Map.merge(more) |> Map.put(:result, to_string(result)) | rest]}

  def result(s, _result, _more), do: s

  @doc "The call is over: its path is stored."
  def store(%{tenant_id: tid, path: [_ | _]} = s) when is_binary(tid) do
    # Still ringing: the caller hung up.
    %{path: path} = result(s, "cancelled")
    row = %CallPath{call_uuid: s.call.uuid, tenant_id: tid, steps: Enum.reverse(path)}
    Repo.insert!(row, on_conflict: :nothing)
    s
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: path not stored: #{Exception.message(e)}")
      s
  end

  def store(s), do: s
end
