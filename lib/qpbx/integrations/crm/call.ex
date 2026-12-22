defmodule QPBX.Integrations.Crm.Call do
  @moduledoc """
  One outside call to log in a company's CRM (`crm_calls`): what is sent (`call`: direction,
  the outside number, the company's, start, seconds, result, the link to its page), and how it
  went: `pending`, `logged` (with the contact found, if any, and the CRM's id), `failed` or
  `skipped` (the connection was off or paused), with the last error.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "crm_calls" do
    field :tenant_id, :binary_id
    field :connection_id, :binary_id
    field :call_id, Ecto.UUID
    field :status, :string, default: "pending"
    field :call, :map
    field :contact_id, :string
    field :crm_id, :string
    field :error, :string
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}
end
