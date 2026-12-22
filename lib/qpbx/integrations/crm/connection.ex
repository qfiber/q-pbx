defmodule QPBX.Integrations.Crm.Connection do
  @moduledoc """
  A company's link to its CRM (`crm_connections`, one per provider): the key it pasted
  (encrypted, never shown again), on or off, and whether it is paused after the CRM refused the
  key or stayed down through every try (`paused_at`, `last_error`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "crm_connections" do
    field :tenant_id, :binary_id
    field :provider, :string
    field :token, QPBX.Core.Encrypted.Binary, redact: true
    field :enabled, :boolean, default: true
    field :paused_at, :utc_datetime
    field :last_error, :string
    field :last_ok_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  @doc "The key and the switch; an empty key keeps the saved one."
  def changeset(conn, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    attrs = if attrs["token"] in ["", nil], do: Map.delete(attrs, "token"), else: attrs

    conn
    |> cast(attrs, [:token, :enabled])
    |> update_change(:token, &String.trim/1)
    |> validate_required([:token])
    |> validate_length(:token, max: 500)
  end
end
