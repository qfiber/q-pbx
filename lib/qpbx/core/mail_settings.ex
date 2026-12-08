defmodule QPBX.Core.MailSettings do
  @moduledoc """
  A tenant's own outgoing email server (#17, one row per tenant): its emails (voicemail,
  faxes, alerts, its users' setup links) go through it, from its sender address, when its
  plan includes the `smtp` feature and a server is saved; otherwise through the platform's.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.SmtpFields

  @primary_key {:tenant_id, :binary_id, autogenerate: false}
  schema "tenant_mail_settings" do
    field :smtp_host, :string
    field :smtp_port, :integer
    field :smtp_username, :string
    field :smtp_password, QPBX.Core.Encrypted.Binary, redact: true
    field :mail_from, :string
    timestamps(type: :utc_datetime)
  end

  @doc "An empty password keeps the saved one; `nil` on purpose removes it. A server needs a sender."
  def changeset(s, attrs) do
    attrs = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end) |> SmtpFields.keep_password()

    s
    |> cast(attrs, SmtpFields.fields(), empty_values: [""])
    |> SmtpFields.validate()
    |> then(&if(get_field(&1, :smtp_host), do: validate_required(&1, [:mail_from]), else: &1))
  end
end
