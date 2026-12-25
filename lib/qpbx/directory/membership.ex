defmodule QPBX.Directory.Membership do
  @moduledoc """
  A cell's side: the directory it joined, the key and certificate it shows there (one row), and
  how the last heartbeats went.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Directory.{Cell, X509}
  alias QPBX.Repo

  @type t :: %__MODULE__{}

  # As `QPBX.Integrations.OutboundHTTP`.
  @max_body 1_000_000
  @refused "refused by the directory (401)"

  @primary_key {:id, :boolean, autogenerate: false}
  schema "directory_membership" do
    field :address, :string
    field :certificate, :binary
    field :private_key, QPBX.Core.Encrypted.Binary, redact: true
    field :authority, :binary
    field :last_success_at, :utc_datetime
    field :last_error_at, :utc_datetime
    field :last_error, :string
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
      now = DateTime.utc_now(:second)
      identity = [cert: m.certificate, key: {:ECPrivateKey, m.private_key}]

      result =
        case post(m.address, "/directory/heartbeat", %{}, identity) do
          {:ok, %{"time" => _}} -> [last_success_at: now]
          {:ok, _} -> [last_error_at: now, last_error: "unexpected answer"]
          {:error, text} -> [last_error_at: now, last_error: text]
        end

      # Not on a membership that replaced this one meanwhile.
      Repo.update_all(from(x in __MODULE__, where: x.certificate == ^m.certificate), set: result)
    end

    :ok
  end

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

    {:ok, saved}
  end

  # Verified like every connection the app opens; `identity` is this cell's own certificate.
  defp post(address, path, body, identity) do
    tls = Core.TLS.client_opts(URI.parse(address).host, config()[:ca_file]) ++ identity

    [
      url: address <> path,
      json: body,
      # A pool kept open would go on with the certificate it connected with.
      headers: [connection: "close"],
      into: &collect/2,
      retry: false,
      redirect: false,
      receive_timeout: 10_000,
      request_timeout: 15_000,
      connect_options: [timeout: 5_000, transport_opts: tls]
    ]
    |> Req.post()
    |> case do
      {:ok, %{body: :too_large}} -> {:error, "the answer is larger than 1 MB"}
      {:ok, %{status: 200, body: %{} = reply}} -> {:ok, reply}
      {:ok, %{status: 401}} -> {:error, @refused}
      {:ok, %{status: status}} -> {:error, "answered with status #{status}"}
      {:error, e} -> {:error, e |> Exception.message() |> String.slice(0, 300)}
    end
  end

  defp collect({:data, data}, {request, response}) do
    if byte_size(response.body) + byte_size(data) > @max_body,
      do: {:halt, {request, %{response | body: :too_large}}},
      else: {:cont, {request, update_in(response.body, &(&1 <> data))}}
  end

  defp config, do: Application.get_env(:qpbx, QPBX.Directory, [])
end
