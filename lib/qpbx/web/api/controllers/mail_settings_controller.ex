defmodule QPBX.Web.Api.MailSettingsController do
  @moduledoc """
  The tenant's own email server (tenant keys, `QPBX.Core.MailSettings`, #17): server, port,
  login, sender (the password is write-only), and a test email. Changing them needs the plan's
  `smtp` feature (422 `not_in_plan` without it).
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.MailSettings

  @tag "Email server"
  @fields ~w(smtp_host smtp_port smtp_username smtp_password mail_from)
  @out %{
    "x-name": "MailSettings",
    type: "object",
    properties: %{
      smtp_host: %{type: ["string", "null"]},
      smtp_port: %{type: ["integer", "null"]},
      smtp_username: %{type: ["string", "null"]},
      password_set: %{type: "boolean"},
      mail_from: %{type: ["string", "null"]},
      in_use: %{type: "boolean", description: "The company's emails go through this server now"}
    }
  }

  def operation(:show),
    do: op(@tag, "The company's own email server", "read", :tenant, response: @out)

  def operation(:update),
    do:
      op(
        @tag,
        "Change it: smtp_host (a public address), smtp_port, smtp_username, smtp_password (empty keeps the saved one, null removes it), mail_from (needed with a server); smtp_host null: the provider's server again",
        "write",
        :tenant,
        body: %{
          "x-name": "MailSettingsInput",
          type: "object",
          properties: %{
            smtp_host: %{type: ["string", "null"]},
            smtp_port: %{type: ["integer", "null"]},
            smtp_username: %{type: ["string", "null"]},
            smtp_password: %{type: ["string", "null"]},
            mail_from: %{type: ["string", "null"]}
          }
        },
        response: @out
      )

  def operation(:test),
    do:
      op(@tag, "Send a test email now through the server in use", "write", :tenant,
        body: %{
          "x-name": "MailTestInput",
          type: "object",
          required: ["to"],
          properties: %{to: %{type: "string"}}
        },
        response: nil
      )

  def show(conn, _), do: data(conn, view(Core.mail_settings(scope(conn))))

  def update(conn, params) do
    with {:ok, s} <- Core.put_mail_settings(scope(conn), Map.take(params, @fields), actor(conn)),
         do: data(conn, view(s))
  end

  def test(conn, %{"to" => to}) when is_binary(to) do
    case QPBX.Notify.send_test_email(String.trim(to), "en", scope(conn).tenant_id) do
      :ok -> send_resp(conn, 204, "")
      {:error, reason} -> reply(conn, {:error, {:bad_gateway, reason}})
    end
  end

  def test(_conn, _), do: bad_request({:error, "to: an email address"})

  defp view(%MailSettings{} = s),
    do: %{
      smtp_host: s.smtp_host,
      smtp_port: s.smtp_port,
      smtp_username: s.smtp_username,
      password_set: s.smtp_password != nil,
      mail_from: s.mail_from,
      in_use: Core.tenant_mail(s.tenant_id) != nil
    }
end
