defmodule QPBX.Storage.S3 do
  @moduledoc """
  S3-compatible backend (AWS, Cloudflare R2, Garage, MinIO...): each file one object,
  `<bucket>/<prefix>/<key>`, signed with AWS Signature V4 (Req's `aws_sigv4`). Over HTTPS,
  checked against the system's authorities and `ca_file` (the installation's, optional).
  Config (`config :qpbx, QPBX.Storage`): `s3: [endpoint:, port:, bucket:, region:,
  access_key:, secret_key:, prefix:, uri_style: "host" | "path", ca_file:]`.
  """
  @behaviour QPBX.Storage.Backend

  @impl true
  def write(key, blob) do
    case request(:put, key, body: IO.iodata_to_binary(blob)) do
      {:ok, %{status: s}} when s in 200..299 -> :ok
      other -> error(other)
    end
  end

  @impl true
  def read(key) do
    case request(:get, key, []) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: 404}} -> {:error, :enoent}
      other -> error(other)
    end
  end

  @impl true
  def delete(key) do
    case request(:delete, key, []) do
      {:ok, %{status: s}} when s in 200..299 or s == 404 -> :ok
      other -> error(other)
    end
  end

  defp request(method, key, opts) do
    c = Application.fetch_env!(:qpbx, QPBX.Storage)[:s3]

    url = url(c, key)

    Req.request(
      [
        method: method,
        url: url,
        aws_sigv4: [
          access_key_id: c[:access_key],
          secret_access_key: c[:secret_key],
          region: c[:region] || "us-east-1",
          service: :s3
        ],
        decode_body: false,
        receive_timeout: 60_000,
        connect_options: [
          transport_opts: QPBX.Core.TLS.client_opts(URI.parse(url).host, c[:ca_file])
        ]
      ] ++ opts ++ (c[:req_options] || [])
    )
  end

  defp url(c, key) do
    path = Enum.join(Enum.reject([c[:prefix], key], &(&1 in [nil, ""])), "/")
    port = c[:port] || 443

    if c[:uri_style] == "path",
      do: "https://#{c[:endpoint]}:#{port}/#{c[:bucket]}/#{path}",
      else: "https://#{c[:bucket]}.#{c[:endpoint]}:#{port}/#{path}"
  end

  defp error({:ok, %{status: s}}), do: {:error, {:s3, s}}
  defp error({:error, e}), do: {:error, {:s3, e}}
end
