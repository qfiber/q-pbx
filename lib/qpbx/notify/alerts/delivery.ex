defmodule QPBX.Notify.Alerts.Delivery do
  @moduledoc """
  Telling people of an alert event (for `QPBX.Notify.Alerts`): the kind's audience on the
  channels each person chose for the category (default by severity; a mandatory category
  always reaches the defaults), the tenant's reseller's admins (the portal; email only where
  they chose it), plus the tenant's and the platform's shared recipients and alert webhooks. Email is held back in quiet hours (not for critical alerts) and beyond
  the platform's `alert_emails_per_hour` to one address; the portal entry is always made.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Events
  alias QPBX.Events.NotificationsChanged
  alias QPBX.Notify.{AlertEmail, Alerts, AlertWebhook, Catalogue, Push, PushNotification}
  alias QPBX.Notify.Alerts.{Alert, Channel, Notification, Preference}
  alias QPBX.Repo

  @doc false
  # Every notification for one alert event: people, shared recipients, webhooks.
  def deliver(alert, event) do
    people = if event == "acknowledged", do: [], else: people(alert)
    mandatory = Alerts.mandatory?(alert.category)

    for person <- people,
        channel <- channels(person, alert, mandatory),
        do: notify_person(alert, event, person, channel)

    for ch <- shared(alert),
        event != "acknowledged" or ch.kind == "webhook",
        do: notify_channel(alert, event, ch)

    :ok
  end

  defp people(%Alert{kind: kind, tenant_id: tid, user_id: uid, data: data}) do
    {_, _, audience} = Catalogue.kind(kind)

    audience
    |> Enum.flat_map(fn
      :platform_admins ->
        Enum.map(Core.list_platform_admins(), &person("platform_admin", &1, nil))

      :tenant_admins when is_binary(tid) ->
        tenant_admins(tid) ++ reseller_admins(tid)

      :user when is_binary(uid) ->
        uid |> Core.get_user() |> List.wrap() |> Enum.map(&person("user", &1, &1.tenant_id))

      :account ->
        account(data)

      _ ->
        []
    end)
    |> Enum.uniq_by(& &1.id)
  end

  defp account(%{"account_type" => "platform_admin", "account_id" => id}),
    do:
      id
      |> Core.get_platform_admin()
      |> List.wrap()
      |> Enum.map(&person("platform_admin", &1, nil))

  defp account(%{"account_type" => "user", "account_id" => id}),
    do: id |> Core.get_user() |> List.wrap() |> Enum.map(&person("user", &1, &1.tenant_id))

  defp account(%{"account_type" => "reseller_admin", "account_id" => id}),
    do:
      id
      |> Core.get_reseller_admin()
      |> List.wrap()
      |> Enum.map(&person("reseller_admin", &1, nil))

  defp account(_), do: []

  # None while the reseller is suspended: they cannot sign in.
  defp reseller_admins(tid) do
    case Repo.preload(Core.get_tenant(tid), :reseller) do
      %{reseller: %{suspended_at: nil} = reseller} ->
        Enum.map(Core.list_reseller_admins(reseller), &person("reseller_admin", &1, nil))

      _ ->
        []
    end
  end

  defp tenant_admins(tid) do
    for u <- Core.list_users(%Core.Scope{kind: :platform}, %Core.Tenant{id: tid}),
        Core.User.role(u) == "tenant_admin",
        do: person("user", u, tid)
  end

  defp person(type, account, tid),
    do: %{
      type: type,
      id: account.id,
      email: account.email,
      locale: account.locale,
      tenant_id: tid
    }

  # The person's channels for the category (default by severity); quiet hours and the cap
  # are applied when sending. Phone alerts switched off: none (a mandatory category still
  # reaches them).
  defp channels(person, alert, mandatory) do
    pref = Alerts.preference(person.type, person.id)

    if pref && !pref.phone_alerts && Catalogue.phone?(alert.kind) && !mandatory,
      do: [],
      else: chosen_channels(pref, alert, mandatory, defaults(person, alert))
  end

  # Their own sign-ins (no tenant) reach reseller admins as everyone.
  defp defaults(%{type: type}, %Alert{tenant_id: tid}) when is_binary(tid),
    do: Catalogue.default_channels(type)

  defp defaults(_, _), do: Catalogue.default_channels()

  defp chosen_channels(pref, alert, mandatory, defaults) do
    chosen = (pref && Map.get(pref.channels, alert.category)) || defaults
    chosen = if mandatory, do: Enum.uniq(chosen ++ defaults), else: chosen

    chosen =
      if Catalogue.person_email?(alert.kind, alert.severity),
        do: chosen,
        else: chosen -- ["email"]

    if Catalogue.person_push?(alert.kind, alert.severity), do: chosen, else: chosen -- ["push"]
  end

  defp shared(%Alert{tenant_id: tid} = alert) do
    q = from c in Channel, where: c.enabled and ^alert.category in c.categories

    q =
      if tid,
        do: where(q, [c], c.tenant_id == ^tid or is_nil(c.tenant_id)),
        else: where(q, [c], is_nil(c.tenant_id))

    q |> Repo.all() |> Enum.filter(&Catalogue.at_least?(alert.severity, &1.min_severity))
  end

  defp notify_person(alert, event, person, "portal") do
    insert(%Notification{
      tenant_id: person.tenant_id,
      alert_id: alert.id,
      event: event,
      channel: "portal",
      account_type: person.type,
      account_id: person.id,
      status: "sent"
    })

    Events.publish(%NotificationsChanged{
      account_type: person.type,
      account_id: person.id,
      at: DateTime.utc_now()
    })
  end

  defp notify_person(alert, event, person, "email") do
    base = %Notification{
      tenant_id: person.tenant_id,
      alert_id: alert.id,
      event: event,
      channel: "email",
      account_type: person.type,
      account_id: person.id,
      address: person.email
    }

    case hold_back(alert, person, person.email) do
      nil -> email(base, person.locale, alert)
      reason -> insert(%{base | status: "skipped", reason: reason})
    end
  end

  # The Meow app on the person's phone: a user with an extension, when the alert is raised and
  # notification pushes are on.
  defp notify_person(alert, "raised", %{type: "user"} = person, "push") do
    with true <- Push.notifications?() and Push.ready?(person.tenant_id),
         {domain, extension} <- push_target(person) do
      n =
        insert(%Notification{
          tenant_id: person.tenant_id,
          alert_id: alert.id,
          event: "raised",
          channel: "push",
          account_type: "user",
          account_id: person.id,
          address: extension <> "@" <> domain
        })

      {:ok, _} =
        Oban.insert(
          PushNotification.new(%{
            "notification_id" => n.id,
            "extension" => extension,
            "locale" => person.locale || "en"
          })
        )
    end
  end

  defp notify_person(_, _, _, _), do: :ok

  defp push_target(%{id: id, tenant_id: tid}) do
    with %{extension_id: ext_id} = user when is_binary(ext_id) <- Core.get_user(id),
         %{sip_domain: domain} <- Core.get_tenant(tid) do
      ext = Core.get_extension!(Core.scope_for(user), ext_id)
      {domain, ext.number}
    else
      _ -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  defp notify_channel(alert, event, %Channel{kind: "email"} = ch) do
    base = %Notification{
      tenant_id: alert.tenant_id,
      alert_id: alert.id,
      event: event,
      channel: "email",
      alert_channel_id: ch.id,
      address: ch.address
    }

    if over_cap?(ch.address),
      do: insert(%{base | status: "skipped", reason: "rate_cap"}),
      else: email(base, "en", alert)
  end

  defp notify_channel(alert, event, %Channel{kind: "webhook"} = ch) do
    if ch.format == "alertmanager" and event == "acknowledged" do
      :ok
    else
      n =
        insert(%Notification{
          tenant_id: alert.tenant_id,
          alert_id: alert.id,
          event: event,
          channel: "webhook",
          alert_channel_id: ch.id,
          address: ch.address
        })

      {:ok, _} = Oban.insert(AlertWebhook.new(%{"notification_id" => n.id}))
    end
  end

  # An email with its own acknowledge link (the token is only in the email). A repeat carries
  # its count and since when: the alert's own are reset once told.
  defp email(base, locale, alert) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
    n = insert(%{base | ack_token_hash: :crypto.hash(:sha256, token)})

    args = %{"notification_id" => n.id, "token" => token, "locale" => locale || "en"}

    args =
      if base.event == "repeated",
        do: Map.merge(args, %{"count" => alert.repeats, "since" => alert.notified_at}),
        else: args

    {:ok, _} = Oban.insert(AlertEmail.new(args))

    n
  end

  defp hold_back(alert, person, address) do
    cond do
      alert.severity != "critical" and quiet?(person) -> "quiet_hours"
      over_cap?(address) -> "rate_cap"
      true -> nil
    end
  end

  defp quiet?(person) do
    with %Preference{quiet_start: a, quiet_end: b} = pref
         when is_integer(a) and is_integer(b) and a != b <-
           Alerts.preference(person.type, person.id),
         {:ok, local} <- DateTime.now(pref.timezone || tenant_zone(person.tenant_id)) do
      h = local.hour
      if a < b, do: h >= a and h < b, else: h >= a or h < b
    else
      _ -> false
    end
  end

  defp tenant_zone(nil), do: "Etc/UTC"
  defp tenant_zone(tid), do: Core.get_tenant!(tid).timezone

  defp over_cap?(address) do
    since = DateTime.add(DateTime.utc_now(), -3600)

    Repo.aggregate(
      from(n in Notification,
        where:
          n.channel == "email" and n.address == ^address and n.inserted_at > ^since and
            n.status in ["pending", "sent"]
      ),
      :count
    ) >= QPBX.Core.platform_limits().alert_emails_per_hour
  end

  defp insert(n), do: Repo.insert!(n)
end
