defmodule QPBX.Core.KeyProvider do
  @moduledoc """
  Where the Cloak master key comes from (`config :qpbx, QPBX.Core.KeyProvider`, read from the
  environment by `from_env/1`):

    * `:local`: base64 key in `QPBX_CLOAK_KEY` (from the root-only secrets file).
    * A key service: the server keeps the key only wrapped by it (`blob_file`), unwrapped at
      start-up, so the plain key never rests on disk; the service logs every unwrap and access
      can be revoked there. `:aws_kms` (`KeyProvider.Aws`), `:gcp_kms` (`KeyProvider.Gcp`),
      `:azure_key_vault` (`KeyProvider.Azure`), `:vault` (HashiCorp Vault or OpenBao Transit,
      `KeyProvider.Transit`).

  Where the service allows it, the key is bound to Q-PBX by a context (`context/0`), so the blob
  cannot be unwrapped for another purpose without it.
  """
  alias QPBX.Core.KeyProvider.{Aws, Azure, Gcp, Transit}

  @providers %{aws_kms: Aws, gcp_kms: Gcp, azure_key_vault: Azure, vault: Transit}
  @context %{"app" => "q-pbx", "purpose" => "cloak-master-key"}
  @blob_file "/etc/qpbx/master-key.kms"

  # Each key service's options and the variables they come from ({name, default}: optional).
  @env %{
    "aws_kms" => [
      region: "QPBX_KMS_REGION",
      key_id: "QPBX_KMS_KEY_ID",
      endpoint: {"QPBX_KMS_ENDPOINT", nil}
    ],
    "gcp_kms" => [key: "QPBX_GCP_KEY", credentials_file: "QPBX_GCP_CREDENTIALS_FILE"],
    "azure_key_vault" => [
      key_url: "QPBX_AZURE_KEY_URL",
      tenant_id: "QPBX_AZURE_TENANT_ID",
      client_id: "QPBX_AZURE_CLIENT_ID",
      client_secret: "QPBX_AZURE_CLIENT_SECRET"
    ],
    "vault" => [
      address: "QPBX_VAULT_ADDR",
      mount: {"QPBX_VAULT_MOUNT", "transit"},
      key: "QPBX_VAULT_KEY",
      role_id: "QPBX_VAULT_ROLE_ID",
      secret_id: "QPBX_VAULT_SECRET_ID",
      ca_file: {"QPBX_VAULT_CA_FILE", nil}
    ]
  }

  @doc "What the key is bound to where the service takes a context."
  def context, do: @context

  @doc "The 32-byte master key."
  def master_key do
    opts = Application.get_env(:qpbx, __MODULE__, [])

    case opts[:source] || :local do
      :local -> decode!(opts[:key])
      source -> unwrap!(source, opts)
    end
  end

  @doc "Wraps the 32-byte `key` with the key service in `opts[:source]`: the blob to store."
  def wrap(key, opts) when byte_size(key) == 32,
    do: Map.fetch!(@providers, Keyword.fetch!(opts, :source)).wrap(key, opts)

  @doc "Unwraps `blob` with the key service in `opts[:source]`."
  def unwrap(blob, opts),
    do: Map.fetch!(@providers, Keyword.fetch!(opts, :source)).unwrap(blob, opts)

  @doc """
  The provider's settings from the environment (the app's start-up and the installer's wrap):
  `QPBX_KEY_PROVIDER` (`local`, `aws_kms`, `gcp_kms`, `azure_key_vault`, `vault`) and its own.
  """
  def from_env(env \\ System.get_env()) do
    case env["QPBX_KEY_PROVIDER"] || "local" do
      "local" ->
        [source: :local, key: env["QPBX_CLOAK_KEY"]]

      source when is_map_key(@env, source) ->
        blob = env["QPBX_KEY_BLOB_FILE"] || env["QPBX_KMS_BLOB_FILE"] || @blob_file

        opts =
          [source: String.to_existing_atom(source), blob_file: blob] ++
            for({opt, name} <- @env[source], do: {opt, value(env, name)})

        https!(opts[:endpoint] || opts[:address])
        opts

      other ->
        raise "unknown QPBX_KEY_PROVIDER #{inspect(other)}"
    end
  end

  # The plain master key goes to the service when it is wrapped: never over plain HTTP.
  defp https!(nil), do: :ok

  defp https!(url) do
    if URI.parse(url).scheme != "https",
      do: raise("the key service's address must start with https:// (#{url})")
  end

  defp value(env, {name, default}), do: env[name] || default
  defp value(env, name), do: env[name] || raise("#{name} is not set")

  @doc false
  # A JSON request to a key service: `{:ok, decoded body}` on 200, else `{:error, reason}`.
  def request(req, opts) do
    [receive_timeout: 10_000, retry: :transient]
    |> Keyword.merge(req)
    |> Keyword.merge(opts[:req_options] || [])
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: body}} -> {:ok, json(body)}
      {:ok, %{status: status, body: body}} -> {:error, {status, body}}
      {:error, e} -> {:error, e}
    end
  end

  @doc false
  # TLS for a key service's address, verified (an extra authority for a self-hosted one).
  def tls(url, ca_file \\ nil),
    do: [
      connect_options: [transport_opts: QPBX.Core.TLS.client_opts(URI.parse(url).host, ca_file)]
    ]

  defp json(body) when is_binary(body), do: Jason.decode!(body)
  defp json(body), do: body

  # sobelow_skip ["Traversal.FileModule"]
  # The path comes from the operator's configuration, never from a request.
  defp unwrap!(source, opts) do
    blob = opts[:blob_file] |> File.read!() |> String.trim()

    case unwrap(blob, Keyword.put(opts, :source, source)) do
      {:ok, key} when byte_size(key) == 32 -> key
      {:ok, _} -> raise "the key service returned a master key that is not 32 bytes"
      {:error, reason} -> raise "#{source} could not unwrap the master key: #{inspect(reason)}"
    end
  end

  defp decode!(nil), do: raise("master key missing (QPBX_CLOAK_KEY)")

  defp decode!(b64) do
    case Base.decode64(b64) do
      {:ok, key} when byte_size(key) == 32 -> key
      _ -> raise "master key must be 32 bytes, base64-encoded"
    end
  end
end
