defmodule QPBX.Integrations.Oidc do
  @moduledoc """
  OpenID Connect sign-in with a company's provider (#92): the authorization code flow with PKCE,
  state and nonce. Every request goes through `OutboundHTTP` (HTTPS, public addresses only).
  The ID token's signature is checked against the provider's keys (RS256, ES256).
  """
  alias QPBX.Core.SsoSettings
  alias QPBX.Integrations.OutboundHTTP

  @endpoints ~w(authorization_endpoint token_endpoint jwks_uri)
  @leeway 60

  @doc """
  Reads a provider's endpoints: `{:ok, %{issuer: issuer, provider: map}}`, or `{:error, reason}`:
  `:unreachable`, `:not_oidc` or `:issuer_mismatch`.
  """
  def discover(issuer) do
    url = String.trim_trailing(issuer, "/") <> "/.well-known/openid-configuration"

    with {:ok, doc} <- get_json(url), do: endpoints(doc, issuer)
  end

  defp endpoints(doc, issuer) do
    same? = &(String.trim_trailing(&1, "/") == String.trim_trailing(issuer, "/"))

    cond do
      not Enum.all?(@endpoints, &https?(doc[&1])) or not is_binary(doc["issuer"]) ->
        {:error, :not_oidc}

      not same?.(doc["issuer"]) ->
        {:error, :issuer_mismatch}

      true ->
        keep = @endpoints ++ ~w(token_endpoint_auth_methods_supported scopes_supported)
        keep = if https?(doc["userinfo_endpoint"]), do: ["userinfo_endpoint" | keep], else: keep
        {:ok, %{issuer: doc["issuer"], provider: Map.take(doc, keep)}}
    end
  end

  @doc "A sign-in's secrets, kept in the browser's session until it comes back."
  def new_flow, do: Map.new([:state, :nonce, :verifier], &{&1, random()})

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc "The provider's address to send the browser to."
  def authorize_url(%SsoSettings{} = s, redirect_uri, flow) do
    query =
      URI.encode_query(%{
        response_type: "code",
        client_id: s.client_id,
        redirect_uri: redirect_uri,
        scope: scope(s),
        state: flow.state,
        nonce: flow.nonce,
        code_challenge: Base.url_encode64(:crypto.hash(:sha256, flow.verifier), padding: false),
        code_challenge_method: "S256"
      })

    url = s.provider["authorization_endpoint"]
    url <> if(String.contains?(url, "?"), do: "&", else: "?") <> query
  end

  defp scope(s) do
    if groups?(s) and "groups" in List.wrap(s.provider["scopes_supported"]),
      do: "openid email profile groups",
      else: "openid email profile"
  end

  defp groups?(s), do: s.admin_groups != [] or s.user_groups != []

  @doc """
  The person behind a `code`: `{:ok, claims}` of a verified ID token (completed from the userinfo
  endpoint when it lacks the email or groups), or `{:error, reason}`.
  """
  def claims(%SsoSettings{} = s, code, redirect_uri, flow) do
    with {:ok, %{"id_token" => jwt} = tokens} when is_binary(jwt) <-
           exchange(s, code, redirect_uri, flow),
         {:ok, %{"keys" => keys}} when is_list(keys) <- get_json(s.provider["jwks_uri"]),
         {:ok, claims} <- verify(jwt, keys),
         :ok <- check(claims, s, flow.nonce) do
      {:ok, complete(claims, s, tokens["access_token"])}
    else
      {:ok, _} -> {:error, :bad_answer}
      error -> error
    end
  end

  defp exchange(s, code, redirect_uri, flow) do
    form = %{
      grant_type: "authorization_code",
      code: code,
      redirect_uri: redirect_uri,
      code_verifier: flow.verifier
    }

    methods = s.provider["token_endpoint_auth_methods_supported"] || ["client_secret_basic"]

    {form, auth} =
      if "client_secret_post" in methods do
        {Map.merge(form, %{client_id: s.client_id, client_secret: s.client_secret}), []}
      else
        login = URI.encode_www_form(s.client_id) <> ":" <> URI.encode_www_form(s.client_secret)
        {form, [{"authorization", "Basic " <> Base.encode64(login)}]}
      end

    headers = [
      {"content-type", "application/x-www-form-urlencoded"},
      {"accept", "application/json"} | auth
    ]

    # No redirects: they would take the client's secret elsewhere.
    :post
    |> OutboundHTTP.request(s.provider["token_endpoint"],
      headers: headers,
      body: URI.encode_query(form),
      max_redirects: 0
    )
    |> json()
  end

  # Okta, among others, keeps the email and groups out of the ID token.
  defp complete(claims, %{provider: %{"userinfo_endpoint" => url}} = s, token)
       when is_binary(token) do
    missing? =
      not is_map_key(claims, "email") or (groups?(s) and not is_map_key(claims, s.groups_claim))

    sub = claims["sub"]

    with true <- missing?,
         {:ok, %{"sub" => ^sub} = more} <-
           get_json(url, [{"authorization", "Bearer " <> token}]) do
      Map.merge(more, claims)
    else
      _ -> claims
    end
  end

  defp complete(claims, _s, _token), do: claims

  ## The ID token

  defp verify(jwt, keys) do
    with [head, body, signature] <- String.split(jwt, "."),
         {:ok, %{"alg" => alg} = header} <- part(head),
         {:ok, %{} = claims} <- part(body),
         {:ok, signature} <- Base.url_decode64(signature, padding: false),
         true <-
           Enum.any?(usable(keys, header), &signed?(alg, &1, head <> "." <> body, signature)) do
      {:ok, claims}
    else
      _ -> {:error, :bad_signature}
    end
  end

  defp part(text) do
    with {:ok, json} <- Base.url_decode64(text, padding: false), do: Jason.decode(json)
  end

  defp usable(keys, header) do
    Enum.filter(keys, fn key ->
      is_map(key) and key["use"] in [nil, "sig"] and
        (header["kid"] == nil or key["kid"] == header["kid"])
    end)
  end

  defp signed?("RS256", %{"kty" => "RSA", "n" => n, "e" => e}, data, signature) do
    with {:ok, n} <- number(n), {:ok, e} <- number(e) do
      :crypto.verify(:rsa, :sha256, data, signature, [e, n])
    else
      _ -> false
    end
  end

  defp signed?(
         "ES256",
         %{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y},
         data,
         <<r::256, s::256>>
       ) do
    with {:ok, <<_::256>> = x} <- number(x), {:ok, <<_::256>> = y} <- number(y) do
      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
      :crypto.verify(:ecdsa, :sha256, data, der, [<<4>> <> x <> y, :secp256r1])
    else
      _ -> false
    end
  rescue
    # A point that is not on the curve.
    _ in ErlangError -> false
  end

  defp signed?(_, _, _, _), do: false

  defp number(text) when is_binary(text), do: Base.url_decode64(text, padding: false)
  defp number(_), do: :error

  defp check(claims, s, nonce) do
    cond do
      claims["iss"] != s.issuer ->
        {:error, :wrong_issuer}

      not for_us?(List.wrap(claims["aud"]), claims["azp"], s.client_id) ->
        {:error, :wrong_audience}

      not fresh?(claims["exp"]) ->
        {:error, :expired}

      claims["nonce"] != nonce ->
        {:error, :wrong_nonce}

      claims["sub"] in [nil, ""] or not is_binary(claims["sub"]) ->
        {:error, :bad_answer}

      true ->
        :ok
    end
  end

  # A token for several clients names the one it was issued to.
  defp for_us?([id], nil, id), do: true
  defp for_us?(audience, azp, id), do: azp == id and id in audience

  defp fresh?(exp), do: is_number(exp) and exp >= System.os_time(:second) - @leeway

  ## Requests

  defp get_json(url, headers \\ []) do
    :get
    |> OutboundHTTP.request(url, headers: [{"accept", "application/json"} | headers])
    |> json()
  end

  defp json({:ok, %{status: 200, body: body}}) do
    case Jason.decode(body) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, :not_oidc}
    end
  end

  # The provider's own error code (invalid_client, invalid_grant...) says what to fix.
  defp json({:ok, %{status: status, body: body}}) do
    case Jason.decode(body) do
      {:ok, %{"error" => code}} when is_binary(code) -> {:error, {:provider, code}}
      _ -> {:error, {:status, status}}
    end
  end

  defp json({:error, _}), do: {:error, :unreachable}

  defp https?(url), do: is_binary(url) and String.starts_with?(url, "https://")
end
