defmodule QPBX.Reach.Call do
  @moduledoc """
  A call placed for a company (#43): the `number` called and the menu (`ivr_id`) whoever answers
  gets. `status`: waiting, ringing, answered, done; `outcome` once done: answered, no_answer,
  busy, failed or refused (`reason` says more). `keys`: what was pressed, menu by menu
  (`%{"ivr_id", "menu", "key", "valid"}`). `external_id` is the company's own reference.

  `time_zone` is the called number's, when the company knows it. A waiting call is due at `due_at`
  (nil: handed to be dialled) and given up after `expires_at`; `tried_at` is when each try was
  made, and between tries `outcome` and `reason` are the last one's. A number that asked not to be
  called ends as `opted_out`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "reach_calls" do
    field :tenant_id, :binary_id
    field :number, :string
    field :ivr_id, :binary_id
    field :from_number, :string
    field :prompt_id, :binary_id
    field :ring_seconds, :integer
    field :time_zone, :string
    field :external_id, :string
    field :status, :string, default: "waiting"
    field :outcome, :string
    field :reason, :string
    field :keys, {:array, :map}, default: []
    field :call_id, :binary_id
    field :due_at, :utc_datetime
    field :expires_at, :utc_datetime
    field :tried_at, {:array, :utc_datetime}, default: []
    field :placed_at, :utc_datetime
    field :answered_at, :utc_datetime
    field :ended_at, :utc_datetime
    timestamps(type: :utc_datetime_usec)
  end

  @doc "What a company may ask for; `QPBX.Reach.submit/3` checks it is its own."
  def changeset(call, attrs) do
    call
    |> cast(attrs, [
      :number,
      :ivr_id,
      :from_number,
      :prompt_id,
      :ring_seconds,
      :time_zone,
      :external_id
    ])
    |> validate_required([:number, :ivr_id])
    |> validate_change(:time_zone, &zone/2)
    |> validate_number(:ring_seconds, greater_than_or_equal_to: 10, less_than_or_equal_to: 120)
    |> validate_length(:external_id, max: 200)
    |> unique_constraint(:external_id,
      name: :reach_calls_tenant_id_external_id_index,
      message: "has a call that is not finished"
    )
  end

  @doc false
  def zone(field, name) do
    case DateTime.now(name) do
      {:ok, _} -> []
      _ -> [{field, "is not a time zone, like Europe/London"}]
    end
  end
end
