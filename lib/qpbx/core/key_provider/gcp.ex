defmodule QPBX.Core.KeyProvider.Gcp do
  @moduledoc """
  Google Cloud KMS `encrypt` and `decrypt`. Options: `key` (the key's resource name,
  `projects/…/locations/…/keyRings/…/cryptoKeys/…`) and `credentials_file` (a service account's
  JSON key, allowed `cloudkms.cryptoKeyVersions.useToEncrypt` and `useToDecrypt`). The context
  goes as additional authenticated data.
  """
  alias QPBX.Core.KeyProvider

  @api "https://cloudkms.googleapis.com/v1/"
  @scope "https://www.googleapis.com/auth/cloudkms"

  def wrap(key, opts) do
    with {:ok, %{"ciphertext" => c}} <-
           call(opts, "encrypt", %{"plaintext" => Base.encode64(key)}),
         do: {:ok, c}
  end

  def unwrap(blob, opts) do
    with {:ok, %{"plaintext" => p}} <- call(opts, "decrypt", %{"ciphertext" => blob}),
         do: {:ok, Base.decode64!(p)}
  end

  defp call(opts, action, body) do
    url = (opts[:endpoint] || @api) <> opts[:key] <> ":" <> action
    aad = KeyProvider.context() |> Jason.encode!() |> Base.encode64()

    with {:ok, token} <- token(opts) do
      KeyProvider.request(
        [
          method: :post,
          url: url,
          auth: {:bearer, token},
          json: Map.put(body, "additionalAuthenticatedData", aad)
        ] ++ KeyProvider.tls(url),
        opts
      )
    end
  end

  # A service account's access token: a JWT it signs, exchanged at its token address.
  # sobelow_skip ["Traversal.FileModule"]
  # The path comes from the operator's configuration, never from a request.
  defp token(opts) do
    creds = opts[:credentials_file] |> File.read!() |> Jason.decode!()
    uri = creds["token_uri"] || "https://oauth2.googleapis.com/token"
    now = System.os_time(:second)

    claims = %{
      "iss" => creds["client_email"],
      "scope" => @scope,
      "aud" => uri,
      "iat" => now,
      "exp" => now + 600
    }

    form = [
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt(claims, creds["private_key"])
    ]

    case KeyProvider.request([method: :post, url: uri, form: form] ++ KeyProvider.tls(uri), opts) do
      {:ok, %{"access_token" => t}} -> {:ok, t}
      {:ok, other} -> {:error, {:token, other}}
      error -> error
    end
  end

  @doc false
  def jwt(claims, pem) do
    [entry] = :public_key.pem_decode(pem)
    key = :public_key.pem_entry_decode(entry)
    b64 = &Base.url_encode64(&1, padding: false)

    input =
      b64.(Jason.encode!(%{"alg" => "RS256", "typ" => "JWT"})) <>
        "." <> b64.(Jason.encode!(claims))

    input <> "." <> b64.(:public_key.sign(input, :sha256, key))
  end
end
