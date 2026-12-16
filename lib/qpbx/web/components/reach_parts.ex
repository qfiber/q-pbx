defmodule QPBX.Web.ReachParts do
  @moduledoc "How a Reach call reads in the portal: where it is, its result and why."
  use QPBX.Web, :html

  attr :call, QPBX.Reach.Call, required: true

  @doc "Its state while it goes on, its result once done."
  def state(assigns) do
    ~H"""
    <.chip tone={state_of(@call)}>{label(@call)}</.chip>
    """
  end

  defp state_of(%{status: "done", outcome: "answered"}), do: :ok
  defp state_of(%{status: "done", outcome: o}) when o in ~w(failed refused), do: :danger
  defp state_of(%{status: "done", outcome: "cancelled"}), do: :plain
  defp state_of(%{status: "done"}), do: :warm
  defp state_of(%{status: "waiting"}), do: :plain
  defp state_of(_), do: :accent

  defp label(%{status: "done", outcome: outcome}), do: outcome_label(outcome)
  defp label(%{status: status}), do: status_label(status)

  def status_label("waiting"), do: gettext("Waiting")
  def status_label("ringing"), do: gettext("Ringing")
  def status_label("answered"), do: gettext("Call in progress")
  def status_label("done"), do: gettext("Finished")

  def outcome_label("answered"), do: gettext("Answered")
  def outcome_label("no_answer"), do: gettext("No answer")
  def outcome_label("busy"), do: gettext("Busy")
  def outcome_label("failed"), do: gettext("The call failed")
  def outcome_label("opted_out"), do: gettext("Asked not to be called")
  def outcome_label("refused"), do: gettext("Not placed")
  def outcome_label("cancelled"), do: gettext("Cancelled")

  @doc "Why, when the result alone does not say; nil otherwise."
  def reason("outside_hours"), do: gettext("Outside the calling hours")
  def reason("waited_too_long"), do: gettext("It waited longer than allowed")
  def reason("number_limit"), do: gettext("This number was called as often as allowed")
  def reason("monthly_limit"), do: gettext("Your plan's Reach calls for this month are used up")
  def reason("not_in_plan"), do: gettext("Your plan does not include Reach: ask your provider.")
  def reason("dial rule: " <> rule), do: gettext("Blocked by the dial rule %{rule}", rule: rule)
  def reason(_), do: nil

  attr :call, QPBX.Reach.Call, required: true

  @doc "The number called, marked when it is a test."
  def number(assigns) do
    ~H"""
    <span class="font-semibold tabular-nums" dir="ltr">{@call.number}</span>
    <.chip :if={@call.test} tone={:plain}>{gettext("Test")}</.chip>
    """
  end

  @doc "The keys pressed, in order."
  def keys(%{keys: []}), do: "—"
  def keys(%{keys: keys}), do: Enum.map_join(keys, " ", & &1["key"])
end
