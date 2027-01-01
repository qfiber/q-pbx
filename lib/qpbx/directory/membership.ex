defmodule QPBX.Directory.Membership do
  @moduledoc """
  A cell's side: the directory it joined, the key and certificate it shows there (one row), and
  how the last heartbeats went.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.{Billing, Core, Directory}

  alias QPBX.Directory.{
    Cell,
    Client,
    Passes,
    Resellers,
    ResellerUse,
    Reservations,
    Settings,
    X509
  }

  alias QPBX.Notify
  alias QPBX.Repo

  @type t :: %__MODULE__{}

  @request_timeout 15_000
  @refused "refused by the directory (401)"
  # Why the directory refuses a cell that is one (`QPBX.Directory.Index`).
  @limits %{
    "too_many_names" => "this cell holds as many names as the directory lets it",
    "too_many_taken" => "this cell asked for too many names of other cells; again within the hour"
  }
  # Another request of this cell is at the index: again after a moment.
  @busy "busy with another request of this cell"
  # Between two comparisons, and after the first one that failed (then doubled), in seconds.
  @hour 3600
  @after_failure 300
  # Seconds: the directory raises what a heartbeat brought half a minute later at most.
  @untold 30
  # Kept to be shown; the count is of all.
  @conflicts 1_000

  @primary_key {:id, :boolean, autogenerate: false}
  schema "directory_membership" do
    field :address, :string
    field :certificate, :binary
    field :private_key, QPBX.Core.Encrypted.Binary, redact: true
    field :authority, :binary
    field :last_success_at, :utc_datetime
    field :last_error_at, :utc_datetime
    field :last_error, :string
    # The last reconciliation (QPBX.Directory.Reservations), and the names another cell had then.
    field :reconciled_at, :utc_datetime
    # When the next may start, and how many were tried since the last that went well.
    field :reconcile_after, :utc_datetime
    field :reconcile_tries, :integer, default: 0
    field :conflict_count, :integer, default: 0
    field :conflicts, {:array, :map}, default: []
    # The directory's `database_history/0` in its last answer; an older one gives none.
    field :database, :string

    # The copy of the directory's settings here (QPBX.Directory.Settings), and why the last try failed.
    field :settings_version, :string
    field :settings_at, :utc_datetime
    field :settings_error, :string
    # By what a copy may not do to the cell's own (QPBX.Core.SharedCheck), not by any other error.
    field :settings_refused, :boolean, default: false
    field :settings_error_at, :utc_datetime

    # Whether the directory tells its people of this cell's alerts, as it answered last; an older one does not.
    field :tells_alerts, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  @spec get() :: t() | nil
  def get, do: Repo.get(__MODULE__, true)

  @spec join(String.t(), String.t(), term()) :: {:ok, t()} | {:error, String.t()}
  def join(address, token, actor) do
    key = X509.new_key()
    body = %{token: token, request: key |> X509.request() |> Base.encode64()}

    with {:ok, address} <- origin(address),
         {:ok, reply} <- post(address, "/directory/join", body, []),
         {:ok, certificate, authority} <- certificates(reply, key) do
      save(
        %__MODULE__{
          id: true,
          address: address,
          certificate: certificate,
          private_key: key,
          authority: authority
        },
        actor
      )
    else
      # A join cut off halfway has used the token up: only a new invitation helps.
      {:error, @refused} ->
        {:error,
         @refused <>
           ": the token is wrong, used or expired. Remove the cell on the directory and invite it again"}

      error ->
        error
    end
  end

  @doc """
  Tells the directory this cell is there and keeps how it went, ends the sessions begun with its passes that are
  over there, removes the accounts it has no more, takes for copies those finished there, keeps what its resellers have in the other cells, then takes its
  settings if they changed; nothing without a membership.
  """
  @spec beat() :: :ok
  def beat do
    case get() do
      # Left, maybe while the last one was on its way or an app server was out of reach.
      nil -> Reservations.left()
      m -> beat(m)
    end
  end

  defp beat(m) do
    Reservations.joined()
    for asked <- asked(Passes.asked(), ResellerUse.lists()), do: beat(m, asked)
    :ok
  end

  # At least one heartbeat, and as many as the longest of the lists needs.
  defp asked([], []), do: []

  defp asked(passes, resellers) do
    {{sessions, accounts}, passes} = List.pop_at(passes, 0, {[], []})
    {counts, resellers} = List.pop_at(resellers, 0, [])
    [{sessions, accounts, counts} | asked(passes, resellers)]
  end

  defp beat(m, {sessions, accounts, counts}) do
    # Before the list: one raised in between would be open there and not told.
    open = Notify.open_for_directory()

    # The error: for the directory's admin, who has to change something there.
    body = %{
      settings_error: m.settings_error,
      sessions: sessions,
      accounts: Enum.map(accounts, &Map.take(&1, [:id, :kind, :email, :own])),
      resellers: counts,
      alerts: Notify.alerts_for_directory(),
      open_alerts: open
    }

    case ask(m, "/directory/heartbeat", body, [], now() + @request_timeout) do
      {:ok, %{"time" => _} = reply} ->
        note(
          m,
          [
            last_success_at: DateTime.utc_now(:second),
            tells_alerts: reply["alerts"] == true
          ] ++ database(m, reply["database"])
        )

        Passes.over(sessions, reply["ended"])
        Passes.removed(accounts, reply["gone"])
        Passes.settled(accounts, reply["finished"])
        ResellerUse.take(counts, reply["resellers"])
        Settings.follow(m, reply["settings"])
        Resellers.follow()

      {:ok, _} ->
        failed(m, "unexpected answer")

      {:error, text} ->
        # Removed there: nobody can end these from the directory any more, nor stop their alerts.
        if text == @refused do
          Core.end_pass_sessions(Enum.map(sessions, & &1.id))
          Core.remove_directory_accounts(Enum.reject(accounts, & &1.own))
        end

        failed(m, text)
    end
  end

  # Names may be missing there after a failover or a restore: compared right after this heartbeat, which each
  # cell sends at another second of the minute.
  defp database(%{database: heard}, now)
       when is_binary(now) and byte_size(now) <= 100 and now != heard,
       do: [database: now] ++ if(heard, do: [reconcile_after: nil], else: [])

  defp database(_, _), do: []

  # Out of reach for longer: the cell tells the directory's people what it had left to it.
  defp failed(m, text) do
    note(m, error(text))

    if m.tells_alerts and not Core.directory_tells_alerts?(),
      do: Notify.tell_held_alerts(DateTime.add(m.last_success_at, -@untold))
  end

  @doc "A reconciliation starts: cut off or failed, the next one waits as after a failure."
  @spec reconciling(t()) :: :ok
  def reconciling(m) do
    wait = min(@after_failure * 2 ** min(m.reconcile_tries, 10), @hour)
    note(m, reconcile_tries: m.reconcile_tries + 1, reconcile_after: in_seconds(wait))
  end

  defp in_seconds(seconds), do: DateTime.add(DateTime.utc_now(:second), seconds)

  @doc "Keeps how a reconciliation went: `{:ok, conflicts, full}` or `{:error, text}`."
  @spec reconciled(t(), {:ok, [map()], boolean()} | {:error, String.t()}) :: :ok
  def reconciled(m, {:ok, conflicts, full}) do
    if full, do: reconciled(m, {:error, @limits["too_many_names"]})
    # Begun with another database there: part of it may have gone with that one.
    moved? = match?(%{database: now} when now != m.database, get())

    note(m,
      reconciled_at: DateTime.utc_now(:second),
      reconcile_after: if(moved?, do: nil, else: in_seconds(@hour)),
      reconcile_tries: 0,
      conflict_count: length(conflicts),
      conflicts: Enum.take(conflicts, @conflicts)
    )
  end

  def reconciled(m, {:error, text}), do: note(m, error("reconciliation: " <> text))

  defp error(text), do: [last_error_at: DateTime.utc_now(:second), last_error: text]

  @doc "Keeps `fields`, but not on a membership that replaced this one meanwhile."
  @spec note(t(), keyword()) :: :ok
  def note(m, fields) do
    Repo.update_all(from(x in __MODULE__, where: x.certificate == ^m.certificate), set: fields)
    :ok
  end

  @doc "Whether an error of `ask/3` is a limit of the directory's, not a failure."
  @spec limit?(String.t()) :: boolean()
  def limit?(error), do: error in Map.values(@limits)

  @doc """
  Asks the directory with this cell's certificate; `timeouts` over the usual ones. Again within
  `request_timeout` while it is busy with another request of this cell.
  """
  @spec ask(String.t(), map(), keyword()) :: {:ok, map()} | {:error, String.t() | :invalid_pass}
  def ask(path, body, timeouts \\ []) do
    case get() do
      nil -> {:error, "in no directory"}
      m -> ask(m, path, body, timeouts, now() + (timeouts[:request_timeout] || @request_timeout))
    end
  end

  defp ask(m, path, body, timeouts, deadline) do
    timeouts = Keyword.put(timeouts, :request_timeout, max(deadline - now(), 1))

    with {:error, @busy} = busy <- post(m.address, path, body, identity(m), timeouts) do
      # Not in step with the request it waits for.
      Process.sleep(50 + :rand.uniform(100))
      if now() < deadline, do: ask(m, path, body, timeouts, deadline), else: busy
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc "This cell's certificate and key for a connection, or nil in no directory."
  @spec identity() :: keyword() | nil
  def identity, do: with(%__MODULE__{} = m <- get(), do: identity(m))

  defp identity(m), do: [cert: m.certificate, key: {:ECPrivateKey, m.private_key}]

  defp origin(address) do
    with :error <- Cell.origin(address),
         do: {:error, "the directory's address must be https:// and a host name"}
  end

  defp certificates(reply, key) do
    with %{"certificate" => c, "authority" => a} when is_binary(c) and is_binary(a) <- reply,
         {:ok, certificate} <- Base.decode64(c),
         {:ok, authority} <- Base.decode64(a),
         true <- X509.issued?(certificate, authority, key) do
      {:ok, certificate, authority}
    else
      _ -> {:error, "the directory's answer holds no certificate for this cell"}
    end
  end

  @doc """
  Out of the directory, audited, whether it answers or not: `{:ok, address}` or `{:error, text}`. What was
  copied from it stays as the cell's own; the directory keeps the cell's names until it removes and releases it.
  """
  @spec leave(term()) :: {:ok, String.t()} | {:error, String.t()}
  def leave(actor) do
    left =
      Repo.transaction(fn ->
        case Repo.delete_all(from m in __MODULE__, select: m.address) do
          {1, [address]} ->
            files = Settings.own()
            Billing.left_directory()
            {:ok, _} = Core.audit(actor, "directory.left", nil, %{address: address})
            {address, files}

          {0, _} ->
            Repo.rollback("in no directory")
        end
      end)

    with {:ok, {address, files}} <- left do
      Reservations.left()
      Notify.delete_logos(files)
      {:ok, address}
    end
  end

  defp save(membership, actor) do
    {:ok, {saved, files}} =
      Repo.transaction(fn ->
        # Another directory, also one made anew at the same address, never decided what the last one did.
        old = get()
        another? = old != nil and old.authority != membership.authority
        files = if another?, do: Settings.own(), else: []

        saved =
          Repo.insert!(membership,
            on_conflict: {:replace_all_except, [:id, :inserted_at]},
            conflict_target: :id
          )

        # A directory that is its own cell bills as the directory.
        unless Directory.enabled?(), do: Billing.joined_directory(saved.authority)
        :ok = Core.reseller_shares_joined()
        {:ok, _} = Core.audit(actor, "directory.joined", nil, %{address: saved.address})
        {saved, files}
      end)

    Notify.delete_logos(files)
    Reservations.joined()
    {:ok, saved}
  end

  defp post(address, path, body, identity, timeouts \\ []) do
    case Client.post(address, path, body, identity, timeouts) do
      {:error, {401, _}} -> {:error, @refused}
      {:error, {_, "busy"}} -> {:error, @busy}
      {:error, {_, "invalid_pass"}} -> {:error, :invalid_pass}
      {:error, {_, limit}} when is_map_key(@limits, limit) -> {:error, @limits[limit]}
      {:error, {status, _}} -> {:error, "answered with status #{status}"}
      result -> result
    end
  end
end
