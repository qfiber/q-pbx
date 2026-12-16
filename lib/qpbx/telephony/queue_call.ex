defmodule QPBX.Telephony.QueueCall do
  @moduledoc """
  One caller's wait in a call queue (`queue_calls`): when they joined and left, how
  (`answered`, `abandoned`, `overflow`, `callback_requested`), the agent who answered with its rest after the
  call (`wrapup_seconds`), and the agents who were rung and did not answer (`missed`, once per
  time). Written when the wait ends
  (`QPBX.Telephony.QueueFlow`); `QPBX.Telephony.QueueReports` reads these.

  A caller who asked to be called back (#53) has one row for both calls: `callback_status`
  `waiting`, then `answered` (by the agent in `agent_extension_id`, at `left_at`, on
  `callback_call_uuid`) or `failed` (`callback_reason`: `no_answer`, `busy`, `failed`, `refused`,
  `hung_up` while waiting for an agent again, `overflow`, `expired`, `queue_removed`).
  `QPBX.Telephony.Callbacks` keeps these.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "queue_calls" do
    field :tenant_id, :binary_id
    field :queue_id, :binary_id
    field :call_uuid, :binary_id
    field :caller_number, :string
    field :joined_at, :utc_datetime_usec
    field :left_at, :utc_datetime_usec
    field :outcome, :string
    field :agent_extension_id, :binary_id
    field :missed, {:array, :binary_id}, default: []
    field :wrapup_seconds, :integer
    field :callback_status, :string
    field :callback_number, :string
    field :callback_from, :string
    field :callback_requested_at, :utc_datetime_usec
    field :callback_tried, :integer, default: 0
    field :callback_next_at, :utc_datetime_usec
    field :callback_reason, :string
    field :callback_call_uuid, :binary_id
  end
end
