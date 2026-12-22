defmodule QPBX.Notify.Mail do
  @moduledoc """
  Sends every email of the notify area with the platform's settings: the SMTP server and the
  sender address saved in the portal (`QPBX.Core.platform_settings/0`), each falling back to
  the installation's (`config :qpbx, QPBX.Notify.Mailer` and `:mail_from`). A tenant's email
  goes through the tenant's own server instead when it uses one (`QPBX.Core.tenant_mail/1`,
  #17), else its reseller's when it set one (`QPBX.Core.reseller_mail/1`; otherwise the sender's
  name is the reseller's product name on the platform's address): its host is resolved and must be public (`QPBX.Integrations.resolve_public/1`, as for
  webhooks), and the connection goes to that address with the name kept for the certificate
  check. Read at each send, so a change applies to the next email.
  """
  alias QPBX.Notify.Mailer

  @doc """
  Delivers `email` through the tenant's server (`tenant_id` given and its server in use) or
  the platform's. `{:error, {:blocked_address, ip}}` and the like when the tenant's server is
  not a public address.
  """
  def deliver(email, tenant_id \\ nil) do
    case QPBX.Core.tenant_mail(tenant_id) || QPBX.Core.reseller_mail(tenant_id) do
      nil -> Mailer.deliver(email, smtp(QPBX.Core.platform_settings()))
      own -> with {:ok, opts} <- tenant_smtp(own), do: Mailer.deliver(email, opts)
    end
  end

  defp tenant_smtp(own) do
    with {:ok, ip} <- QPBX.Integrations.resolve_public(own.smtp_host),
         do: {:ok, Keyword.put(smtp(own), :relay, QPBX.Core.IP.to_string(ip))}
  end

  @doc "A rendered email (`EmailTemplates.render/4`) as the message's parts, the logo inside (nil: a brand without one)."
  def body(email, %{text: text, html: html, logo: logo}),
    do: email |> Swoosh.Email.text_body(text) |> Swoosh.Email.html_body(html) |> put_logo(logo)

  defp put_logo(email, nil), do: email

  defp put_logo(email, {type, logo}) do
    Swoosh.Email.attachment(
      email,
      Swoosh.Attachment.new({:data, logo},
        filename: "logo." <> Path.basename(type),
        content_type: type,
        type: :inline,
        cid: "qpbx-logo"
      )
    )
  end

  @doc "The installation's email settings (Ansible), shown as what an empty field falls back to."
  def installation do
    c = Application.get_env(:qpbx, Mailer, [])

    from =
      case Application.get_env(:qpbx, :mail_from) do
        {_, address} -> address
        address -> address
      end

    %{host: c[:relay], port: c[:port], username: c[:username], from: from}
  end

  @doc """
  The sender: the tenant's address and name when its own server is in use, else the portal's
  address, else the installation's.
  """
  def sender(tenant_id \\ nil) do
    cond do
      own = QPBX.Core.tenant_mail(tenant_id) ->
        {QPBX.Core.get_tenant(tenant_id).name, own.mail_from}

      reseller = QPBX.Core.reseller_mail(tenant_id) ->
        {QPBX.Core.brand(tenant_id).name, reseller.mail_from}

      true ->
        platform_sender(QPBX.Core.brand(tenant_id))
    end
  end

  # The platform's address, with the brand's name on it.
  defp platform_sender(brand) do
    case QPBX.Core.platform_settings().mail_from do
      nil ->
        case Application.get_env(:qpbx, :mail_from, {"Q-PBX", "noreply@localhost"}) do
          {_, address} when brand.own? -> {brand.name, address}
          from -> from
        end

      address ->
        {brand.name, address}
    end
  end

  @doc """
  The mailer options the portal's settings change (none when its server is not set). With a
  login, TLS is required so credentials never cross the network in clear.
  """
  def smtp(%{smtp_host: nil}), do: []

  def smtp(s) do
    login =
      case s.smtp_username do
        # Swoosh refuses a nil login; empty strings with auth: :never send none (and replace
        # an installation login, which belongs to the installation's server).
        nil -> [auth: :never, tls: :if_available, username: "", password: ""]
        user -> [auth: :always, tls: :always, username: user, password: s.smtp_password]
      end

    [
      relay: s.smtp_host,
      port: s.smtp_port || 587,
      tls_options: QPBX.Core.TLS.client_opts(s.smtp_host)
    ] ++
      login
  end
end
