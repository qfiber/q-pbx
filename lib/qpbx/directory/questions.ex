defmodule QPBX.Directory.Questions do
  @moduledoc """
  What the directory asks its cells (G-6): the same question to all of them at once, over HTTPS with a
  certificate of the directory's own authority under a name no cell's has, nor the front's nginx, which
  passes on the requests of others.
  """
  require Logger
  alias QPBX.Directory.{Authority, Cells, Client, Membership, Resellers, X509}

  @name "Q-PBX directory questions"
  @timeout 5_000
  # A cell's companies, a few hundred bytes each.
  @max_body 20_000_000

  @doc """
  Each joined cell with its answer or why there is none, by name; the slowest has 5 seconds. With `reseller` in
  `params` only the cells it may be in: no other is asked, so none can answer.
  """
  @spec ask(String.t(), map()) :: [{QPBX.Directory.Cell.t(), {:ok, map()} | {:error, String.t()}}]
  def ask(question, params \\ %{}) do
    all = if id = params[:reseller], do: Resellers.cells(id), else: Cells.list()
    cells = for %{fingerprint: "" <> _, removed_at: nil} = cell <- all, do: cell
    identity = if cells != [], do: identity()

    cells
    |> Task.async_stream(&ask_one(&1, question, params, identity),
      max_concurrency: 20,
      timeout: @timeout + 1_000,
      on_timeout: :kill_task
    )
    |> Enum.zip_with(cells, fn
      {:ok, answer}, cell -> {cell, answer}
      {:exit, _}, cell -> {cell, {:error, "no answer in time"}}
    end)
  end

  defp ask_one(cell, question, params, identity) do
    timeouts = [
      connect_timeout: 3_000,
      receive_timeout: @timeout,
      request_timeout: @timeout,
      max_body: @max_body
    ]

    case Client.post(cell.address, "/cell/" <> question, params, identity, timeouts) do
      {:error, {404, _}} -> {:error, "its release does not know this question"}
      {:error, {status, _}} -> {:error, "answered with status #{status}"}
      answer -> answer
    end
  rescue
    # Linked to who asks: one cell's odd answer would take the others' with it.
    e ->
      Logger.warning("directory: #{cell.name} not asked: #{inspect(e.__struct__)}")
      {:error, "unexpected answer"}
  end

  defp identity do
    key = X509.new_key()
    certificate = X509.issue(@name, X509.public(key), Authority.get().private_key)
    [cert: certificate, key: {:ECPrivateKey, key}]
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
