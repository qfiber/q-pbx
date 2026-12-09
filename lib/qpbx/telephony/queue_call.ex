defmodule QPBX.Telephony.QueueCall do
  @moduledoc """
  One caller's wait in a call queue (`queue_calls`): when they joined and left, how
  (`answered`, `abandoned`, `overflow`) the agent who answered with its rest after the
  call (`wrapup_seconds`), and the agents who were rung and did not answer (`missed`, once per
  time). Written when the wait ends
  (`QPBX.Telephony.QueueFlow`); `QPBX.Telephony.QueueReports` reads these.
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
  end
end
