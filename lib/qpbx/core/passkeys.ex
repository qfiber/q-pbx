defmodule QPBX.Core.Passkeys do
  @moduledoc """
  Passkeys and security keys (WebAuthn) as a second factor, next to the authenticator app's
  codes and the recovery codes; the password stays the first. `wax_` checks what the browser
  signed. The relying party is the base domain (`:webauthn_rp_id`), so one passkey works on the
  portal and on every company's own address.

  A challenge is made here, kept by the web layer (session or LiveView) and used once.
  """
  import Ecto.Query
  alias Ecto.Multi
  alias QPBX.Core.{Accounts, Audit, Credentials, Passkey, PlatformAdmin, RecoveryCodes}
  alias QPBX.Core.{Sessions, User}
  alias QPBX.Repo

  @timeout 120
  @algs [-7, -257]

  @doc "The relying party id: the base domain, or the portal's host when it is outside it."
  def rp_id, do: Application.get_env(:qpbx, :webauthn_rp_id, "localhost")

  @doc "Whether the account has a passkey."
  def any?(account), do: Repo.exists?(of(account))

  @doc "The account's passkeys, oldest first."
  def list(account), do: Repo.all(from p in of(account), order_by: p.inserted_at)

  ## Registration

  @doc """
  A challenge to add a passkey and the options for `navigator.credentials.create` (binary
  values in base64url). `{challenge, options}`.
  """
  def registration_options(account) do
    challenge = Wax.new_registration_challenge(challenge_opts(allowed_cose_algs: @algs))

    {challenge,
     %{
       challenge: b64(challenge.bytes),
       rp: %{id: challenge.rp_id, name: "Q-PBX"},
       user: %{id: b64(account.id), name: account.email, displayName: account.name},
       pubKeyCredParams: Enum.map(@algs, &%{type: "public-key", alg: &1}),
       excludeCredentials:
         Enum.map(list(account), &%{type: "public-key", id: b64(&1.credential_id)}),
       authenticatorSelection: %{residentKey: "preferred", userVerification: "preferred"},
       attestation: "none",
       timeout: @timeout * 1000
     }}
  end

  @doc """
  Adds a passkey on "My account", after the current password; the account's other sessions end
  (`keep` stays). `params`: `"attestation"` and `"client_data"` (base64url) and `"name"`.
  `{:ok, account, recovery_codes | nil}`: codes when this is the account's first second factor.
  """
  def add(account, current, challenge, params, keep) do
    if Credentials.valid_password?(account, current),
      do: save(account, challenge, params, except: keep),
      else: {:error, :password}
  end

  @doc """
  The first second factor, at sign-in (the password was just given): only for an account with
  none yet. Every session of the account ends, as with the app's first code.
  """
  def enrol(account, challenge, params) do
    if Accounts.two_factor?(account),
      do: {:error, :already_enabled},
      else: save(account, challenge, params, [])
  end

  defp save(account, challenge, params, revoke_opts) do
    with {:ok, att} <- decode(params["attestation"]),
         {:ok, client} <- decode(params["client_data"]),
         {:ok, {auth_data, _}} <- Wax.register(att, client, challenge) do
      first? = not Accounts.two_factor?(account)
      cred = auth_data.attested_credential_data

      %Passkey{
        credential_id: cred.credential_id,
        public_key: :erlang.term_to_binary(cred.credential_public_key),
        sign_count: auth_data.sign_count,
        aaguid: cred.aaguid,
        name: name(params["name"]),
        tenant_id: Map.get(account, :tenant_id)
      }
      |> owned_by(account)
      |> insert(account, first?)
      |> sessions_out(account, revoke_opts)
    else
      _ -> {:error, :invalid}
    end
  end

  defp insert(passkey, account, first?) do
    {codes, hashes} = if first?, do: RecoveryCodes.generate(), else: {nil, nil}

    Multi.new()
    |> Multi.insert(:passkey, passkey)
    |> then(fn m ->
      if first?,
        do: Multi.update(m, :account, Ecto.Changeset.change(account, recovery_codes: hashes)),
        else: m
    end)
    |> Audit.add(account, "account.passkey_add", :passkey, %{name: passkey.name})
    |> Repo.transaction()
    |> case do
      {:ok, results} -> {:ok, Map.get(results, :account, account), codes}
      # The same credential twice (the browser should have refused it).
      {:error, _, _, _} -> {:error, :invalid}
    end
  end

  defp sessions_out({:ok, _, _} = ok, account, opts) do
    {:ok, _} = Sessions.revoke_all(account, {:system, "credentials-changed"}, opts)
    ok
  end

  defp sessions_out(error, _account, _opts), do: error

  ## Sign-in

  @doc """
  A challenge for the sign-in's second step and the options for `navigator.credentials.get`.
  `{challenge, options}`.
  """
  def authentication_options(account) do
    challenge = Wax.new_authentication_challenge(challenge_opts([]))

    {challenge,
     %{
       challenge: b64(challenge.bytes),
       rpId: challenge.rp_id,
       allowCredentials:
         Enum.map(list(account), &%{type: "public-key", id: b64(&1.credential_id)}),
       userVerification: "preferred",
       timeout: @timeout * 1000
     }}
  end

  @doc """
  Checks what the passkey signed: `params` `"credential_id"`, `"authenticator_data"`,
  `"signature"`, `"client_data"` (base64url). A signature count that does not go up (a copied
  key) is refused, unless the authenticator keeps none (always 0, as synced passkeys).
  `{:ok, passkey}` or `{:error, :invalid}`.
  """
  # sobelow_skip ["Misc.BinToTerm"]
  # The stored keys are terms this module wrote from `wax_`'s decoding, read back with :safe.
  def authenticate(account, challenge, params) do
    passkeys = list(account)
    keys = Enum.map(passkeys, &{&1.credential_id, :erlang.binary_to_term(&1.public_key, [:safe])})

    with {:ok, id} <- decode(params["credential_id"]),
         {:ok, auth_data} <- decode(params["authenticator_data"]),
         {:ok, sig} <- decode(params["signature"]),
         {:ok, client} <- decode(params["client_data"]),
         {:ok, data} <- Wax.authenticate(id, auth_data, sig, client, challenge, keys),
         %Passkey{} = p <- Enum.find(passkeys, &(&1.credential_id == id)),
         true <- counted?(p.sign_count, data.sign_count) do
      used(p, data.sign_count)
    else
      _ -> {:error, :invalid}
    end
  end

  defp counted?(0, 0), do: true
  defp counted?(stored, new), do: new > stored

  # Written only if no other sign-in moved the count since it was read.
  defp used(%Passkey{id: id, sign_count: old} = p, count) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case Repo.update_all(from(k in Passkey, where: k.id == ^id and k.sign_count == ^old),
           set: [sign_count: count, last_used_at: now]
         ) do
      {1, _} -> {:ok, %{p | sign_count: count, last_used_at: now}}
      _ -> {:error, :invalid}
    end
  end

  ## Removal

  @doc """
  Removes one of the account's passkeys after the current password; other sessions end. An
  account that must keep two-factor authentication cannot remove its last second factor; one
  left with none loses its recovery codes. `{:ok, account}`.
  """
  def remove(account, id, current, keep) do
    passkey = Repo.one(from p in of(account), where: p.id == ^id)

    cond do
      is_nil(passkey) -> {:error, :not_found}
      not Credentials.valid_password?(account, current) -> {:error, :password}
      true -> do_remove(account, passkey, keep)
    end
  end

  defp do_remove(account, passkey, keep) do
    others? = Accounts.totp_enabled?(account) or Repo.aggregate(of(account), :count) > 1

    if not others? and not Accounts.totp_optional?(account) do
      {:error, :required}
    else
      # Without any second factor left, the recovery codes go too.
      codes = if others?, do: [], else: [recovery_codes: []]

      Multi.new()
      |> Multi.delete(:passkey, passkey)
      |> Multi.update(:account, Ecto.Changeset.change(account, codes))
      |> Audit.add(account, "account.passkey_remove", :passkey, %{name: passkey.name})
      |> Audit.commit(:account)
      |> tap(fn
        {:ok, _} -> Sessions.revoke_all(account, {:system, "credentials-changed"}, except: keep)
        _ -> :ok
      end)
    end
  end

  @doc false
  # An admin's reset of someone's two-factor authentication removes their passkeys too.
  def delete_all(account), do: Repo.delete_all(of(account))

  @doc false
  # The browser's origin (`Wax`'s `origin_verify_fun`): the relying party or a name under it,
  # over HTTPS (HTTP only for localhost, in development).
  def origin_ok?(origin, rp_id) do
    case URI.parse(origin) do
      %URI{scheme: "https", host: host} when is_binary(host) -> under?(host, rp_id)
      %URI{scheme: "http", host: "localhost"} -> rp_id == "localhost"
      _ -> false
    end
  end

  defp under?(host, rp_id), do: host == rp_id or String.ends_with?(host, "." <> rp_id)

  ## Helpers

  defp challenge_opts(opts) do
    rp = rp_id()

    Keyword.merge(
      [
        origin: rp,
        rp_id: rp,
        origin_verify_fun: {__MODULE__, :origin_ok?, []},
        user_verification: "preferred",
        timeout: @timeout
      ],
      opts
    )
  end

  defp of(%User{id: id}), do: from(p in Passkey, where: p.user_id == ^id)
  defp of(%PlatformAdmin{id: id}), do: from(p in Passkey, where: p.platform_admin_id == ^id)

  defp owned_by(p, %User{id: id}), do: %{p | user_id: id}
  defp owned_by(p, %PlatformAdmin{id: id}), do: %{p | platform_admin_id: id}

  defp name(n) when is_binary(n) do
    case n |> String.trim() |> String.slice(0, 60) do
      "" -> "Passkey"
      n -> n
    end
  end

  defp name(_), do: "Passkey"

  defp b64(bin), do: Base.url_encode64(bin, padding: false)

  defp decode(s) when is_binary(s), do: Base.url_decode64(s, padding: false)
  defp decode(_), do: :error
end
