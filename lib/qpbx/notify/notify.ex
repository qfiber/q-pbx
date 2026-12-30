defmodule QPBX.Notify do
  @moduledoc """
  Public API of the notify area: account emails (setup link, voicemail) and the notification
  service (alerts, notifications, preferences, shared recipients and alert webhooks).
  See `lib/qpbx/notify/README.md`.
  """
  use Boundary,
    deps: [QPBX.Storage, QPBX.Repo, QPBX.Core, QPBX.Events, QPBX.Integrations],
    exports: [
      Catalogue,
      Sources,
      Alerts.Alert,
      Alerts.Notification,
      Alerts.Channel,
      Alerts.Preference
    ]

  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Core.SharedResellers
  alias QPBX.Notify.{Mail, SetupLinkEmail, VoicemailEmail}

  @doc """
  A reseller's or company's logo for one theme ("light" or "dark") from an upload: checked
  (`QPBX.Core.check_logo/1`), stored encrypted, set on its owner (the old file removed).
  `nil` removes it. Emails carry it too.
  """
  def put_brand_logo(reseller, theme, bin, actor),
    do: store_logo(bin, &QPBX.Core.put_brand_logo(reseller, theme, &1, actor))

  @doc "The same for a reseller copied from a directory (`QPBX.Core.SharedResellers`)."
  def copy_brand_logo(reseller, theme, bin),
    do: store_logo(bin, &SharedResellers.put_logo(reseller, theme, &1))

  defp store_logo(nil, put), do: set_logo(nil, put)

  defp store_logo(bin, put) when is_binary(bin) do
    with {:ok, _type} <- QPBX.Core.check_logo(bin),
         {:ok, key} <- QPBX.Storage.put("brand", bin),
         do: set_logo(key, put)
  end

  @doc "Deletes a reseller (`QPBX.Core.delete_reseller/2`) and its logo files."
  def delete_reseller(reseller, actor),
    do: reseller |> QPBX.Core.delete_reseller(actor) |> without_logos()

  @doc "The same for a copy its directory has no more."
  def remove_copied_reseller(reseller),
    do: reseller |> SharedResellers.remove() |> without_logos()

  defp without_logos({:ok, r}) do
    delete_logos([r.logo_light, r.logo_dark])
    {:ok, r}
  end

  defp without_logos(error), do: error

  @doc "Deletes logo files (nil: none) that no reseller or company has any more."
  def delete_logos(keys) do
    for key <- keys, key, do: QPBX.Storage.delete(key)
    :ok
  end

  defp set_logo(key, put) do
    case put.(key) do
      {:ok, reseller, old} ->
        if old, do: QPBX.Storage.delete(old)
        {:ok, reseller}

      error ->
        if key, do: QPBX.Storage.delete(key)
        error
    end
  end

  @doc "A reseller's or company's logo for a theme: `{:ok, content_type, bytes}`, or `:error` when it has none."
  def brand_logo(reseller, theme) when theme in ~w(light dark) do
    reseller |> Map.get(String.to_existing_atom("logo_" <> theme)) |> logo_file()
  end

  @doc false
  def logo_file(key) do
    with true <- is_binary(key),
         {:ok, bin} <- QPBX.Storage.get(key),
         {:ok, type} <- QPBX.Core.check_logo(bin) do
      {:ok, type, bin}
    else
      _ -> :error
    end
  end

  @doc """
  Queues the setup-link email (Oban queue `notify`). `account` needs `email`, `name` and
  `locale` (nil falls back to English). The link is stored in the job encrypted. `kind`: `setup_link_moved` for someone
  whose sign-in in a cell it replaces.
  """
  def deliver_setup_link(%{email: email, name: name} = account, url, kind \\ "setup_link")
      when is_binary(url) do
    %{
      "email" => email,
      "name" => name,
      "locale" => Map.get(account, :locale) || "en",
      # A tenant user's link goes through the tenant's own server if it has one (#17).
      "tenant_id" => Map.get(account, :tenant_id),
      "sealed_url" => SetupLinkEmail.seal(url),
      "kind" => kind
    }
    |> SetupLinkEmail.new()
    |> Oban.insert()
  end

  @doc """
  Queues the email for a new voicemail. `vm`: email, locale, extension, caller, caller_name,
  duration, at, format, and file_key (nil: no audio attached).
  """
  def deliver_voicemail(%{email: email} = vm) when is_binary(email) do
    vm
    |> Map.put(:timezone, timezone(vm[:tenant_id]))
    |> Map.take([
      :tenant_id,
      :timezone,
      :email,
      :locale,
      :extension,
      :caller,
      :caller_name,
      :duration,
      :format,
      :file_key
    ])
    |> Map.put(:at, vm.at |> DateTime.truncate(:second) |> DateTime.to_iso8601())
    |> VoicemailEmail.new()
    |> Oban.insert()
  end

  @doc """
  Queues the email of a received fax to each recipient. `fax`: emails, locale, box, sender,
  pages, at (DateTime), fax_id, file_key (the PDF in storage).
  """
  def deliver_fax(%{emails: emails} = fax) do
    at = fax.at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    jobs =
      for email <- emails,
          do:
            QPBX.Notify.FaxEmail.new(%{
              tenant_id: fax[:tenant_id],
              timezone: timezone(fax[:tenant_id]),
              email: email,
              locale: fax.locale,
              box: fax.box,
              sender: fax.sender,
              pages: fax.pages,
              at: at,
              fax_id: fax.fax_id,
              file_key: fax.file_key
            })

    Oban.insert_all(jobs)
    :ok
  end

  @doc """
  Queues the report of a sent fax to whoever sent it. `report`: email, locale, to, status
  ("sent" or "failed"), pages, attempts, reason, at (DateTime). The status is said in the
  email's language.
  """
  def deliver_fax_report(%{email: email} = r) when is_binary(email) do
    status =
      Gettext.with_locale(QPBX.Notify.Gettext, r.locale, fn ->
        if r.status == "sent", do: gettext("sent"), else: gettext("not sent")
      end)

    %{
      tenant_id: r[:tenant_id],
      timezone: timezone(r[:tenant_id]),
      email: email,
      locale: r.locale,
      to: r.to,
      status: status,
      sent: r.status == "sent",
      pages: r.pages,
      attempts: r.attempts,
      reason: r.reason || "",
      at: r.at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }
    |> QPBX.Notify.FaxReportEmail.new()
    |> Oban.insert()

    :ok
  end

  @doc """
  Queues the email that says why a message to a fax address was not faxed. `refusal`: tenant_id,
  email, locale, to (the fax addresses), reason (`not_allowed`, `number`, `file_type`, `no_file`,
  `documents`, `too_large`, `recipients`) and detail (the address or the file's name).
  """
  def deliver_fax_refusal(%{email: email} = r) when is_binary(email) do
    {:ok, _} =
      r
      |> Map.take([:tenant_id, :email, :locale, :to, :reason, :detail])
      |> QPBX.Notify.FaxRefusedEmail.new()
      |> Oban.insert()

    :ok
  end

  ## Push (QPBX.Notify.Push)

  @doc "Whether the installation has a push provider."
  defdelegate push_enabled?, to: QPBX.Notify.Push, as: :enabled?

  @doc "Whether a tenant can wake phones (a provider, and its own token for this gateway)."
  defdelegate push_ready?(tenant_id), to: QPBX.Notify.Push, as: :ready?

  @doc """
  Wakes an extension's phones for a call: `%{tenant_id, extension, call_token, caller_number,
  caller_name}`; `{:ok, %{sent, failed, removed}}` or `{:error, reason}` (`:off`, `:no_token`,
  `:paused`, the gateway's).
  """
  defdelegate push_wake(wake), to: QPBX.Notify.Push, as: :wake

  @doc "Stops a wake-up before the call reached the phone: `%{tenant_id, extension, call_token, reason}`."
  defdelegate push_cancel(cancel), to: QPBX.Notify.Push, as: :cancel

  @doc "Checks a tenant's token with the gateway: `:ok` or `{:error, plain words | :off | :no_token}`."
  defdelegate push_test(tenant_id), to: QPBX.Notify.Push, as: :test

  @doc "The installation's email settings (host, port, username, from), the portal's fallback."
  defdelegate installation_email(), to: QPBX.Notify.Mail, as: :installation

  @doc """
  Sends a test email to `to` now, with the current settings (a tenant's or reseller's
  own server when `owner`, a tenant's id or a reseller, uses one): `:ok`, or `{:error, reason}` in plain words (the
  settings page shows it).
  """
  def send_test_email(to, locale \\ "en", owner \\ nil) when is_binary(to) do
    m = QPBX.Notify.EmailTemplates.render("test", locale, %{tenant_id: owner})
    from = Mail.sender(owner)
    email = Swoosh.Email.new(to: to, from: from, subject: m.subject) |> Mail.body(m)

    case Mail.deliver(email, owner) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, QPBX.Notify.AlertEmail.readable(reason)}
    end
  end

  ## Email texts (QPBX.Notify.EmailTemplates): platform admins reword them per language

  alias QPBX.Notify.EmailTemplates
  defdelegate email_kinds(), to: EmailTemplates, as: :kinds
  defdelegate email_placeholders(kind), to: EmailTemplates, as: :placeholders
  defdelegate email_required(kind), to: EmailTemplates, as: :required
  defdelegate list_email_templates(), to: EmailTemplates, as: :list
  defdelegate email_template(kind, locale), to: EmailTemplates, as: :get
  defdelegate change_email_template(kind, locale, attrs \\ %{}), to: EmailTemplates, as: :change
  defdelegate save_email_template(kind, locale, attrs, actor), to: EmailTemplates, as: :save
  defdelegate reset_email_template(kind, locale, actor), to: EmailTemplates, as: :reset
  defdelegate render_email(kind, locale, values, opts \\ []), to: EmailTemplates, as: :render
  defdelegate email_sample(kind), to: EmailTemplates, as: :sample

  @doc "The email texts' part of what a directory copies to its cells (`QPBX.Core.SharedSettings`)."
  defdelegate shared_settings(), to: EmailTemplates, as: :shared

  @doc "Writes that part in a cell, in the caller's transaction: `{:ok, changed}` or `{:error, text}`."
  defdelegate apply_shared_settings(content), to: EmailTemplates, as: :apply_shared

  @doc "The reworded emails whose built-in text is sent instead: theirs would send a one-time link elsewhere."
  defdelegate email_templates_not_used(), to: EmailTemplates, as: :not_used

  @doc "The copied email texts are the cell's own from here on, in the caller's transaction."
  defdelegate own_shared_settings(), to: EmailTemplates, as: :own

  ## Alerts (QPBX.Notify.Alerts) and the service around them (QPBX.Notify.Inbox)

  alias QPBX.Notify.{Alerts, CellAlerts, Inbox}

  @doc """
  The time zone times in a tenant's emails are shown in (its own; UTC for the platform or a
  tenant that is gone).
  """
  def timezone(nil), do: "Etc/UTC"

  def timezone(tenant_id) do
    case QPBX.Core.get_tenant(tenant_id) do
      %{timezone: tz} when is_binary(tz) -> tz
      _ -> "Etc/UTC"
    end
  end

  @doc "An alert's `{title, message}` in `locale` (`QPBX.Notify.AlertText`): the portal shows these."
  defdelegate alert_text(alert, locale), to: QPBX.Notify.AlertText, as: :localize

  @doc "The same in every language for a cell's directory (`QPBX.Notify.AlertText.texts/1`)."
  defdelegate alert_texts(alert), to: QPBX.Notify.AlertText, as: :texts

  @doc "Raises or repeats an alert (sources): see `QPBX.Notify.Alerts.raise/1`."
  defdelegate raise_alert(attrs), to: Alerts, as: :raise
  @doc "Resolves the open alert with this key, if any (the problem went away)."
  defdelegate resolve_alert_key(tenant_id, key), to: Alerts, as: :resolve_key

  @doc "In a directory's cell: its alerts of no company, for the heartbeat (`QPBX.Notify.CellAlerts`)."
  defdelegate alerts_for_directory(), to: CellAlerts, as: :told
  @doc "The ids of all that are open, also those not among them."
  defdelegate open_for_directory(), to: CellAlerts, as: :open
  @doc "How many of them a cell tells at most, and of those ids."
  defdelegate most_cell_alerts(), to: CellAlerts, as: :most
  defdelegate most_open_cell_alerts(), to: CellAlerts, as: :most_open

  @doc "In a cell whose directory is out of reach: tells its people of what was left to it since then and is still open."
  defdelegate tell_held_alerts(since), to: QPBX.Notify.Alerts.Delivery, as: :tell_held
  @doc "On a directory: raises and resolves the alerts of its cells."
  defdelegate follow_cells(cells), to: CellAlerts.Follow, as: :follow

  @doc "Whether an alert here is a cell's: acknowledged and resolved there, `{:error, :in_its_cell}` here."
  defdelegate cell_alert?(alert), to: CellAlerts, as: :of_cell?

  defdelegate list_alerts(scope, filters \\ %{}, limit \\ 100), to: Inbox, as: :alerts
  defdelegate alert_history(scope, filters, before, limit), to: Inbox, as: :history
  defdelegate get_alert(scope, id), to: Inbox, as: :alert
  defdelegate acknowledge_alert(scope, id, actor), to: Inbox, as: :acknowledge
  defdelegate resolve_alert(scope, id, actor), to: Inbox, as: :resolve
  defdelegate acknowledge_by_token(link), to: Inbox
  defdelegate send_test_notification(scope, category, actor), to: Inbox, as: :send_test
  defdelegate list_notifications(account, limit \\ 50), to: Inbox, as: :notifications
  defdelegate unread_count(account), to: Inbox
  defdelegate mark_read(account, which), to: Inbox
  defdelegate my_preference(account), to: Inbox, as: :preference
  defdelegate save_my_preference(account, attrs), to: Inbox, as: :save_preference
  defdelegate list_alert_channels(scope), to: Inbox, as: :channels

  defdelegate change_alert_channel(channel \\ %QPBX.Notify.Alerts.Channel{}, attrs \\ %{}),
    to: Inbox,
    as: :change_channel

  @doc "Adds a shared recipient or alert webhook: `{:ok, channel, secret}` (secret: webhooks only, shown once)."
  defdelegate create_alert_channel(scope, attrs, actor), to: Inbox, as: :create_channel
  defdelegate update_alert_channel(scope, id, attrs, actor), to: Inbox, as: :update_channel
  defdelegate delete_alert_channel(scope, id, actor), to: Inbox, as: :delete_channel
  defdelegate list_alert_deliveries(scope, alert_id), to: Inbox, as: :deliveries
  defdelegate resend_notification(scope, notification_id, actor), to: Inbox, as: :resend
  defdelegate mandatory_categories(), to: Inbox
  defdelegate set_mandatory_categories(scope, categories, actor), to: Inbox, as: :set_mandatory
end
