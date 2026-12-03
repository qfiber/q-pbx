defmodule QPBX.Notify.PushNotification do
  @moduledoc """
  Oban worker (queue `notify`): one notification push to a person's extension (the Meow app on
  their phone) through the installation's push provider (`QPBX.Notify.Push.notify/1`): the
  alert's title and message. The notification row records sent or failed; a failure is tried
  again 3 times, then dead.
  """
  use Oban.Worker, queue: :notify, max_attempts: 3
  require Ecto.Query
  alias QPBX.Notify.Alerts.{Alert, Notification}
  alias QPBX.Notify.Push
  alias QPBX.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"notification_id" => id} = args,
        attempt: attempt,
        max_attempts: max
      }) do
    with %Notification{status: s} = n when s in ["pending", "failed"] <-
           Repo.get(Notification, id),
         %Alert{} = alert <- Repo.get(Alert, n.alert_id) do
      {title, body} = QPBX.Notify.AlertText.localize(alert, args["locale"] || "en")

      result =
        Push.notify(%{
          tenant_id: n.tenant_id,
          extension: args["extension"],
          id: n.id,
          kind: alert.kind,
          title: title,
          body: body
        })

      record(n, result, attempt >= max)
    else
      _ -> :ok
    end
  end

  defp record(n, {:ok, counts}, _last?) do
    mark(n, "sent", %{"at" => DateTime.utc_now(), "result" => "sent", "phones" => counts.sent})
    :ok
  end

  # Off or no token since it was queued, or paused: nothing to retry.
  defp record(n, {:error, reason}, _last?) when reason in [:off, :no_token, :paused] do
    mark(n, "skipped", %{"at" => DateTime.utc_now(), "result" => to_string(reason)})
    :ok
  end

  defp record(n, {:error, reason}, last?) do
    mark(n, if(last?, do: "dead", else: "failed"), %{
      "at" => DateTime.utc_now(),
      "result" => "failed",
      "detail" => inspect(reason)
    })

    {:error, reason}
  end

  defp mark(n, status, attempt),
    do:
      Repo.update_all(Ecto.Query.from(x in Notification, where: x.id == ^n.id),
        set: [status: status, updated_at: DateTime.utc_now()],
        push: [attempts: attempt]
      )
end
