defmodule QPBX.Directory.Reservations do
  @moduledoc """
  A cell's side of the directory's index: `QPBX.Core.Reservations` in the directory it joined, and
  the reconciliation that puts right what a rolled back change or a lost release left behind.
  """
  @behaviour QPBX.Core.Reservations
  import Ecto.Query
  require Logger
  alias QPBX.Core.Reservations
  alias QPBX.Directory
  alias QPBX.Directory.{Index, Membership, Nginx, Refusals, Settings}
  alias QPBX.Repo

  @key {__MODULE__, :member}
  # A change reserves, then writes: far longer than any takes, in microseconds.
  @being_written 600_000_000
  # Seconds: three heartbeats.
  @out_of_reach 180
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

  @impl true
  def directory?, do: Directory.enabled?() and not member?()

  @impl true
  def beside_cells(names, write), do: Index.beside_cells(names, write)

  # From the first copy on, but not while one is refused: an admin here can put right what refuses it.
  @impl true
  def managed? do
    member?() and not Directory.enabled?() and
      Repo.exists?(
        from m in Membership, where: not is_nil(m.settings_version) and not m.settings_refused
      )
  end

  # While no heartbeat reaches it the cell tells them itself: twice after an outage rather than not at all.
  @impl true
  def tells_alerts? do
    since = DateTime.add(DateTime.utc_now(), -@out_of_reach)

    member?() and
      Repo.exists?(from m in Membership, where: m.tells_alerts and m.last_success_at > ^since)
  end

  @impl true
  def settings_changing, do: Settings.changing()

  @doc """
  Every app server of the cell learns that it is a member, and tells its nginx: at joining, and with
  each heartbeat.
  """
  @spec joined() :: :ok
  def joined do
    joined_here()
    :erpc.multicast(Node.list(), __MODULE__, :joined_here, [])
  end

  @doc false
  def joined_here do
    :persistent_term.put(@key, true)
    Nginx.leave()
  end

  @doc "Every app server learns that the cell is in no directory any more."
  @spec left() :: :ok
  def left do
    left_here()
    :erpc.multicast(Node.list(), __MODULE__, :left_here, [])
    :ok
  end

  @doc false
  def left_here do
    :persistent_term.put(@key, false)
    Nginx.leave()
  end

  @impl true
  def reserve(entries, ticket, organization) do
    # Read before, counted after: requests at once pass the most by as many as are on their way.
    if Refusals.spent?(organization) do
      :tried_often
    else
      answer = reserve(entries, ticket)
      with {:taken, names} <- answer, do: Refusals.count(organization, length(names))
      answer
    end
  end

  defp reserve(entries, ticket) do
    asked = Enum.map(entries, &{&1.kind, &1.value})

    case ask("reserve", entries, ticket, @quick) do
      {:ok, %{"taken" => [], "new" => new}} when is_list(new) -> {:ok, among(new, asked)}
      {:ok, %{"taken" => [_ | _] = taken}} -> taken |> among(asked) |> taken()
      {:ok, _} -> refused("unexpected answer")
      {:error, text} -> refused(text)
    end
  end

  defp taken([]), do: refused("names nobody asked for are taken")
  defp taken(names), do: {:taken, names}

  defp among(names, asked),
    do: for(%{"kind" => k, "value" => v} <- names, {k, v} in asked, do: {k, v})

  defp refused(text) do
    Logger.warning("directory: nothing reserved: #{text}")
    if Membership.limit?(text), do: :limited, else: :unavailable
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
  the names another cell has; after a failure it waits, longer each time, up to the hour. Runs on the leader (`QPBX.Directory.Heartbeat`).
  """
  @spec reconcile() :: :ok
  def reconcile do
    with %Membership{} = m <- Membership.get(), true <- due?(m.reconcile_after) do
      Membership.reconciling(m)
      # Before the list is read: what is reserved from now on, or is being written, stays.
      ticket = System.os_time(:microsecond) - @being_written

      Reservations.all()
      |> Stream.chunk_every(Index.max_entries())
      |> Enum.reduce_while({:ok, [], false}, fn page, so_far ->
        page |> replace(ticket, false, so_far) |> continue()
      end)
      |> finish(ticket)
      |> then(&Membership.reconciled(m, &1))
    end

    :ok
  end

  defp due?(nil), do: true
  defp due?(at), do: not DateTime.before?(DateTime.utc_now(), at)

  defp continue({:ok, _, _} = ok), do: {:cont, ok}
  defp continue(error), do: {:halt, error}

  defp finish({:ok, _, _} = so_far, ticket), do: replace([], ticket, true, so_far)
  defp finish(error, _ticket), do: error

  defp replace(page, ticket, last, {:ok, conflicts, full}) do
    case Membership.ask("/directory/index/replace", %{entries: page, ticket: ticket, last: last}) do
      {:ok, %{"taken" => taken} = reply} when is_list(taken) ->
        {:ok, taken ++ conflicts, full or reply["full"] == true}

      {:ok, _} ->
        {:error, "unexpected answer"}

      error ->
        error
    end
  end

  defp ask(action, entries, ticket, timeouts \\ []),
    do:
      Membership.ask("/directory/index/" <> action, %{entries: entries, ticket: ticket}, timeouts)
end
