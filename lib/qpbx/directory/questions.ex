defmodule QPBX.Directory.Questions do
  @moduledoc """
  What the directory asks its cells (G-6): the same question to all of them at once, over HTTPS with a
  certificate of the directory's own authority under a name no cell's has, nor the front's nginx, which
  passes on the requests of others.
  """
  require Logger
  import Ecto.Query
  alias QPBX.Directory.{Answer, Answers, Authority, Cell, Client, Membership, Resellers, X509}
  alias QPBX.Repo

  @name "Q-PBX directory questions"
  @timeout 5_000
  # Of one cell's answer while it is read; the largest honest one takes less than half.
  @max_heap_bytes 128_000_000
  # Far less than a certificate lasts (X509).
  @identity_days 365

  @doc """
  Each joined cell with its answer (read by `QPBX.Directory.Answer`) or why there is none, by name; the slowest has 5
  seconds, and longer while other questions of `by`, the account that asks, are before it. With `reseller` in `params` only
  the cells it may be in: no other is asked, so none can answer; with `only` just the one of that name. Those who
  ask the same of the same cells within a few seconds share one answer (`QPBX.Directory.Answers`).
  """
  @spec ask(String.t(), map(), term(), String.t() | nil) ::
          [{Cell.t(), {:ok, [map()] | map()} | {:error, String.t()}}]
  def ask(question, params \\ %{}, by \\ nil, only \\ nil) do
    cells = if id = params[:reseller], do: Resellers.cells(id), else: joined()
    cells = for %{fingerprint: "" <> _} = cell <- cells, only in [nil, cell.name], do: cell
    asked = for c <- cells, do: {c.id, c.address, c.fingerprint}

    who = {if(id = params[:reseller], do: {:reseller, id}, else: :platform), by}

    # The cells are in the key: one taken off a list is gone at once.
    if cells == [],
      do: [],
      else: shared(who, {question, params, asked}, fn -> ask_all(cells, question, params) end)
  end

  # Replaced by another page of the same person: again a little later, for as long as this one is open.
  defp shared(who, key, ask) do
    case Answers.shared(who, key, ask) do
      {:ok, answer} ->
        answer

      :replaced ->
        Process.sleep(1_000)
        shared(who, key, ask)
    end
  end

  @doc "The same of one cell, not shared; from a process that may wait."
  @spec ask_cell(Cell.t(), String.t(), map()) :: {:ok, [map()] | map()} | {:error, String.t()}
  def ask_cell(cell, question, params) do
    [{_cell, answer}] = ask_all([cell], question, params)
    answer
  end

  defp joined, do: Repo.all(from c in Cell, where: is_nil(c.removed_at), order_by: c.name)

  defp ask_all(cells, question, params) do
    identity = identity()

    Answers.tasks()
    |> Task.Supervisor.async_stream_nolink(cells, &ask_one(&1, question, params, identity),
      max_concurrency: Answers.cells_at_once(),
      timeout: @timeout + 1_000,
      on_timeout: :kill_task
    )
    |> Enum.zip_with(cells, fn
      {:ok, answer}, cell -> {cell, answer}
      {:exit, :timeout}, cell -> {cell, {:error, "no answer in time"}}
      {:exit, :killed}, cell -> {cell, {:error, "its answer takes too much memory"}}
      {:exit, _}, cell -> {cell, {:error, "unexpected answer"}}
    end)
  end

  defp ask_one(cell, question, params, identity) do
    Process.flag(:max_heap_size, %{
      size: div(@max_heap_bytes, :erlang.system_info(:wordsize)),
      kill: true,
      error_logger: false,
      include_shared_binaries: true
    })

    timeouts = [
      connect_timeout: 3_000,
      receive_timeout: @timeout,
      request_timeout: @timeout,
      share: false,
      max_body: Answer.most_bytes(question)
    ]

    case Client.post(cell.address, "/cell/" <> question, params, identity, timeouts) do
      {:ok, answer} -> Answer.read(question, answer, params)
      {:error, {404, _}} -> {:error, "its release does not know this question"}
      {:error, {status, _}} -> {:error, "answered with status #{status}"}
      error -> error
    end
  rescue
    e ->
      Logger.warning("directory: #{cell.name} not asked: #{inspect(e.__struct__)}")
      {:error, "unexpected answer"}
  end

  # Kept, one per authority: Req keeps a connection pool for every certificate it ever saw. The lock: two asked at
  # the same moment use the same.
  defp identity do
    authority = Authority.get()
    today = Date.utc_today()
    kept = fn -> kept(authority, today) || new_identity(authority, today) end
    :global.trans({__MODULE__, self()}, kept, [node()])
  end

  defp kept(%{certificate: authority}, today) do
    with {^authority, made, identity} <- :persistent_term.get(__MODULE__, nil),
         # Also anew when the clock was ahead when it was made.
         true <- Date.diff(today, made) in 0..@identity_days,
         do: identity,
         else: (_ -> nil)
  end

  defp new_identity(authority, today) do
    key = X509.new_key()
    certificate = X509.issue(@name, X509.public(key), authority.private_key)
    identity = [cert: certificate, key: {:ECPrivateKey, key}]
    :persistent_term.put(__MODULE__, {authority.certificate, today, identity})
    identity
  end

  @doc "In a cell: whether a client's certificate (nginx's URL-escaped PEM) is its directory asking."
  @spec directory?(String.t()) :: boolean()
  def directory?(escaped_pem) do
    with %Membership{authority: authority} <- Membership.get(),
         {:ok, certificate} <- X509.from_escaped_pem(escaped_pem) do
      X509.signed?(certificate, authority) and X509.named?(certificate, @name)
    else
      _ -> false
    end
  end
end
