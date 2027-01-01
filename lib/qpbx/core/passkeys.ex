defmodule QPBX.Core.Passkeys do
  @moduledoc """
  Passkeys and security keys (WebAuthn) as a second factor, next to the authenticator app's
  codes and the recovery codes; the password stays the first. `wax_` checks what the browser
  signed. The relying party is the base domain (`:webauthn_rp_id`), so one passkey works on the
  portal and on every company's own address (`rp_id/1`; `here?/2`).

  A challenge is made here and kept by the web layer (session or LiveView); it is spent in the
  database when used, so a copied cookie cannot bring it back. The browser's origin is the
  portal's address, or a company's or reseller's default one: browsers refuse a passkey of the
  base domain on a domain of their own, where the pages offer none.
  """
  import Ecto.Query
  require Logger
  alias Ecto.Multi

  alias QPBX.Core.{
    Accounts,
    Addresses,
    Audit,
    Brands,
    DirectoryAccounts,
    Passkey,
    PlatformAdmin,
    RecoveryCodes,
    ResellerAdmin
  }

  alias QPBX.Core.{Sessions, Tenant, User}
  alias QPBX.Repo

  @timeout 120
  @algs [-7, -257]

  @doc """
  The relying party id: the base domain, or the portal's host when it is outside it. For people of a company that came from
  another cell that cell's base domain, which their passkeys were made for.
  """
  def rp_id(account),
    do: from_elsewhere(account) || Application.get_env(:qpbx, :webauthn_rp_id, "localhost")

  @doc """
  Whether a browser takes the account's passkeys at `host`: not on a domain of a company's or reseller's own; and those of a
  company that came from another cell only on its address.
  """
  @spec here?(struct(), String.t()) :: boolean()
  def here?(account, host) do
    if from_elsewhere(account),
      do: host == Addresses.default_host(account),
      else: not Addresses.custom?(host)
  end

  defp from_elsewhere(%User{tenant_id: id}) do
    base = Tenant |> Repo.get!(id) |> Addresses.base_of()
    if base != QPBX.Core.sip_base_domain(), do: base
  end

  defp from_elsewhere(_), do: nil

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
    challenge = Wax.new_registration_challenge(challenge_opts(account, allowed_cose_algs: @algs))

    {challenge,
     %{
       challenge: b64(challenge.bytes),
       rp: %{id: challenge.rp_id, name: Brands.of(account).name},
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
  Adds a passkey on "My account", after `proof` (`Accounts.confirm/2`); the account's other sessions end
  (`keep` stays). `params`: `"attestation"` and `"client_data"` (base64url) and `"name"`.
  `{:ok, account, recovery_codes | nil}`: codes when this is the account's first second factor.
  """
  def add(account, proof, challenge, params, keep) do
    with {:ok, account} <- Accounts.confirm(account, proof),
         do: save(account, challenge, params, except: keep)
  end

  @doc """
  The first second factor, at sign-in (the password was just given): only for an account with
  none yet. Every session of the account ends, as with the app's first code.
  """
  def enrol(account, challenge, params) do
    with :ok <- DirectoryAccounts.own(account) do
      if Accounts.two_factor?(account),
        do: {:error, :already_enabled},
        else: save(account, challenge, params, [])
    end
  end

  defp save(account, challenge, params, revoke_opts) do
    with :ok <- spend(challenge),
         {:ok, att} <- decode(params["attestation"]),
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
      _ -> {:error, :invalid}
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
    challenge = Wax.new_authentication_challenge(challenge_opts(account, []))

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

    with :ok <- spend(challenge),
         {:ok, id} <- decode(params["credential_id"]),
         {:ok, auth_data} <- decode(params["authenticator_data"]),
         {:ok, sig} <- decode(params["signature"]),
         {:ok, client} <- decode(params["client_data"]),
         {:ok, data} <- Wax.authenticate(id, auth_data, sig, client, challenge, keys),
         %Passkey{} = p <- Enum.find(passkeys, &(&1.credential_id == id)) do
      if counted?(p.sign_count, data.sign_count),
        do: used(p, data.sign_count),
        else: counted_back(account, p, data.sign_count)
    else
      _ -> {:error, :invalid}
    end
  end

  # A count that went back: likely a copy of the key in someone else's hands.
  defp counted_back(account, passkey, count) do
    Logger.warning("passkeys: signature count went back on passkey #{passkey.id}")

    {:ok, _} =
      Repo.insert(
        Audit.entry({:system, "passkeys"}, "account.passkey_count_back", account, %{
          passkey: passkey.name,
          stored: passkey.sign_count,
          given: count
        })
      )

    {:error, :invalid}
  end

  # A challenge works once, whichever server or copied cookie brings it back.
  defp spend(%Wax.Challenge{bytes: bytes}) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    stale = DateTime.add(now, -2 * @timeout)
    Repo.delete_all(from c in "passkey_challenges_used", where: c.used_at < ^stale)

    case Repo.insert_all("passkey_challenges_used", [%{bytes: bytes, used_at: now}],
           on_conflict: :nothing
         ) do
      {1, _} -> :ok
      _ -> {:error, :invalid}
    end
  end

  defp spend(_), do: {:error, :invalid}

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
  Removes one of the account's passkeys after `proof` (`Accounts.confirm/2`); other sessions
  end. The last second factor stays (`{:error, :required}`). `{:ok, account}`.
  """
  def remove(account, id, proof, keep) do
    passkey = Repo.one(from p in of(account), where: p.id == ^id)

    # Every account keeps a second factor: the last one cannot go.
    with true <- passkey != nil || {:error, :not_found},
         true <- others?(account) || {:error, :required},
         {:ok, account} <- Accounts.confirm(account, proof),
         do: do_remove(account, passkey, keep)
  end

  defp others?(account),
    do: Accounts.totp_enabled?(account) or Repo.aggregate(of(account), :count) > 1

  defp do_remove(account, passkey, keep) do
    Multi.new()
    |> Multi.delete(:passkey, passkey)
    |> Multi.put(:account, account)
    |> Audit.add(account, "account.passkey_remove", :passkey, %{name: passkey.name})
    |> Audit.commit(:account)
    |> tap(fn
      {:ok, _} -> Sessions.revoke_all(account, {:system, "credentials-changed"}, except: keep)
      _ -> :ok
    end)
  end

  @doc false
  # An admin's reset of someone's two-factor authentication removes their passkeys too.
  def delete_all(account), do: Repo.delete_all(of(account))

  @doc false
  # The browser's origin (`Wax`'s `origin_verify_fun`): over HTTPS, the portal's address or a
  # company's or reseller's default one, never any other name under the base domain (HTTP only for localhost, in
  # development).
  def origin_ok?(origin, rp_id) do
    case URI.parse(origin) do
      %URI{scheme: "https", host: host, port: 443} when is_binary(host) -> ours?(host)
      %URI{scheme: "http", host: "localhost"} -> rp_id == "localhost"
      _ -> false
    end
  end

  defp ours?(host),
    do:
      host == URI.parse(Application.get_env(:qpbx, :portal_url, "")).host or
        (not Addresses.custom?(host) and here?(Addresses.owner(host)))

  # The address of a company that moved away leads to its new cell.
  defp here?(nil), do: false
  defp here?(owner), do: Map.get(owner, :moved_to) == nil

  ## Helpers

  defp challenge_opts(account, opts) do
    rp = rp_id(account)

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
  defp of(%ResellerAdmin{id: id}), do: from(p in Passkey, where: p.reseller_admin_id == ^id)

  defp owned_by(p, %User{id: id}), do: %{p | user_id: id}
  defp owned_by(p, %PlatformAdmin{id: id}), do: %{p | platform_admin_id: id}
  defp owned_by(p, %ResellerAdmin{id: id}), do: %{p | reseller_admin_id: id}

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
