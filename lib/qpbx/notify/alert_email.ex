defmodule QPBX.Notify.AlertEmail do
  @moduledoc """
  Oban worker (queue `notify`): one alert email, in the recipient's language, with a link to
  acknowledge it (raised and repeated) or saying it is back to normal (resolved). A permanent
  SMTP refusal (a hard bounce) marks the notification bounced and is not retried; when the last
  of its attempts fails it is given up (`dead`). Errors are kept in plain words, the raw reason
  beside them.
  """
  use Oban.Worker, queue: :notify, max_attempts: 10
  use Gettext, backend: QPBX.Notify.Gettext
  import Swoosh.Email
  require Ecto.Query
  alias QPBX.Core.DateStyle
  alias QPBX.Notify.Alerts.{Alert, Notification}
  alias QPBX.Notify.{CellAlerts, EmailTemplates, Mail}
  alias QPBX.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"notification_id" => id, "token" => token, "locale" => locale} = args,
        attempt: attempt,
        max_attempts: max
      }) do
    with %Notification{status: s} = n when s in ["pending", "failed"] <-
           Repo.get(Notification, id),
         %Alert{} = alert <- Repo.get(Alert, n.alert_id) do
      alert = repeat_as_told(alert, args)
      email = Gettext.with_locale(QPBX.Notify.Gettext, locale, fn -> build(n, alert, token) end)

      sent(n, Mail.deliver(email, owner(n)), attempt >= max)
    else
      _ -> :ok
    end
  end

  defp sent(n, {:ok, _}, _last?) do
    mark(n, "sent", %{"at" => DateTime.utc_now(), "result" => "sent"})
    :ok
  end

  defp sent(n, {:error, reason}, last?) do
    status =
      cond do
        bounce?(reason) -> "bounced"
        last? -> "dead"
        true -> "failed"
      end

    mark(n, status, %{
      "at" => DateTime.utc_now(),
      "error" => readable(reason),
      "detail" => String.slice(inspect(reason), 0, 300)
    })

    case status do
      "failed" -> {:error, reason}
      "bounced" -> {:cancel, :bounced}
      "dead" -> {:cancel, :gave_up}
    end
  end

  # What the raw reason contains, and what it means.
  @plain [
    {"blocked_address",
     "The mail server's address is inside a private network; use a public one."},
    {"econnrefused", "The mail server refused the connection."},
    {"nxdomain", "The mail server's name does not resolve."},
    {"timeout", "The mail server did not answer in time."},
    {"tls", "A secure connection to the mail server failed."},
    {"auth", "The mail server did not accept the login."}
  ]

  @doc "An SMTP failure in plain words (the raw reason is kept as the attempt's detail)."
  def readable(reason) do
    text = inspect(reason)

    if text =~ "permanent_failure" do
      case Regex.run(~r/"(5\d\d[^"]*)"/, text) do
        [_, answer] -> "The mail server refused the address: " <> answer
        _ -> "The mail server refused the address."
      end
    else
      Enum.find_value(@plain, String.slice(text, 0, 200), fn {key, words} ->
        text =~ key && words
      end)
    end
  end

  # gen_smtp reports a 5xx answer (no such mailbox, refused) as a permanent failure.
  defp bounce?(reason), do: inspect(reason) =~ "permanent_failure"

  defp mark(n, status, attempt),
    do:
      Repo.update_all(Ecto.Query.from(x in Notification, where: x.id == ^n.id),
        set: [status: status, updated_at: DateTime.utc_now()],
        push: [attempts: attempt]
      )

  # A repeat's count and since when, as they were when it was told (the row is reset then).
  defp repeat_as_told(alert, %{"count" => count, "since" => since}) do
    {:ok, at, _} = DateTime.from_iso8601(since)
    %{alert | repeats: count, notified_at: at}
  end

  defp repeat_as_told(alert, _), do: alert

  @doc false
  # Called inside the recipient's language (Gettext.with_locale): the template and the severity
  # words follow it.
  def build(n, alert, token) do
    locale = Gettext.get_locale(QPBX.Notify.Gettext)
    {title, message} = QPBX.Notify.AlertText.localize(alert, locale)
    owner = owner(n)
    title = named(title, alert, owner)

    values = %{
      severity: severity(alert.severity),
      title: title,
      message: message,
      count: alert.repeats,
      since: alert.notified_at && since(alert.notified_at, n.tenant_id),
      acknowledge_url: acknowledge_url(n, alert, token),
      portal_url: portal_url(n),
      tenant_id: owner
    }

    m =
      EmailTemplates.render(kind(n.event), locale, values,
        tone: tone(n.event, alert.severity),
        heading: title,
        badge: if(n.event == "resolved", do: gettext("Back to normal"), else: values.severity)
      )

    new()
    |> to(n.address)
    |> from(Mail.sender(owner))
    |> subject(m.subject)
    |> Mail.body(m)
  end

  # "14:02 IST": the time of the last email about it, in the recipient's tenant's zone.
  defp since(at, tid),
    do: DateStyle.named(at, QPBX.Notify.timezone(tid), :clock, DateStyle.of(tid))

  defp tone("resolved", _), do: :ok
  defp tone(_, "critical"), do: :danger
  defp tone(_, "warning"), do: :warning
  defp tone(_, _), do: :info

  defp kind("resolved"), do: "alert_resolved"
  defp kind("repeated"), do: "alert_repeated"
  defp kind(_), do: "alert_raised"

  defp severity("critical"), do: gettext("Critical")
  defp severity("warning"), do: gettext("Warning")
  defp severity(_), do: gettext("Info")

  # A cell's is acknowledged there: the page of it here opens it in the cell.
  defp acknowledge_url(n, alert, token) do
    if CellAlerts.of_cell?(alert),
      do: portal_url(n) <> "/platform/alerts/" <> alert.id,
      else: portal_url(n) <> "/alerts/ack/" <> n.id <> "." <> token
  end

  defp portal_url(n), do: QPBX.Core.portal_url(owner(n))

  # Whose brand, mail server and address it uses: the recipient's reseller's or company's.
  defp owner(%{account_type: "reseller_admin", account_id: id}) do
    with %{reseller: r} <- QPBX.Core.get_reseller_admin(id), do: r
  end

  defp owner(n), do: n.tenant_id

  # A reseller has many companies: which one.
  defp named(title, %{tenant_id: tid}, %QPBX.Core.Reseller{}) when is_binary(tid),
    do: QPBX.Core.get_tenant!(tid).name <> ": " <> title

  defp named(title, _, _), do: title
end
