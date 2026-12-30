defmodule QPBX.Notify.Catalogue do
  @moduledoc """
  The alert catalogue: each kind's category, severity and default audience (spec,
  "Notifications and alerts"). Audiences: `:platform_admins`, `:tenant_admins` (of the alert's
  tenant), `:user` (the alert's user). A platform alert (no tenant) never goes to tenant
  admins. `:account`: the person in the alert's data (`account_type`, `account_id`), a
  platform admin or a user. Sources raise alerts by kind (`QPBX.Notify.Sources`); `test` is the
  test notification. Notices (`notice?/1`) are things that happened, not problems: they are
  recorded resolved (no acknowledging, no "back to normal"). Conditions (`condition?/1`) are
  states that last until resolved (a trunk down, a service down): raising one again while it
  is open is not news, so it is counted without telling anyone again.
  """
  @notices ~w(emergency_call login_new_ip failed_2fa usage_threshold usage_summary missed_call voicemail
              os_security_update os_updates cell_notice)
  @conditions ~w(service_down queue_backlog trunk_down disk backup_failed certificate_expiring
                 device_offline address_changed failover upgrade_failed release_available
                 emergency_gap recording_storage recording_storage_full cell_silent
                 cell_more)
  @categories ~w(emergency security health usage operations personal)
  @severities ~w(info warning critical)

  @kinds %{
    "test" => {nil, "info", [:platform_admins, :tenant_admins]},
    "emergency_call" => {"emergency", "critical", [:tenant_admins]},
    "emergency_gap" => {"emergency", "critical", [:platform_admins]},
    # A ban that worked: handled, and routine on the internet (hundreds a day), so information.
    "sip_attack" => {"security", "info", [:platform_admins, :tenant_admins]},
    "office_ip_limit" => {"security", "warning", [:platform_admins, :tenant_admins]},
    "brute_force" => {"security", "warning", [:tenant_admins, :platform_admins]},
    "unusual_activity" => {"security", "critical", [:tenant_admins, :platform_admins]},
    "fraud_block" => {"security", "critical", [:tenant_admins]},
    "fax_mail_forged" => {"security", "warning", [:tenant_admins]},
    "login_new_ip" => {"security", "warning", [:account]},
    "failed_2fa" => {"security", "warning", [:account]},
    "service_down" => {"health", "critical", [:platform_admins]},
    "crash_loop" => {"health", "critical", [:platform_admins]},
    "queue_backlog" => {"health", "warning", [:platform_admins]},
    "failover" => {"health", "critical", [:platform_admins]},
    "trunk_down" => {"health", "critical", [:platform_admins, :tenant_admins]},
    "call_quality" => {"health", "warning", [:platform_admins]},
    "disk" => {"health", "warning", [:platform_admins]},
    "backup_failed" => {"health", "warning", [:platform_admins]},
    "upgrade_failed" => {"health", "critical", [:platform_admins]},
    "release_available" => {"operations", "info", [:platform_admins]},
    # On a directory: a cell not heard of, and what its cells tell of their own (`Notify.CellAlerts`).
    "cell_silent" => {"health", "critical", [:platform_admins]},
    "cell_more" => {"operations", "warning", [:platform_admins]},
    "cell_alert" => {nil, "warning", [:platform_admins]},
    "cell_notice" => {nil, "warning", [:platform_admins]},
    "os_security_update" => {"security", "warning", [:platform_admins]},
    "os_updates" => {"operations", "warning", [:platform_admins]},
    "certificate_expiring" => {"health", "warning", [:platform_admins]},
    "usage_threshold" => {"usage", "info", [:tenant_admins]},
    "limit_reached" => {"usage", "critical", [:tenant_admins]},
    "usage_summary" => {"usage", "info", [:tenant_admins]},
    "recording_storage" => {"usage", "warning", [:tenant_admins, :platform_admins]},
    "recording_storage_full" => {"usage", "critical", [:tenant_admins, :platform_admins]},
    "device_offline" => {"operations", "warning", [:tenant_admins]},
    "address_changed" => {"operations", "warning", [:tenant_admins]},
    "poor_call_quality" => {"health", "warning", [:tenant_admins]},
    "webhook_dead" => {"operations", "warning", [:tenant_admins]},
    "crm_paused" => {"operations", "warning", [:tenant_admins]},
    "wakeup_failed" => {"operations", "warning", [:tenant_admins]},
    "agent_change" => {"operations", "warning", [:tenant_admins]},
    "missed_call" => {"personal", "info", [:user]},
    "voicemail" => {"personal", "info", [:user]}
  }

  def categories, do: @categories
  @doc "Alerts about phones (offline, left at an old address), which a person may switch off."
  def phone?(kind), do: kind in ~w(device_offline address_changed)

  def notice?(kind), do: kind in @notices
  def condition?(kind), do: kind in @conditions
  def severities, do: @severities
  def kinds, do: Map.keys(@kinds)

  @doc "`{category, severity, audience}` of a kind (`test`: the category is chosen when sent)."
  def kind(kind), do: Map.fetch!(@kinds, kind)

  @doc "The kinds that a company's admins, and its reseller's, are told of."
  def for_company_admins,
    do: for({kind, {_, _, audience}} <- @kinds, :tenant_admins in audience, do: kind)

  @doc "The kinds that platform admins are told of."
  def for_platform_admins,
    do: for({kind, {_, _, audience}} <- @kinds, :platform_admins in audience, do: kind)

  @doc """
  A person's channels when they chose none: the portal, email and push (push reaches only a
  user with an extension, when notification pushes are on). A person's email carries
  warning and critical alerts, and usage reports at any severity (a threshold crossed, the
  monthly summary: what the email is for); other info stays in the portal. Shared recipients
  choose their own minimum severity.
  """
  def default_channels, do: ~w(portal email push)

  @doc "The same for a company's alerts by kind of account: a reseller's admins ask for email."
  def default_channels("reseller_admin"), do: ~w(portal)
  def default_channels(_), do: default_channels()

  @doc "Every channel a person can choose."
  def person_channels, do: ~w(portal email push)

  @doc """
  True when a person's push channel carries this alert: personal notices (missed calls,
  voicemail) and warning and critical alerts; the rest stays in the portal.
  """
  def person_push?(kind, severity),
    do: severity in ~w(critical warning) or kind in ~w(missed_call voicemail)

  @doc "True when a person's email channel carries this alert (its kind and severity)."
  def person_email?(kind, severity),
    do: severity in ~w(critical warning) or kind in ~w(usage_threshold usage_summary)

  @doc "True when `severity` is at least `min`."
  def at_least?(severity, min), do: rank(severity) >= rank(min)

  defp rank("critical"), do: 2
  defp rank("warning"), do: 1
  defp rank(_), do: 0
end
