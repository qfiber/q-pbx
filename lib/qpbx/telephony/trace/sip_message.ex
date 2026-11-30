defmodule QPBX.Telephony.Trace.SipMessage do
  @moduledoc "One captured SIP message of a tenant's call or registration (`QPBX.Telephony.Traces`)."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sip_messages" do
    field :tenant_id, :binary_id
    field :call_id, :string
    field :at, :utc_datetime_usec
    field :src, :string
    field :dst, :string
    field :proto, :string
    field :method, :string
    field :status, :integer
    field :cseq_method, :string
    field :from_user, :string
    field :payload, :binary
  end
end
