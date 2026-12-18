defmodule QPBX.Core.KeyProvider.Azure do
  @moduledoc """
  Azure Key Vault `wrapkey` and `unwrapkey` (RSA-OAEP-256) with an app's client secret.
  Options: `key_url` (`https://<vault>.vault.azure.net/keys/<name>`, a version optional),
  `tenant_id`, `client_id`, `client_secret` (an app allowed wrap key and unwrap key). The blob
  names the key version that wrapped it, so a newer version does not stop unwrapping.
  """
  alias QPBX.Core.KeyProvider

  @api "api-version=7.4"

  def wrap(key, opts) do
    url = String.trim_trailing(opts[:key_url], "/") <> "/wrapkey?" <> @api

    with {:ok, %{"kid" => kid, "value" => v}} <- call(opts, url, b64(key)),
         do: {:ok, kid <> " " <> v}
  end

  def unwrap(blob, opts) do
    with [kid, value] <- String.split(blob, " ", parts: 2),
         true <-
           String.starts_with?(kid, String.trim_trailing(opts[:key_url], "/")) || :other_key,
         {:ok, %{"value" => v}} <- call(opts, kid <> "/unwrapkey?" <> @api, value) do
      Base.url_decode64(v, padding: false)
    else
      {:error, _} = e -> e
      reason -> {:error, if(reason == :other_key, do: :blob_for_another_key, else: :bad_blob)}
    end
  end

  defp call(opts, url, value) do
    with {:ok, token} <- token(opts) do
      KeyProvider.request(
        [
          method: :post,
          url: url,
          auth: {:bearer, token},
          json: %{"alg" => "RSA-OAEP-256", "value" => value}
        ] ++ KeyProvider.tls(url),
        opts
      )
    end
  end

  defp token(opts) do
    url =
      (opts[:login_url] || "https://login.microsoftonline.com/") <>
        opts[:tenant_id] <> "/oauth2/v2.0/token"

    form = [
      grant_type: "client_credentials",
      client_id: opts[:client_id],
      client_secret: opts[:client_secret],
      scope: "https://vault.azure.net/.default"
    ]

    case KeyProvider.request([method: :post, url: url, form: form] ++ KeyProvider.tls(url), opts) do
      {:ok, %{"access_token" => t}} -> {:ok, t}
      {:ok, other} -> {:error, {:token, other}}
      error -> error
    end
  end

  defp b64(bin), do: Base.url_encode64(bin, padding: false)
end
