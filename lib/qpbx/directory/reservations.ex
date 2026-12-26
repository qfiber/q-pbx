defmodule QPBX.Directory.Reservations do
  @moduledoc """
  A cell's side of the directory's index: `QPBX.Core.Reservations` in the directory it joined, and
  the reconciliation that puts right what a rolled back change or a lost release left behind.
  """
  @behaviour QPBX.Core.Reservations
  require Logger
  alias QPBX.Core.Reservations
  alias QPBX.Directory.{Index, Membership}
  alias QPBX.Repo

  @key {__MODULE__, :member}
  @every_seconds 3600
  # A change reserves, then writes: far longer than any takes, in microseconds.
  @being_written 600_000_000
  # A person waits for it.
  @quick [connect_timeout: 2_000, receive_timeout: 3_000, request_timeout: 4_000]

  @impl true
  def member? do
    with nil <- :persistent_term.get(@key, nil) do
      member = Repo.exists?(Membership)
      :persistent_term.put(@key, member)
      member
    end
  end

  @doc "Every app server of the cell learns that it is a member: at joining, and with each heartbeat."
  @spec joined() :: :ok
  def joined do
    joined_here()
    :erpc.multicast(Node.list(), __MODULE__, :joined_here, [])
  end

  @doc false
  def joined_here, do: :persistent_term.put(@key, true)

  @impl true
  def reserve(entries, ticket) do
    asked = Enum.map(entries, &{&1.kind, &1.value})

    with {:ok, %{"taken" => [_ | _] = taken}} <- ask("reserve", entries, ticket, @quick),
         [_ | _] = names <-
           for(%{"kind" => k, "value" => v} <- taken, {k, v} in asked, do: {k, v}) do
      {:taken, names}
    else
      {:ok, %{"taken" => []}} -> :ok
      other -> unavailable(other)
    end
  end

  defp unavailable(answer) do
    Logger.warning("directory: nothing reserved: #{inspect(answer)}")
    :unavailable
  end

  @impl true
  def release(entries, ticket) do
    for page <- Enum.chunk_every(entries, Index.max_entries()),
        {:error, text} <- [ask("release", page, ticket)],
        do: Logger.warning("directory: a release waits for the next reconciliation: #{text}")

    :ok
  end

  @doc """
  Sends the cell's whole list when the last time is an hour ago (or it has just joined), and keeps
  the names another cell has. Runs on the leader (`QPBX.Directory.Heartbeat`).
  """
  @spec reconcile() :: :ok
  def reconcile do
    with %Membership{} = m <- Membership.get(), true <- due?(m.reconciled_at) do
      # Before the list is read: what is reserved from now on, or is being written, stays.
      ticket = System.os_time(:microsecond) - @being_written

      Reservations.all()
      |> Stream.chunk_every(Index.max_entries())
      |> Enum.reduce_while({:ok, []}, fn page, {:ok, conflicts} ->
        page |> replace(ticket, false, conflicts) |> continue()
      end)
      |> finish(ticket)
      |> then(&Membership.reconciled(m, &1))
    end

    :ok
  end

  defp due?(nil), do: true
  defp due?(at), do: DateTime.diff(DateTime.utc_now(), at) >= @every_seconds

  defp continue({:ok, _} = ok), do: {:cont, ok}
  defp continue(error), do: {:halt, error}

  defp finish({:ok, conflicts}, ticket), do: replace([], ticket, true, conflicts)
  defp finish(error, _ticket), do: error

  defp replace(page, ticket, last, conflicts) do
    case Membership.ask("/directory/index/replace", %{entries: page, ticket: ticket, last: last}) do
      {:ok, %{"taken" => taken}} when is_list(taken) -> {:ok, taken ++ conflicts}
      {:ok, _} -> {:error, "unexpected answer"}
      error -> error
    end
  end

  defp ask(action, entries, ticket, timeouts \\ []),
    do:
      Membership.ask("/directory/index/" <> action, %{entries: entries, ticket: ticket}, timeouts)
end
