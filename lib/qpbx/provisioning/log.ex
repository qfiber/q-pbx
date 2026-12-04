defmodule QPBX.Provisioning.Log do
  @moduledoc """
  One config fetch. `result`: `ok` (with the phone's own password), `first_fetch` (in the window
  of a new MAC), `password_needed`, `wrong_password`, `unknown_mac`, `no_password` (a device
  whose SIP password was not kept). Requests over the rate limit are refused before this and not
  logged (a flood would fill the table).
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "provisioning_logs" do
    field :tenant_id, :binary_id
    field :device_id, :binary_id
    field :mac, :string
    field :ip, :string
    field :user_agent, :string
    field :result, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
