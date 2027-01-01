defmodule QPBX.Notify.Alerts do
  @moduledoc """
  Alerts and who hears of them.

  - `raise/1`: an alert by kind (`QPBX.Notify.Catalogue`) and key. A key that is still open
    (not resolved) is the same alert: the repeat is counted, and recipients hear of repeats at
    most every 15 minutes (`QPBX.Core.PlatformLimits`), grouped ("37 more since 14:02").
    One that got worse is told again at once, also when it was acknowledged before, but not over and over
    (`QPBX.Notify.Alerts.Told`); one that got better only shows it.
  - `acknowledge/2`, `resolve/2`: state changes; a resolved alert tells everyone told of it
    ("back to normal"); webhooks also hear of acknowledgements. Those about blocked addresses end by themselves
    (`resolve_blocked/0`).
  - Recipients: the kind's audience (platform admins, the tenant's admins, the alert's user)
    on the channels each person chose for the category (default by severity; a mandatory
    category always reaches the defaults), plus the tenant's and the platform's shared
    recipients and alert webhooks for the category and severity. A person's email carries
    warning and critical alerts and usage reports (`Catalogue.person_email?/2`). Email is held back in quiet
    hours (not for critical alerts) and beyond 20 emails an hour to one address (the same limits; critical alerts have their own); the portal
    entry is always made (`QPBX.Notify.Alerts.Delivery`).
  """
  import Ecto.Query
  alias QPBX.Events
  alias QPBX.Events.AlertChanged
  alias QPBX.Notify.Alerts.{Alert, Delivery, Preference, Rule, Told}
  alias QPBX.Notify.Catalogue
  alias QPBX.Repo

  @open_key {:unsafe_fragment,
             "(coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'), key) WHERE state <> 'resolved'"}

  ## Raising and changing alerts

  @doc """
  Raises (or repeats) an alert. `attrs`: `kind`, `key`, `title`, `message`, and optionally
  `tenant_id`, `user_id`, `data`, `category` and `severity` (the catalogue's otherwise), `times` (a repeat of
  several at once).
  `{:ok, alert}`; `{:ok, nil}` for a company that moved to another cell, which tells it itself.
  """
  def raise(attrs),
    do: if(moved?(attrs[:tenant_id]), do: {:ok, nil}, else: raise_here(attrs))

  defp moved?(nil), do: false
  defp moved?(id), do: match?(%{moved_to: "" <> _}, QPBX.Core.get_tenant(id))

  defp raise_here(%{kind: kind, key: key} = attrs) do
    {category, _, _} = Catalogue.kind(kind)
    tid = attrs[:tenant_id]

    case open_alert(tid, key) do
      nil ->
        row = new_row(kind, category, attrs)

        # The partial unique index allows one unresolved alert per key: a concurrent raise of
        # the same key loses here and becomes a repeat.
        case Repo.insert_all(Alert, [row],
               on_conflict: :nothing,
               conflict_target: @open_key,
               returning: true
             ) do
          {1, [alert]} -> {:ok, announce(alert, "raised")}
          {0, _} -> repeat(open_alert(tid, key), attrs)
        end

      alert ->
        repeat(alert, attrs)
    end
  end

  defp new_row(kind, category, attrs) do
    now = DateTime.utc_now()
    notice = Catalogue.notice?(kind)
    severity = severity(attrs)

    %{
      id: Ecto.UUID.generate(),
      tenant_id: attrs[:tenant_id],
      key: attrs.key,
      kind: kind,
      category: attrs[:category] || category || "operations",
      severity: severity,
      title: attrs.title,
      message: attrs.message,
      data: attrs[:data] || %{},
      user_id: attrs[:user_id],
      # A notice is something that happened, not a problem: recorded resolved.
      state: if(notice, do: "resolved", else: "open"),
      resolved_at: if(notice, do: DateTime.truncate(now, :second)),
      count: 1,
      repeats: 0,
      notified_at: now,
      told_at: Told.now(nil, severity),
      inserted_at: now,
      updated_at: now
    }
  end

  defp repeat(alert, attrs) do
    now = DateTime.utc_now()
    times = attrs[:times] || 1
    severity = severity(attrs)

    set = [
      severity: severity,
      title: attrs.title,
      message: attrs.message,
      data: attrs[:data] || alert.data,
      updated_at: now
    ]

    # Two at once that both make it worse tell it once: the second finds another severity.
    same =
      from a in Alert,
        where: a.id == ^alert.id and a.severity == ^alert.severity and a.state != "resolved",
        select: a

    changed =
      if news?(alert, severity),
        do: tell_raised(same, inc: [count: times], set: set ++ worse(alert, severity, now)),
        else: Repo.update_all(same, inc: [count: times, repeats: times], set: set)

    case changed do
      {:ok, _} = told -> told
      {1, [alert]} -> repeated(alert, now)
      {0, _} -> __MODULE__.raise(attrs)
    end
  end

  defp severity(%{severity: severity}) when is_binary(severity), do: severity
  defp severity(%{kind: kind}), do: kind |> Catalogue.kind() |> elem(1)

  defp news?(alert, severity),
    do: not Catalogue.at_least?(alert.severity, severity) and not Told.already?(alert, severity)

  # Someone who acknowledged it as it was has not seen this.
  defp worse(alert, severity, now) do
    [
      state: "open",
      acknowledged_at: nil,
      acknowledged_by: nil,
      acknowledged_as: nil,
      repeats: 0,
      notified_at: now,
      told_at: Told.now(alert, severity)
    ]
  end

  defp repeated(alert, now) do
    if repeat_notice?(alert, now) do
      {1, _} =
        Repo.update_all(from(a in Alert, where: a.id == ^alert.id),
          set: [repeats: 0, notified_at: now, told_at: Told.now(alert, alert.severity)]
        )

      # The notice says how many repeats since the last one, and since when: the counts from
      # before the reset.
      announce(alert, "repeated")
      {:ok, %{alert | repeats: 0, notified_at: now}}
    else
      {:ok, alert}
    end
  end

  # Repeats of an event (another attack, another fraud hit) are told at most once per window.
  # Not when someone already acknowledged it, and not for a condition that is still the same
  # (a trunk still down after a restart): those are only counted.
  defp repeat_notice?(alert, now),
    do:
      alert.state == "open" and not Catalogue.condition?(alert.kind) and
        DateTime.diff(now, alert.notified_at) >=
          QPBX.Core.platform_limits().alert_repeat_minutes * 60

  defp open_alert(nil, key),
    do:
      Repo.one(
        from a in Alert, where: is_nil(a.tenant_id) and a.key == ^key and a.state != "resolved"
      )

  defp open_alert(tid, key),
    do:
      Repo.one(
        from a in Alert, where: a.tenant_id == ^tid and a.key == ^key and a.state != "resolved"
      )

  @doc "Acknowledges an open alert (`by`: who, as text). `{:ok, alert}` or `{:error, :not_open}`."
  # Both change the row only if it is still in a state they apply to, in one statement: an
  # alert resolved meanwhile (by a source, by someone else) is never put back.
  def acknowledge(%Alert{} = alert, by) do
    alert.id
    |> change_if(["open"],
      state: "acknowledged",
      acknowledged_at: now(),
      acknowledged_by: by,
      acknowledged_as: alert.severity
    )
    |> told("acknowledged")
  end

  @doc "Resolves an alert; everyone told of it hears it is back to normal."
  def resolve(%Alert{} = alert, _by) do
    alert.id
    |> change_if(["open", "acknowledged"], state: "resolved", resolved_at: now())
    |> told("resolved")
  end

  defp change_if(id, states, set),
    do:
      Repo.update_all(from(a in Alert, where: a.id == ^id and a.state in ^states, select: a),
        set: set
      )

  defp told({1, [alert]}, event), do: {:ok, announce(alert, event)}
  defp told({0, _}, _event), do: {:error, :not_open}

  @doc "Resolves the open alert with this key, if any (sources: the problem went away)."
  def resolve_key(tenant_id, key) do
    case open_alert(tenant_id, key) do
      nil -> :ok
      alert -> with({:ok, _} <- resolve(alert, "system"), do: :ok)
    end
  end

  @doc """
  Resolves the alerts about blocked addresses and failed logins that are over: when the block ends (`until` in the data),
  or a day after the last repeat. A ban by Kamailio comes again as long as the phone tries, so its end is no sign.
  """
  @spec resolve_blocked() :: :ok
  def resolve_blocked do
    now = DateTime.utc_now()
    day_ago = DateTime.add(now, -1, :day)

    over =
      from a in Alert,
        where: a.kind in ~w(brute_force sip_attack) and a.state != "resolved",
        where:
          fragment("(?->>'until')::timestamptz < ?", a.data, type(^now, :utc_datetime_usec)) or
            (is_nil(fragment("?->>'until'", a.data)) and a.updated_at < ^day_ago)

    over |> Repo.all() |> Enum.each(&resolve(&1, "system"))
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  ## Telling people

  @doc "Tells everyone of an alert's event."
  def announce(alert, event), do: publish(alert, event, Delivery.deliver(alert, event))

  @doc """
  Updates the alert of this query and tells everyone that it was raised, both or neither: cut off in between, the next
  `raise/1` finds it as it was. `{:ok, alert}`, or `{0, _}` when the query has none.
  """
  @spec tell_raised(Ecto.Query.t(), keyword()) :: {:ok, Alert.t()} | {0, term()}
  def tell_raised(query, updates) do
    {:ok, result} =
      Repo.transaction(fn ->
        with {1, [alert]} <- Repo.update_all(query, updates),
             do: {alert, Delivery.deliver(alert, "raised")}
      end)

    with {%Alert{} = alert, bells} <- result, do: {:ok, publish(alert, "raised", bells)}
  end

  defp publish(alert, event, bells) do
    Events.publish(%AlertChanged{
      alert_id: alert.id,
      tenant_id: alert.tenant_id,
      event: event,
      kind: alert.kind,
      category: alert.category,
      severity: alert.severity,
      at: DateTime.utc_now()
    })

    Enum.each(bells, &Events.publish/1)
    alert
  end

  ## Preferences and rules

  def preference(type, id), do: Repo.get_by(Preference, account_type: type, account_id: id)

  def mandatory?(category), do: match?(%Rule{mandatory: true}, Repo.get(Rule, category))

  def mandatory_categories, do: Repo.all(from r in Rule, where: r.mandatory, select: r.category)

  @doc "Sets which categories are mandatory (platform admins)."
  def set_mandatory(categories) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    rows =
      for c <- Catalogue.categories(),
          do: %{category: c, mandatory: c in categories, inserted_at: now, updated_at: now}

    Repo.insert_all(Rule, rows,
      on_conflict: {:replace, [:mandatory, :updated_at]},
      conflict_target: :category
    )

    :ok
  end

  def save_preference(type, id, tenant_id, attrs) do
    (preference(type, id) || %Preference{account_type: type, account_id: id, tenant_id: tenant_id})
    |> Preference.changeset(attrs)
    |> Repo.insert_or_update()
  end
end
