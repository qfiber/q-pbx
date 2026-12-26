defmodule QPBX.Directory.Membership do
  @moduledoc """
  A cell's side: the directory it joined, the key and certificate it shows there (one row), and
  how the last heartbeats went.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Directory.{Cell, Reservations, X509}
  alias QPBX.Repo

  @type t :: %__MODULE__{}

  # As `QPBX.Integrations.OutboundHTTP`.
  @max_body 1_000_000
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

  @doc "Tells the directory this cell is there and keeps how it went; nothing without a membership."
  @spec beat() :: :ok
  def beat do
    with %__MODULE__{} = m <- get() do
      Reservations.joined()

      case post(m.address, "/directory/heartbeat", %{}, identity(m)) do
        {:ok, %{"time" => _}} -> note(m, last_success_at: DateTime.utc_now(:second))
        {:ok, _} -> note(m, error("unexpected answer"))
        {:error, text} -> note(m, error(text))
      end
    end

    :ok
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

    note(m,
      reconciled_at: DateTime.utc_now(:second),
      reconcile_after: in_seconds(@hour),
      reconcile_tries: 0,
      conflict_count: length(conflicts),
      conflicts: Enum.take(conflicts, @conflicts)
    )
  end

  def reconciled(m, {:error, text}), do: note(m, error("reconciliation: " <> text))

  defp error(text), do: [last_error_at: DateTime.utc_now(:second), last_error: text]

  # Not on a membership that replaced this one meanwhile.
  defp note(m, fields) do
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
  @spec ask(String.t(), map(), keyword()) :: {:ok, map()} | {:error, String.t()}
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

  defp save(membership, actor) do
    {:ok, saved} =
      Repo.transaction(fn ->
        saved =
          Repo.insert!(membership,
            on_conflict: {:replace_all_except, [:id, :inserted_at]},
            conflict_target: :id
          )

        {:ok, _} = Core.audit(actor, "directory.joined", nil, %{address: saved.address})
        saved
      end)

    Reservations.joined()
    {:ok, saved}
  end

  # Verified like every connection the app opens; `identity` is this cell's own certificate.
  defp post(address, path, body, identity, timeouts \\ []) do
    tls = Core.TLS.client_opts(URI.parse(address).host, config()[:ca_file]) ++ identity

    [
      url: address <> path,
      json: body,
      # A pool kept open would go on with the certificate it connected with.
      headers: [connection: "close"],
      into: &collect/2,
      retry: false,
      redirect: false,
      receive_timeout: timeouts[:receive_timeout] || 10_000,
      request_timeout: timeouts[:request_timeout] || @request_timeout,
      connect_options: [timeout: timeouts[:connect_timeout] || 5_000, transport_opts: tls]
    ]
    |> Req.post()
    |> answer()
  end

  defp answer(result) do
    case result do
      {:ok, %{body: :too_large}} ->
        {:error, "the answer is larger than 1 MB"}

      {:ok, %{status: 200, body: %{} = reply}} ->
        {:ok, reply}

      {:ok, %{status: 401}} ->
        {:error, @refused}

      {:ok, %{body: %{"error" => "busy"}}} ->
        {:error, @busy}

      {:ok, %{body: %{"error" => limit}}} when is_map_key(@limits, limit) ->
        {:error, @limits[limit]}

      {:ok, %{status: status}} ->
        {:error, "answered with status #{status}"}

      {:error, e} ->
        {:error, e |> Exception.message() |> String.slice(0, 300)}
    end
  end

  defp collect({:data, data}, {request, response}) do
    if byte_size(response.body) + byte_size(data) > @max_body,
      do: {:halt, {request, %{response | body: :too_large}}},
      else: {:cont, {request, update_in(response.body, &(&1 <> data))}}
  end

  defp config, do: Application.get_env(:qpbx, QPBX.Directory, [])
end
