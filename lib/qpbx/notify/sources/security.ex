defmodule QPBX.Notify.Sources.Security do
  @moduledoc """
  Security alerts (for `QPBX.Notify.Sources.actions/1`): Kamailio bans (`EdgeBanned`: failed
  SIP logins against a tenant's domain are that tenant's brute force; floods, scanners and rate
  bans are platform SIP attacks), office IPs that would have been banned (`EdgeAlert`), fraud
  rules (`FraudAlert`: blocked or not), portal logins (`LoginAlert`: a new address, a failed
  2FA code, failures on an account, a blocked address).
  """
  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Core
  alias QPBX.Events.{EdgeAlert, EdgeBanned, FaxMailForged, FraudAlert, LoginAlert}
  alias QPBX.Notify.AlertText

  @doc "The alerts a security event calls for."
  def actions(%EdgeBanned{reason: "auth failures", domain: domain} = e) when is_binary(domain) do
    where = if e.port, do: "#{e.ip}:#{e.port}", else: e.ip

    [
      {:raise,
       AlertText.put(
         %{
           kind: "brute_force",
           key: "sip_auth:#{e.ip}",
           tenant_id: Core.tenant_id_for_domain(domain),
           data: %{ip: e.ip, port: e.port, domain: domain, login: e.login}
         },
         {dgettext_noop("alerts", "Failed SIP logins from %{ip}"), %{ip: e.ip}},
         banned_text(where, domain, e.login)
       )}
    ]
  end

  def actions(%EdgeBanned{} = e) do
    where = if e.port, do: "#{e.ip}:#{e.port}", else: e.ip

    [
      {:raise,
       AlertText.put(
         %{
           kind: "sip_attack",
           key: "sip_attack",
           data: %{ip: e.ip, port: e.port, reason: e.reason}
         },
         {dgettext_noop("alerts", "SIP attack: %{reason}"), %{reason: e.reason}},
         {dgettext_noop("alerts", "%{address} was banned (%{reason})."),
          %{address: where, reason: e.reason}}
       )}
    ]
  end

  def actions(%EdgeAlert{ip: ip, reason: reason}),
    do: [
      {:raise,
       AlertText.put(
         %{kind: "office_ip_limit", key: "office_ip:#{ip}", data: %{ip: ip, reason: reason}},
         {dgettext_noop("alerts", "Office IP %{ip} would have been banned"), %{ip: ip}},
         {dgettext_noop(
            "alerts",
            "%{ip} hit the %{reason} limit. It is an office address, so it was not banned; check the phones there."
          ), %{ip: ip, reason: reason}}
       )}
    ]

  def actions(%FraudAlert{blocked: true} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "fraud_block",
           key: "fraud:#{e.rule}",
           tenant_id: e.tenant_id,
           data: %{rule: e.rule}
         },
         {dgettext_noop("alerts", "Outbound calls blocked: %{rule}"), %{rule: e.rule}},
         {dgettext_noop(
            "alerts",
            "A fraud rule blocked the organization's outbound calls: %{detail}. A platform admin can lift the block."
          ), %{detail: e.detail}}
       )}
    ]

  def actions(%FraudAlert{} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "unusual_activity",
           key: "unusual:#{e.rule}",
           tenant_id: e.tenant_id,
           data: %{rule: e.rule}
         },
         {dgettext_noop("alerts", "Unusual calling: %{rule}"), %{rule: e.rule}},
         {"%{detail}", %{detail: e.detail || e.rule}}
       )}
    ]

  def actions(%LoginAlert{kind: "new_ip"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "login_new_ip",
           key: "login_ip:#{e.account_id}:#{e.ip}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Login from a new address"), %{}},
         {dgettext_noop(
            "alerts",
            "Your account logged in from %{ip}, an address it has not used lately. If this was not you, change your password and end your other sessions."
          ), %{ip: e.ip}}
       )}
    ]

  def actions(%LoginAlert{kind: "failed_2fa"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "failed_2fa",
           key: "2fa:#{e.account_id}:#{System.unique_integer([:positive])}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Wrong two-factor code"), %{}},
         {dgettext_noop(
            "alerts",
            "Your password was right but the code was wrong, from %{ip}. If this was not you, change your password."
          ), %{ip: e.ip}}
       )}
    ]

  def actions(%LoginAlert{kind: "account_failures"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "brute_force",
           key: "portal_account:#{e.account_id}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Failed portal logins on an account"), %{}},
         {dgettext_noop("alerts", "%{detail} on one portal account."), %{detail: e.detail}}
       )}
    ]

  def actions(%LoginAlert{kind: "ip_blocked"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{kind: "brute_force", key: "portal_ip:#{e.ip}", data: %{ip: e.ip, until: e.until}},
         {dgettext_noop("alerts", "Address blocked after failed portal logins"), %{}},
         {dgettext_noop("alerts", "%{ip} is blocked for %{time} after failed logins."),
          %{ip: e.ip, time: e.detail}}
       )}
    ]

  def actions(%FaxMailForged{} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "fax_mail_forged",
           key: "fax_mail:#{e.sender}",
           tenant_id: e.tenant_id,
           data: %{sender: e.sender, ip: e.ip}
         },
         {dgettext_noop("alerts", "Refused a fax by email from %{sender}"), %{sender: e.sender}},
         {dgettext_noop(
            "alerts",
            "An email from the server %{ip} asked to send a fax as %{sender}, but nothing proved it was really from them, so nothing was sent. If they did send it, their mail domain's SPF or DKIM records need fixing."
          ), %{ip: e.ip, sender: e.sender}}
       )}
    ]

  def actions(_), do: []

  defp account(e), do: %{account_type: e.account_type, account_id: e.account_id, ip: e.ip}

  # The login tells the admin which device to stop (often a deleted one still registering).
  defp banned_text(where, domain, nil),
    do:
      {dgettext_noop(
         "alerts",
         "%{address} was banned after repeated failed logins to %{domain}."
       ), %{address: where, domain: domain}}

  defp banned_text(where, domain, login),
    do:
      {dgettext_noop(
         "alerts",
         "%{address} was banned after repeated failed logins to %{domain}, last as %{login}. A deleted device that still registers looks like this: remove the account from it."
       ), %{address: where, domain: domain, login: login}}
end
