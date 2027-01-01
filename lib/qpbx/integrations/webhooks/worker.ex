defmodule QPBX.Integrations.Webhooks.Worker do
  @moduledoc """
  Oban worker (queue `webhooks`): one attempt at a delivery. A 2xx answer delivers it; anything
  else is retried with growing pauses (30 s, 1, 2, 4 ... minutes, at most 6 hours apart) until
  24 hours (`webhook_retry_hours` of the platform's limits) have passed, then the delivery is dead and `WebhookDeadLettered` is published.
  Each attempt is signed afresh (its own timestamp) and logged on the delivery.
  """
  use Oban.Worker, queue: :webhooks, max_attempts: 20

  import Ecto.Query
  alias QPBX.Events
  alias QPBX.Events.WebhookDeadLettered
  alias QPBX.Integrations.Webhooks.{Delivery, Endpoint, Signature}
  alias QPBX.Repo

  @doc "Seconds before attempt `n + 1` after attempt `n` failed."
  def pause(n), do: min(30 * Integer.pow(2, n - 1), 6 * 3600)

  @doc "Whether a delivery first due at `since` gets no try after attempt `n`."
  def give_up?(since, n) do
    DateTime.diff(DateTime.utc_now(), since) + pause(n) >
      QPBX.Core.platform_limits().webhook_retry_hours * 3600
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: n}), do: pause(n)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"delivery_id" => id}, attempt: n, max_attempts: max}) do
    with %Delivery{status: "pending"} = d <- Repo.get(Delivery, id),
         %Endpoint{enabled: true} = e <- Repo.get(Endpoint, d.endpoint_id),
         false <- d.tenant_id in QPBX.Core.moving_tenants() do
      attempt(d, e, n, max)
    else
      # It moves to another cell: sent there, or here when it stays.
      true -> {:snooze, 60}
      # Delivered or dead already, or the endpoint was removed or turned off.
      _ -> :ok
    end
  end

  defp attempt(d, e, n, max) do
    headers = [{"x-qpbx-event-id", d.event_id}, {"x-qpbx-event-type", d.event_type}]

    case Signature.post(e.url, e.secret, d.payload, headers) do
      {:ok, log} ->
        save(d, "delivered", log, DateTime.utc_now())
        :ok

      {:error, log} ->
        if n >= max or give_up?(d.inserted_at, n) do
          save(d, "dead", log, nil)

          Events.publish(%WebhookDeadLettered{
            tenant_id: d.tenant_id,
            endpoint_id: d.endpoint_id,
            delivery_id: d.id,
            event_type: d.event_type,
            url: e.url,
            at: DateTime.utc_now()
          })

          {:cancel, :dead}
        else
          save(d, "pending", log, nil)
          {:error, log["error"] || "HTTP #{log["status"]}"}
        end
    end
  end

  defp save(d, status, log, delivered_at) do
    Repo.update_all(from(x in Delivery, where: x.id == ^d.id),
      set: [status: status, delivered_at: delivered_at, updated_at: DateTime.utc_now()],
      push: [attempts: log]
    )
  end
end
