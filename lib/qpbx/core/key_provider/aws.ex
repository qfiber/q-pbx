defmodule QPBX.Core.KeyProvider.Aws do
  @moduledoc """
  AWS KMS `Encrypt` and `Decrypt`, signed with SigV4. Options: `region`, `key_id` (ARN or
  alias), optional `endpoint` (a KMS-compatible test server); credentials from
  `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`, or without them the
  instance role's (IMDSv2), so no long-lived key is kept on the server or in its backups.
  """

  @imds "http://169.254.169.254"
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

    with {:ok, creds} <- credentials(opts), do: signed(url, region, creds, action, body, opts)
  end

  defp signed(url, region, creds, action, body, opts) do
    KeyProvider.request(
      [
        method: :post,
        url: url,
        headers: [
          {"x-amz-target", "TrentService." <> action},
          {"content-type", "application/x-amz-json-1.1"}
        ],
        body: Jason.encode!(Map.put(body, "EncryptionContext", KeyProvider.context())),
        aws_sigv4: [service: "kms", region: region] ++ creds
      ] ++ KeyProvider.tls(url),
      opts
    )
  end

  defp credentials(opts) do
    case System.get_env("AWS_ACCESS_KEY_ID") do
      id when id in [nil, ""] ->
        instance_role(opts[:imds] || @imds, opts)

      id ->
        {:ok,
         [
           access_key_id: id,
           secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
           token: System.get_env("AWS_SESSION_TOKEN")
         ]}
    end
  end

  # The metadata service answers on a link-local address only, over plain HTTP by design; IMDSv2's
  # session token keeps a forged request (SSRF) from reading it.
  defp instance_role(base, opts) do
    get = fn path, headers ->
      [url: base <> path, headers: headers, receive_timeout: 2_000, retry: false]
      |> Keyword.merge(opts[:req_options] || [])
      |> Req.request()
    end

    path = "/latest/meta-data/iam/security-credentials/"

    with {:ok, %{status: 200, body: token}} <-
           Req.request(
             Keyword.merge(
               [
                 method: :put,
                 url: base <> "/latest/api/token",
                 headers: [{"x-aws-ec2-metadata-token-ttl-seconds", "300"}],
                 receive_timeout: 2_000,
                 retry: false
               ],
               opts[:req_options] || []
             )
           ),
         auth = [{"x-aws-ec2-metadata-token", token}],
         {:ok, %{status: 200, body: roles}} <- get.(path, auth),
         [role | _] <- String.split(roles, "\n", trim: true),
         {:ok, %{status: 200, body: c}} <- get.(path <> role, auth),
         %{"AccessKeyId" => id, "SecretAccessKey" => secret} = c <- decoded(c) do
      {:ok, [access_key_id: id, secret_access_key: secret, token: c["Token"]]}
    else
      _ -> {:error, :no_aws_credentials}
    end
  end

  defp decoded(body) when is_binary(body), do: Jason.decode!(body)
  defp decoded(body), do: body
end
