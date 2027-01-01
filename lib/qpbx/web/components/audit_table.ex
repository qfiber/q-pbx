defmodule QPBX.Web.AuditTable do
  @moduledoc "The audit log as a table: when, who, what, on what, the change."
  use QPBX.Web, :html

  attr :id, :string, required: true
  attr :entries, :list, required: true
  attr :emails, :map, required: true
  attr :timezone, :string, default: nil

  attr :tenants, :map,
    default: nil,
    doc: "tenant id => name; adds a tenant column (platform view)"

  slot :col, doc: "one more column", do: attr(:label, :string)
  slot :action

  def audit_table(assigns) do
    ~H"""
    <.live_component
      module={QPBX.Web.PagedTable}
      id={@id}
      rows={@entries}
      search={&search_text(&1, @emails, @tenants)}
      placeholder={gettext("Search by who, what or name")}
      empty={gettext("Nothing recorded yet.")}
    >
      <:col :let={a} label={gettext("When")}>
        <span class="block whitespace-nowrap text-sm font-medium tabular-nums" dir="ltr">
          {local_time(a.inserted_at, @timezone, :clock_seconds)}
        </span>
        <span class="block whitespace-nowrap text-xs text-muted tabular-nums" dir="ltr">
          {local_time(a.inserted_at, @timezone, :date)}
        </span>
      </:col>
      <:col :let={a} :if={@tenants} label={gettext("Organization")}>
        <span class="text-sm">{tenant(a, @tenants)}</span>
      </:col>
      <:col :let={a} :for={col <- @col} label={col.label}>{render_slot(col, a)}</:col>
      <:col :let={a} label={gettext("What happened")}>
        <p class="text-sm">
          <span class="font-semibold">{actor(a, @emails)}</span>
          {what(a.action)}
          <span :if={a.target_label && a.target_id != a.actor_id} class="font-medium" dir="auto">
            {a.target_label}
          </span>
        </p>
        <div :if={shown_changes(a.changes) != []} class="mt-1 flex flex-wrap gap-1">
          <.chip :for={{k, v} <- shown_changes(a.changes)} tone={:plain}>
            <span class="opacity-70">{k}:</span> <span dir="ltr">{value(v)}</span>
          </.chip>
        </div>
      </:col>
      <:action :let={a} :for={action <- @action}>{render_slot(action, a)}</:action>
    </.live_component>
    """
  end

  # A removed tenant's entries keep its name (its id is cleared when the tenant goes).
  defp tenant(%{tenant_id: nil, tenant_label: nil}, _), do: "—"

  defp tenant(%{tenant_id: nil, tenant_label: name}, _),
    do: gettext("%{name} (removed)", name: name)

  defp tenant(a, tenants),
    do: tenants[a.tenant_id] || a.tenant_label || gettext("A removed organization")

  defp search_text(a, emails, tenants) do
    tenant = if tenants, do: tenant(a, tenants), else: ""
    "#{actor(a, emails)} #{what(a.action)} #{a.target_label} #{tenant}"
  end

  @doc "The changed values worth reading, as short `{field, true | false | text}` pairs (ids left out); those already so as they are."
  @spec shown_changes(map() | [{String.t(), boolean() | String.t()}]) ::
          [{String.t(), boolean() | String.t()}]
  def shown_changes(pairs) when is_list(pairs), do: pairs

  def shown_changes(map) do
    map
    |> Enum.reject(fn {k, v} ->
      is_map(v) or v in [nil, "", []] or String.ends_with?(to_string(k), "_id")
    end)
    |> Enum.take(6)
    |> Enum.map(fn {k, v} -> {String.replace(to_string(k), "_", " "), short(v)} end)
  end

  defp value(true), do: gettext("yes")
  defp value(false), do: gettext("no")
  defp value(text), do: text

  defp short(v) when is_boolean(v), do: v
  defp short(v), do: v |> item() |> QPBX.Directory.line(60)

  # A list's items can be maps (a trunk's addresses): their values, side by side.
  defp item(m) when is_map(m), do: m |> Map.values() |> Enum.map_join(" ", &item/1)
  defp item(v) when is_list(v), do: Enum.map_join(v, ", ", &item/1)
  defp item(v), do: to_string(v)

  defp actor(%{actor_type: "system:" <> name}, _), do: gettext("System (%{name})", name: name)

  defp actor(%{actor_type: "api_key"} = a, _),
    do:
      if(a.actor_label,
        do: gettext("API key %{name}", name: a.actor_label),
        else: gettext("API key")
      )

  defp actor(%{actor_id: id, actor_type: "platform_admin"} = a, emails),
    do: emails[id] || a.actor_label || gettext("A removed platform admin")

  defp actor(%{actor_id: id, actor_type: "reseller_admin"} = a, emails),
    do: emails[id] || a.actor_label || gettext("A removed reseller admin")

  defp actor(%{actor_id: id} = a, emails),
    do: emails[id] || a.actor_label || gettext("A removed user")

  # What was done, read after who did it ("Dana turned on two-factor authentication").
  defp what("account.setup"), do: gettext("set up their account")
  defp what("account.totp_enable"), do: gettext("turned on two-factor authentication")
  defp what("account.passkey_add"), do: gettext("added the passkey")
  defp what("account.passkey_remove"), do: gettext("removed the passkey")
  defp what("account.setup_link_issued"), do: gettext("sent a setup link to")
  defp what("account.login_failures_alert"), do: gettext("saw repeated failed logins for")
  defp what("account.login"), do: gettext("signed in")

  defp what("billing.drafted_incomplete"),
    do: gettext("worked out a month's statements without some cells")

  defp what("billing.days_dropped"), do: gettext("dropped the billing days of a removed cell")

  defp what("billing.months_accepted"),
    do: gettext("accepted months a cell says are billed on the directory")

  defp what("billing.months_refused"),
    do: gettext("refused months a cell says are billed on the directory")

  defp what("directory.move_started"), do: gettext("started to move an organization out of")
  defp what("directory.move_asked"), do: gettext("asked for the switch of an organization out of")
  defp what("directory.move_began"), do: gettext("began to switch an organization out of")
  defp what("directory.moved"), do: gettext("switched an organization out of")

  defp what("directory.move_not_switched"),
    do: gettext("could not switch an organization out of")

  defp what("directory.move_cancelled"),
    do: gettext("cancelled the move of an organization out of")

  defp what("directory.move_copy_removal"),
    do: gettext("asked for the removal of a moved organization's copy from")

  defp what("directory.move_copy_removed"),
    do: gettext("noted that a moved organization's copy is removed from")

  defp what("move.started"), do: gettext("began a move between cells")
  defp what("move.ended"), do: gettext("ended a move between cells")
  defp what("move.paused"), do: gettext("paused, for its move to another cell,")
  defp what("move.resumed"), do: gettext("resumed, since it was not moved,")
  defp what("move.gone"), do: gettext("handed to another cell")
  defp what("move.arrived"), do: gettext("took over from another cell")
  defp what("move.removed"), do: gettext("removed the copy left here of")
  defp what("directory.pass_issued"), do: gettext("opened the cell")
  defp what("directory.account_removed"), do: gettext("removed the directory's account")

  defp what("directory.account_finished"),
    do: gettext("ended the password and second factor here, now on the directory, of")

  defp what("directory.cell_handed_up"),
    do: gettext("took over the plans, settings and resellers of")

  defp what("directory.handed_up"),
    do: gettext("handed the plans, settings and resellers up to the directory")

  defp what("directory.reseller_password"),
    do: gettext("gave a cell the mail server password of")

  defp what("account.login_failed"), do: gettext("saw a failed sign-in for")
  defp what("account.sso_failed"), do: gettext("saw a failed single sign-on for")
  defp what("sso.update"), do: gettext("changed the single sign-on settings")
  defp what("sso.delete"), do: gettext("turned single sign-on off")
  defp what("scim.token"), do: gettext("made a new directory sync token for")
  defp what("scim.token_revoke"), do: gettext("turned directory sync off for")
  defp what("user.sso_link"), do: gettext("linked to the organization's sign-in the account")
  defp what("alert_channel.create"), do: gettext("added the alert recipient")
  defp what("alert_channel.update"), do: gettext("changed the alert recipient")
  defp what("alert_channel.delete"), do: gettext("removed the alert recipient")
  defp what("alert_rules.mandatory"), do: gettext("changed the mandatory alert categories")
  defp what("api_key.create"), do: gettext("created the API key")
  defp what("api_key.revoke"), do: gettext("revoked the API key")
  defp what("device.create"), do: gettext("added the device")
  defp what("device.delete"), do: gettext("removed the device")
  defp what("did.create"), do: gettext("added the number")
  defp what("did.update"), do: gettext("changed the number")
  defp what("did.destination"), do: gettext("changed where calls go for")
  defp what("did.delete"), do: gettext("removed the number")
  defp what("edge_ban.lift"), do: gettext("lifted the SIP ban of")

  defp what("edge.office_ip_alert"),
    do: gettext("was warned about failed logins from the office address")

  defp what("platform_limits.update"), do: gettext("changed the platform's limits")
  defp what("fax_mail_settings.update"), do: gettext("changed the limits on faxes by email")
  defp what("edge_settings.update"), do: gettext("changed the SIP protection settings")
  defp what("emergency_route.create"), do: gettext("added the emergency number")
  defp what("emergency_route.delete"), do: gettext("removed the emergency number")
  defp what("extension.create"), do: gettext("created extension")
  defp what("extension.update"), do: gettext("changed extension")
  defp what("extension.delete"), do: gettext("deleted extension")
  defp what("firewall_entry.create"), do: gettext("added the firewall entry")
  defp what("firewall_entry.extend"), do: gettext("extended the firewall entry")
  defp what("firewall_entry.delete"), do: gettext("removed the firewall entry")
  defp what("fraud_block.lift"), do: gettext("lifted the fraud block of")
  defp what("fraud_settings.update"), do: gettext("changed the fraud protection settings")
  defp what("greeting.update"), do: gettext("uploaded a greeting for")
  defp what("greeting.delete"), do: gettext("removed a greeting of")
  defp what("mailbox.update"), do: gettext("changed the voicemail of")
  defp what("mailbox.delete"), do: gettext("removed the voicemail of")
  defp what("notification.resend"), do: gettext("sent a notification again to")
  defp what("number_class.create"), do: gettext("added the destination prefix")
  defp what("number_class.delete"), do: gettext("removed the destination prefix")
  defp what("number_rule.create"), do: gettext("set the number format")
  defp what("number_rule.update"), do: gettext("changed the number format")
  defp what("number_rule.delete"), do: gettext("went back to the default number format")
  defp what("plan.create"), do: gettext("created the plan")
  defp what("plan.update"), do: gettext("changed the plan")
  defp what("platform_admin.create"), do: gettext("added the platform admin")
  defp what("prompt.create"), do: gettext("uploaded the prompt")
  defp what("prompt.delete"), do: gettext("removed the prompt")
  defp what("prompt.hold_music"), do: gettext("changed the music on hold")
  defp what("email_template.update"), do: gettext("reworded an email")
  defp what("email_template.reset"), do: gettext("put an email back to the built-in text")
  defp what("feature_codes.update"), do: gettext("changed the feature codes")
  defp what("parking.update"), do: gettext("changed call parking")
  defp what("call_settings.update"), do: gettext("changed the call settings")
  defp what("recording_policy.update"), do: gettext("changed when calls are recorded")
  defp what("recording.delete"), do: gettext("removed a recording")
  defp what("call.record"), do: gettext("started or stopped recording a call")
  defp what("ivr.create"), do: gettext("created the IVR menu")
  defp what("ivr.update"), do: gettext("changed the IVR menu")
  defp what("ivr.delete"), do: gettext("deleted the IVR menu")
  defp what("time_condition.create"), do: gettext("created the time condition")
  defp what("time_condition.update"), do: gettext("changed the time condition")
  defp what("time_condition.override"), do: gettext("switched the time condition by hand")
  defp what("time_condition.delete"), do: gettext("deleted the time condition")
  defp what("holiday.create"), do: gettext("added the holiday")
  defp what("holiday.delete"), do: gettext("removed the holiday")
  defp what("ring_group.create"), do: gettext("created the ring group")
  defp what("ring_group.update"), do: gettext("changed the ring group")
  defp what("ring_group.delete"), do: gettext("deleted the ring group")
  defp what("queue.create"), do: gettext("created the queue")
  defp what("queue.update"), do: gettext("changed the queue")
  defp what("queue.delete"), do: gettext("deleted the queue")
  defp what("paging_group.create"), do: gettext("created the paging group")
  defp what("paging_group.update"), do: gettext("changed the paging group")
  defp what("paging_group.delete"), do: gettext("deleted the paging group")
  defp what("agent.status"), do: gettext("changed the queue status of")
  defp what("conference.create"), do: gettext("created the conference room")
  defp what("conference.update"), do: gettext("changed the conference room")
  defp what("conference.delete"), do: gettext("deleted the conference room")
  defp what("route.create"), do: gettext("created the route")
  defp what("route.update"), do: gettext("changed the route")
  defp what("route.delete"), do: gettext("deleted the route")
  defp what("session.revoke"), do: gettext("signed out a session of")
  defp what("session.revoke_all"), do: gettext("signed out every session of")
  defp what("sip_credential.create"), do: gettext("created the SIP login")
  defp what("sip_credential.reset_password"), do: gettext("made a new SIP password for")
  defp what("sip_credential.delete"), do: gettext("removed the SIP login")
  defp what("tenant.create"), do: gettext("created the organization")
  defp what("tenant.domain"), do: gettext("changed the domain of")
  defp what("tenant.open"), do: gettext("opened the portal of")
  defp what("tenant.update"), do: gettext("changed the organization")
  defp what("trunk.create"), do: gettext("added the trunk")
  defp what("trunk.update"), do: gettext("changed the trunk")
  defp what("trunk.delete"), do: gettext("deleted the trunk")
  defp what("user.create"), do: gettext("added the user")
  defp what("user.update"), do: gettext("changed the user")
  defp what("user.disable"), do: gettext("disabled the user")
  defp what("user.enable"), do: gettext("enabled the user")
  defp what("user.role"), do: gettext("changed the role of")
  defp what("user.extension"), do: gettext("linked an extension to")
  defp what("user.delete"), do: gettext("removed the user")
  defp what("voicemail.save"), do: gettext("listened to a voicemail of")
  defp what("voicemail.delete"), do: gettext("deleted a voicemail of")
  defp what("webhook.create"), do: gettext("added the webhook")
  defp what("webhook.update"), do: gettext("changed the webhook")
  defp what("webhook.rotate_secret"), do: gettext("made a new secret for the webhook")
  defp what("webhook.resend"), do: gettext("sent a webhook delivery again to")
  defp what("webhook.delete"), do: gettext("removed the webhook")
  defp what("login.unblocked"), do: gettext("lifted a sign-in block")
  defp what(action), do: action
end
