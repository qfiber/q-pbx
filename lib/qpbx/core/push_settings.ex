defmodule QPBX.Core.PushSettings do
  @moduledoc """
  A tenant's mobile wake-up settings (one row per tenant, as a PBX has in the FreePBX Meow Push
  module): its own relay token (made in the licence portal for the tenant's SIP domain; stored
  encrypted, never shown, only its first 8 characters), the gateway host it was saved for (it
  is sent to no other), how long a call waits for a woken phone (3 to 30 seconds), and whether
  the caller hears ringing meanwhile.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:tenant_id, :binary_id, autogenerate: false}
  schema "push_settings" do
    field :push_token, QPBX.Core.Encrypted.Binary, redact: true
    field :push_token_host, :string
    field :wait_seconds, :integer, default: 10
    field :ringback, :boolean, default: true
    timestamps(type: :utc_datetime)
  end

  @doc "`host`: the gateway's host now (a new token is bound to it). An empty token keeps the saved one; `nil` on purpose removes it."
  def changeset(s, attrs, host) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    attrs = if attrs["push_token"] == "", do: Map.delete(attrs, "push_token"), else: attrs

    s
    |> cast(attrs, [:push_token, :wait_seconds, :ringback])
    |> update_change(:push_token, &(&1 && String.trim(&1)))
    |> validate_length(:push_token, max: 500)
    |> validate_number(:wait_seconds, greater_than_or_equal_to: 3, less_than_or_equal_to: 30)
    |> then(&if(changed?(&1, :push_token), do: put_change(&1, :push_token_host, host), else: &1))
  end

  @doc "The token's first 8 characters (what the licence portal shows), or nil."
  def prefix(%__MODULE__{push_token: t}) when is_binary(t), do: String.slice(t, 0, 8)
  def prefix(_), do: nil
end
