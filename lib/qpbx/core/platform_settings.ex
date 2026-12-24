defmodule QPBX.Core.PlatformSettings do
  @moduledoc """
  The platform's settings changed in the portal (one row): outgoing email, the human check
  on the sign-in pages, automatic updates, whether emergency calls are recorded, and push (the provider, the gateway's address, notification pushes;
  each tenant has its own token, `QPBX.Core.PushSettings`) and what a new company starts with
  (time zone, language). A field left empty falls back to the installation's value (Ansible);
  passwords and secrets are encrypted and never shown again.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{DateStyle, SmtpFields}

  @captcha_providers ~w(pow turnstile friendly_captcha captcha_eu none)
  @push_providers ~w(gateway none)
  @auto_updates ~w(off notify security all)
  @syslog_transports ~w(udp tcp tls)
  # Nothing but certificates: root's qpbx-log-export writes them to a file.
  @certificates ~r/\A\s*(-----BEGIN CERTIFICATE-----\s+[A-Za-z0-9+\/=\s]+-----END CERTIFICATE-----\s*)+\z/

  @primary_key {:id, :boolean, autogenerate: false}
  schema "platform_settings" do
    field :smtp_host, :string
    field :smtp_port, :integer
    field :smtp_username, :string
    field :smtp_password, QPBX.Core.Encrypted.Binary, redact: true
    field :mail_from, :string
    field :captcha_provider, :string
    field :captcha_site_key, :string
    field :captcha_secret, QPBX.Core.Encrypted.Binary, redact: true
    # Proof-of-work strength: the numbers a browser searches (empty: 60,000).
    field :pow_max_number, :integer
    # With an outside captcha, proof of work too (both must pass).
    field :pow_with_captcha, :boolean, default: false
    field :push_provider, :string
    field :push_url, :string
    field :push_notifications, :boolean, default: false
    # Automatic updates (`qpbx upgrade`'s hourly timer reads them) and their hour, server time.
    field :auto_update, :string, default: "off"
    field :auto_update_hour, :integer, default: 3
    # Operating system updates (QPBX.Core.ServerUpdates): checks a week, and whether the
    # platform's admins are notified (the message in the platform's pages always shows).
    field :os_update_checks, :integer, default: 7
    field :os_update_alerts, :boolean, default: true
    # Call and fax records to a syslog server (QPBX.Integrations.Syslog); the port defaults to
    # 514 (UDP, TCP) or 6514 (TLS).
    field :syslog_enabled, :boolean, default: false
    # There too: the audit log, and the servers' own logs (QPBX.Core.LogExport).
    field :syslog_audit, :boolean, default: false
    field :syslog_server_logs, :boolean, default: false
    # The authority of a TLS server with a certificate of its own.
    field :syslog_ca_pem, :string
    field :syslog_host, :string
    field :syslog_port, :integer
    field :syslog_transport, :string, default: "udp"
    # Emergency calls are recorded as any other (the companies' rules), or never.
    field :record_emergency_calls, :boolean, default: false
    # What the new company form starts with.
    field :welcome_finished_at, :utc_datetime
    field :default_timezone, :string
    field :default_locale, :string
    # How dates and times read (QPBX.Core.DateStyle); a company may have its own.
    field :date_format, :string, default: "dmy"
    field :clock, :string, default: "24"
    # What plans are priced in (QPBX.Billing), an ISO 4217 code; none: nothing can be priced.
    field :billing_currency, :string
    timestamps(type: :utc_datetime)
  end

  def captcha_providers, do: @captcha_providers

  @doc "The syslog server's port in use: the saved one, else the transport's usual one."
  def syslog_port(%__MODULE__{syslog_port: p}) when is_integer(p), do: p
  def syslog_port(%__MODULE__{syslog_transport: "tls"}), do: 6514
  def syslog_port(%__MODULE__{}), do: 514

  @doc "The push gateway's host, or nil when no address is saved."
  def push_host(%__MODULE__{push_url: url}), do: url && URI.parse(url).host

  @doc """
  An empty password or secret keeps the stored one (they are never shown, so a form sends
  them empty); `nil` given on purpose clears it.
  """
  def changeset(settings, attrs) do
    attrs = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end) |> drop_blank_secrets()

    settings
    |> cast(
      attrs,
      SmtpFields.fields() ++
        ~w(captcha_provider captcha_site_key captcha_secret pow_max_number pow_with_captcha
           push_provider push_url push_notifications auto_update
           auto_update_hour os_update_checks os_update_alerts syslog_enabled syslog_audit
           syslog_server_logs syslog_host syslog_port syslog_transport syslog_ca_pem record_emergency_calls default_timezone default_locale date_format clock billing_currency)a,
      empty_values: [""]
    )
    |> SmtpFields.validate()
    |> validate_inclusion(:captcha_provider, @captcha_providers)
    |> validate_length(:captcha_site_key, max: 200)
    |> validate_number(:pow_max_number,
      greater_than_or_equal_to: 10_000,
      less_than_or_equal_to: 2_000_000
    )
    |> validate_service_keys()
    |> validate_inclusion(:push_provider, @push_providers)
    |> validate_inclusion(:auto_update, @auto_updates)
    |> validate_number(:auto_update_hour, greater_than_or_equal_to: 0, less_than_or_equal_to: 23)
    |> validate_required([:os_update_checks, :os_update_alerts])
    |> validate_number(:os_update_checks, greater_than: 0, less_than_or_equal_to: 28)
    |> update_change(:syslog_host, &(&1 && String.trim(&1)))
    |> validate_format(:syslog_host, ~r/^[A-Za-z0-9.:-]+$/, message: "a host name or an address")
    |> validate_number(:syslog_port, greater_than: 0, less_than: 65_536)
    |> validate_inclusion(:syslog_transport, @syslog_transports)
    |> validate_required([:syslog_audit, :syslog_server_logs])
    |> then(fn cs ->
      if Enum.any?(~w(syslog_enabled syslog_audit syslog_server_logs)a, &get_field(cs, &1)),
        do: validate_required(cs, [:syslog_host]),
        else: cs
    end)
    |> validate_length(:syslog_ca_pem, max: 100_000)
    |> validate_format(:syslog_ca_pem, @certificates, message: "must be certificates in PEM form")
    |> update_change(:push_url, &(&1 && String.trim(&1)))
    |> validate_change(:push_url, &https_url/2)
    |> then(fn cs ->
      if get_field(cs, :push_provider) == "gateway",
        do: validate_required(cs, [:push_url]),
        else: cs
    end)
    |> validate_change(:default_timezone, &QPBX.Core.Tenant.validate_timezone/2)
    |> validate_inclusion(:default_locale, QPBX.Core.locales())
    |> update_change(:billing_currency, &(&1 && &1 |> String.trim() |> String.upcase()))
    |> validate_format(:billing_currency, ~r/\A[A-Z]{3}\z/,
      message: "is a three-letter currency code, e.g. EUR"
    )
    |> validate_required([:date_format, :clock, :record_emergency_calls])
    |> validate_inclusion(:date_format, DateStyle.dates())
    |> validate_inclusion(:clock, DateStyle.clocks())
  end

  defp https_url(:push_url, url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: h, userinfo: nil, query: nil} when is_binary(h) and h != "" ->
        []

      _ ->
        [push_url: "must be an https address without a query or a login"]
    end
  end

  # An outside service needs its site key and secret (saved now or before).
  defp validate_service_keys(cs) do
    if get_field(cs, :captcha_provider) in ~w(turnstile friendly_captcha captcha_eu) do
      cs
      |> then(
        &if get_field(&1, :captcha_site_key),
          do: &1,
          else: add_error(&1, :captcha_site_key, "can't be blank")
      )
      |> then(
        &if get_field(&1, :captcha_secret),
          do: &1,
          else: add_error(&1, :captcha_secret, "can't be blank")
      )
    else
      cs
    end
  end

  defp drop_blank_secrets(attrs) do
    Enum.reduce(~w(smtp_password captcha_secret), attrs, fn k, acc ->
      if acc[k] == "", do: Map.delete(acc, k), else: acc
    end)
  end
end
