defmodule QPBX.Integrations.Crm.Worker do
  @moduledoc """
  Oban worker (queue `crm`): logs one outside call in a company's CRM (the contact looked up
  by number, then the call, on the contact when one was found). Tried again with the webhooks'
  pauses (30 s, doubling, at most 6 hours apart) up to 10 times. A refused key, or a call that
  fails every try, pauses the connection (`QPBX.Integrations.Crm.pause/2`); a request the CRM
  refuses for itself fails that call only.
  """
  use Oban.Worker, queue: :crm, max_attempts: 10

  import Ecto.Query
  alias QPBX.Integrations.Crm
  alias QPBX.Integrations.Crm.{Call, Connection}
  alias QPBX.Integrations.Webhooks
  alias QPBX.Repo

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: n}), do: Webhooks.Worker.pause(n)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"call_id" => id}, attempt: n, max_attempts: max}) do
    with %Call{status: "pending"} = c <- Repo.get(Call, id),
         %Connection{} = conn <- Repo.get(Connection, c.connection_id),
         false <- c.tenant_id in QPBX.Core.moving_tenants() do
      if conn.enabled and is_nil(conn.paused_at),
        do: attempt(c, conn, n >= max),
        else: finish(c, "skipped", %{error: if(conn.paused_at, do: "paused", else: "off")})
    else
      # As the webhooks'.
      true -> {:snooze, 60}
      _ -> :ok
    end
  end

  defp attempt(c, conn, last?) do
    adapter = Crm.adapter(conn.provider)
    call = Map.new(c.call, fn {k, v} -> {String.to_existing_atom(k), v} end)

    with {:ok, contact} <- adapter.find_contact(conn.token, call.number),
         {:ok, crm_id} <- adapter.log_call(conn.token, call, contact) do
      now = DateTime.utc_now(:second)
      Repo.update_all(from(x in Connection, where: x.id == ^conn.id), set: [last_ok_at: now])
      finish(c, "logged", %{contact_id: contact, crm_id: crm_id, error: nil})
    else
      {:error, {:unauthorized, message}} ->
        finish(c, "failed", %{error: message})
        Crm.pause(conn, message)
        {:cancel, :unauthorized}

      {:error, {:refused, message}} ->
        finish(c, "failed", %{error: message})
        {:cancel, :refused}

      {:error, message} when last? ->
        finish(c, "failed", %{error: message})
        Crm.pause(conn, message)
        {:cancel, :gave_up}

      {:error, message} ->
        save(c, "pending", %{error: message})
        {:error, message}
    end
  end

  defp finish(c, status, fields) do
    save(c, status, fields)
    :ok
  end

  defp save(c, status, fields) do
    fields = Map.update(fields, :error, nil, &(&1 && String.slice(&1, 0, 500)))

    Repo.update_all(from(x in Call, where: x.id == ^c.id),
      set: [status: status, updated_at: DateTime.utc_now(:second)] ++ Map.to_list(fields)
    )
  end
end
