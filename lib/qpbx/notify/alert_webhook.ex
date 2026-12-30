defmodule QPBX.Notify.AlertWebhook do
  @moduledoc """
  Oban worker (queue `notify`): one alert sent to an alert webhook, signed like event webhooks
  (`x-qpbx-signature`) and retried the same way (30 s doubling to 6 h apart, for as long,
  then dead). Generic format: `{"type": "alert.raised" | "alert.acknowledged" |
  "alert.resolved", "id", "created_at", "alert": {...}}`. `alertmanager` format: Alertmanager's
  webhook body (status firing or resolved), which Alertmanager-style receivers (PagerDuty,
  Opsgenie and others) accept.
  """
  use Oban.Worker, queue: :notify, max_attempts: 20
  import Ecto.Query
  alias QPBX.Integrations
  alias QPBX.Integrations.Webhooks.Signature
  alias QPBX.Notify.Alerts.{Alert, Channel, Notification, Told}
  alias QPBX.Repo

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: n}), do: Integrations.webhook_pause(n)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"notification_id" => id}, attempt: n, max_attempts: max}) do
    with %Notification{status: s} = note when s in ["pending", "failed"] <-
           Repo.get(Notification, id),
         %Channel{enabled: true} = ch <- Repo.get(Channel, note.alert_channel_id),
         %Alert{} = alert <- Repo.get(Alert, note.alert_id) do
      send_it(note, ch, alert, n, max)
    else
      _ -> :ok
    end
  end

  defp send_it(note, ch, alert, n, max) do
    body = Jason.encode!(payload(ch.format, note, alert))

    case Signature.post(ch.address, ch.secret, body, [{"x-qpbx-event-id", note.id}]) do
      {:ok, log} ->
        mark(note, "sent", log)
        :ok

      {:error, log} ->
        if n >= max or Integrations.webhook_give_up?(note.inserted_at, n) do
          mark(note, "dead", log)
          {:cancel, :dead}
        else
          mark(note, "failed", log)
          {:error, log["error"] || "HTTP #{log["status"]}"}
        end
    end
  end

  defp mark(n, status, attempt),
    do:
      Repo.update_all(from(x in Notification, where: x.id == ^n.id),
        set: [status: status, updated_at: DateTime.utc_now()],
        push: [attempts: attempt]
      )

  @doc false
  def payload("alertmanager", _note, a) do
    status = if a.state == "resolved", do: "resolved", else: "firing"

    labels = %{
      alertname: a.kind,
      # As it was told, also when it changed meanwhile: receivers know an alert by its labels.
      severity: Told.last(a),
      category: a.category,
      tenant_id: a.tenant_id || "platform"
    }

    %{
      version: "4",
      groupKey: a.key,
      status: status,
      receiver: "qpbx",
      groupLabels: %{alertname: a.kind},
      commonLabels: labels,
      commonAnnotations: %{summary: a.title, description: a.message},
      externalURL: QPBX.Core.portal_url(a.tenant_id),
      alerts: [
        %{
          status: status,
          labels: labels,
          annotations: %{summary: a.title, description: a.message},
          startsAt: a.inserted_at,
          endsAt: a.resolved_at || "0001-01-01T00:00:00Z",
          generatorURL: QPBX.Core.portal_url(a.tenant_id),
          fingerprint: a.id
        }
      ]
    }
  end

  def payload(_generic, note, a) do
    %{
      type: "alert." <> if(note.event == "repeated", do: "raised", else: note.event),
      id: note.id,
      created_at: note.inserted_at,
      alert: %{
        id: a.id,
        key: a.key,
        kind: a.kind,
        category: a.category,
        severity: a.severity,
        state: a.state,
        tenant_id: a.tenant_id,
        title: a.title,
        message: a.message,
        data: a.data,
        count: a.count,
        raised_at: a.inserted_at,
        link: QPBX.Core.portal_url(a.tenant_id)
      }
    }
  end
end
