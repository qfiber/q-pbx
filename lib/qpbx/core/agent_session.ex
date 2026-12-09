defmodule QPBX.Core.AgentSession do
  @moduledoc """
  One period of a queue agent's status (`QPBX.Core.Agents`): `available`, `paused` (with a
  `reason` or none) or `logged_out`, from `started_at` to `ended_at` (nil: now).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(available paused logged_out)
  # In the order phones pick them: the digit after the pause code (1 break, 2 lunch...).
  @reasons ~w(break lunch meeting training other)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "agent_sessions" do
    field :tenant_id, :binary_id
    field :extension_id, :binary_id
    field :status, :string
    field :reason, :string
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
  end

  def statuses, do: @statuses
  def reasons, do: @reasons

  @doc "A status to begin: the reason only with `paused`."
  def changeset(session, attrs) do
    cs =
      session
      |> cast(attrs, [:status, :reason])
      |> validate_required([:status])
      |> validate_inclusion(:status, @statuses)
      |> validate_inclusion(:reason, @reasons)

    if get_field(cs, :reason) && get_field(cs, :status) != "paused",
      do: add_error(cs, :reason, "is for a pause only"),
      else: cs
  end
end
