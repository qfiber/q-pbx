defmodule QPBX.Core.SmtpFields do
  @moduledoc """
  The outgoing email fields the platform's settings and a tenant's (`QPBX.Core.MailSettings`)
  share: the SMTP server, its port, the login and the sender address, and their checks. The
  password is encrypted and never shown, so an empty one keeps the stored one.
  """
  import Ecto.Changeset

  @fields ~w(smtp_host smtp_port smtp_username smtp_password mail_from)a

  @doc "The fields, to cast."
  def fields, do: @fields

  @doc "Drops an empty password from form or API attributes (string keys)."
  def keep_password(attrs),
    do: if(attrs["smtp_password"] == "", do: Map.delete(attrs, "smtp_password"), else: attrs)

  @doc "The fields' checks."
  def validate(cs) do
    cs
    |> update_change(:smtp_host, &(&1 && String.trim(&1)))
    |> validate_number(:smtp_port, greater_than: 0, less_than: 65_536)
    |> validate_format(:smtp_host, ~r/^[A-Za-z0-9.-]+$/)
    |> QPBX.Core.Formats.validate_email(:mail_from)
    |> validate_length(:smtp_username, max: 200)
  end
end
