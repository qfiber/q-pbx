defmodule QPBX.Notify.MailTest do
  @moduledoc "The portal's SMTP settings: TLS with the server's certificate and name checked."
  use ExUnit.Case, async: true
  alias QPBX.Notify.Mail

  test "with a login, TLS is required and the certificate is checked against the system's authorities by name" do
    opts =
      Mail.smtp(%{
        smtp_host: "smtp.example.com",
        smtp_port: 587,
        smtp_username: "u",
        smtp_password: "p"
      })

    assert opts[:tls] == :always and opts[:auth] == :always
    tls = opts[:tls_options]
    assert tls[:verify] == :verify_peer
    assert tls[:server_name_indication] == ~c"smtp.example.com"
    assert [_ | _] = tls[:cacerts]
  end

  test "no server set: the installation's settings stay" do
    assert Mail.smtp(%{smtp_host: nil}) == []
  end
end
