defmodule QPBX.Core.KeyProvider.Aws do
  @moduledoc """
  AWS KMS `Encrypt` and `Decrypt`, signed with SigV4. Options: `region`, `key_id` (ARN or
  alias), optional `endpoint` (a KMS-compatible test server); credentials from
  `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`.
  """
  alias QPBX.Core.KeyProvider

  def wrap(key, opts) do
    body = %{"KeyId" => opts[:key_id], "Plaintext" => Base.encode64(key)}

    with {:ok, %{"CiphertextBlob" => blob}} <- kms(opts, "Encrypt", body), do: {:ok, blob}
  end

  def unwrap(blob, opts) do
    with {:ok, %{"Plaintext" => plain}} <-
           kms(opts, "Decrypt", %{"CiphertextBlob" => blob, "KeyId" => opts[:key_id]}),
         do: {:ok, Base.decode64!(plain)}
  end

  defp kms(opts, action, body) do
    region = opts[:region] || raise "KMS region missing"
    url = opts[:endpoint] || "https://kms.#{region}.amazonaws.com/"

    KeyProvider.request(
      [
        method: :post,
        url: url,
        headers: [
          {"x-amz-target", "TrentService." <> action},
          {"content-type", "application/x-amz-json-1.1"}
        ],
        body: Jason.encode!(Map.put(body, "EncryptionContext", KeyProvider.context())),
        aws_sigv4: [
          service: "kms",
          region: region,
          access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
          secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
          token: System.get_env("AWS_SESSION_TOKEN")
        ]
      ] ++ KeyProvider.tls(url),
      opts
    )
  end
end
