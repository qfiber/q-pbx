defmodule QPBX.Core.Accounts do
  @moduledoc "Platform admins and tenant users: creation, login, setup links and TOTP."
  import Ecto.Query
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Credentials, DirectoryAccounts, LoginGuard, PlanLimit}
  alias QPBX.Core.{PlatformAdmin, RecoveryCodes}
  alias QPBX.Core.{Reseller, ResellerAdmin, Reservations, Sessions}
  alias QPBX.Core.{SharedSettings, Tenant, User, UserRole}
  alias QPBX.Repo

  @setup_salt "account setup"
  @setup_max_age 48 * 3600

  ## Creation

  def create_platform_admin(attrs, actor) do
    Multi.new()
    |> Multi.insert(:account, PlatformAdmin.changeset(%PlatformAdmin{locale: "en"}, attrs))
    |> Audit.add(
      actor,
      "platform_admin.create",
      :account,
      Map.drop(attrs_map(attrs), ["password"])
    )
    |> Audit.commit(:account)
  end

  @doc "A reseller's admin (audited `reseller_admin.create`); the caller sends the setup link."
  def create_reseller_admin(%Reseller{id: rid} = reseller, attrs, actor) do
    cs = ResellerAdmin.changeset(%ResellerAdmin{reseller_id: rid, locale: "en"}, attrs)

    with :ok <- SharedSettings.changeable(reseller) do
      Reservations.write(cs, actor, fn ->
        Multi.new()
        |> Multi.insert(:account, cs)
        |> Audit.add(
          actor,
          "reseller_admin.create",
          :account,
          Map.put(cs.changes, :reseller_id, rid)
        )
        |> Audit.commit(:account)
      end)
    end
  end

  @doc """
  Removes a reseller's admin (audited); its sessions end with it. In a cell also one of its own whose reseller is
  the directory's; `{:error, :directory_account}` for one that is there.
  """
  def delete_reseller_admin(%ResellerAdmin{} = admin, actor) do
    with :ok <- DirectoryAccounts.own(admin) do
      {:ok, _} = Sessions.revoke_all(admin, {:system, "account-removed"})

      Reservations.delete(admin, fn ->
        Multi.new()
        |> Multi.delete(:account, admin)
        |> Audit.add(actor, "reseller_admin.delete", :account, %{email: admin.email})
        |> Audit.commit(:account)
      end)
    end
  end

  def list_reseller_admins(%Reseller{id: rid}),
    do: Repo.all(from a in ResellerAdmin, where: a.reseller_id == ^rid, order_by: a.email)

  def change_reseller_admin(attrs \\ %{}), do: ResellerAdmin.changeset(%ResellerAdmin{}, attrs)

  def get_reseller_admin(id), do: ResellerAdmin |> Repo.get(id) |> Repo.preload(:reseller)

  def create_user(%Tenant{} = tenant, attrs, role, actor) do
    checked = fn ->
      [
        User.changeset(%User{tenant_id: tenant.id}, attrs),
        UserRole.changeset(%UserRole{tenant_id: tenant.id}, %{role: role})
      ]
    end

    Reservations.write(checked, actor, fn -> insert_user(tenant, attrs, role, actor) end)
  end

  @doc false
  # For a caller's own transaction, the email reserved before it (`QPBX.Core.Reservations`).
  def insert_user(%Tenant{} = tenant, attrs, role, actor) do
    user_cs = User.changeset(%User{tenant_id: tenant.id}, attrs)
    role_cs = UserRole.changeset(%UserRole{tenant_id: tenant.id}, %{role: role})

    Multi.new()
    |> Multi.run(:room, fn _, _ -> room(tenant.id, user_cs) end)
    |> Multi.insert(:account, user_cs)
    |> Multi.insert(:role, fn %{account: user} ->
      Ecto.Changeset.put_change(role_cs, :user_id, user.id)
    end)
    |> Audit.add(actor, "user.create", :account, Map.put(user_cs.changes, :role, role))
    |> Audit.commit(:account)
    |> case do
      {:ok, user} -> {:ok, get_user!(user.id)}
      error -> error
    end
  end

  defp room(tenant_id, cs) do
    tenant = PlanLimit.lock(tenant_id)

    with :ok <-
           PlanLimit.check(tenant, :max_users, User, cs, :email, "the plan allows %{max} users"),
         do: {:ok, tenant}
  end

  def change_user(attrs \\ %{}), do: User.changeset(%User{}, attrs)

  @doc "Emails of these platform admins and users, by id (audit log display); `tenant_id` limits to its users."
  def account_emails(ids, tenant_id \\ nil) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    users = from(u in User, where: u.id in ^ids, select: {u.id, u.email})
    users = if tenant_id, do: where(users, [u], u.tenant_id == ^tenant_id), else: users

    admins =
      if tenant_id,
        do: [],
        else:
          Repo.all(from a in PlatformAdmin, where: a.id in ^ids, select: {a.id, a.email}) ++
            Repo.all(from a in ResellerAdmin, where: a.id in ^ids, select: {a.id, a.email})

    Map.new(Repo.all(users) ++ admins)
  end

  def list_platform_admins, do: Repo.all(from a in PlatformAdmin, order_by: a.email)

  @doc """
  A fresh setup link token for an account (audited); the caller sends or shows it.
  `{:error, :directory_account}`: its password is on the directory.
  """
  def issue_setup_link(account, actor) do
    with :ok <- DirectoryAccounts.own(account) do
      {:ok, _} = actor |> Audit.entry("account.setup_link_issued", account, %{}) |> Repo.insert()
      {:ok, setup_token(account)}
    end
  end

  def change_platform_admin(attrs \\ %{}), do: PlatformAdmin.changeset(%PlatformAdmin{}, attrs)

  def get_platform_admin(id), do: Repo.get(PlatformAdmin, id)

  # Raised whenever the terms' text changes: every platform admin accepts it again.
  @terms_version 1

  @doc "The version of the terms of use and license a platform admin accepts."
  def terms_version, do: @terms_version

  @doc "Whether the platform admin accepted the current terms."
  def terms_accepted?(%PlatformAdmin{terms_version: v}), do: v == @terms_version

  @doc "Records that the platform admin accepted the current terms (audited)."
  def accept_terms(%PlatformAdmin{} = admin) do
    Multi.new()
    |> Multi.update(
      :account,
      Ecto.Changeset.change(admin,
        terms_version: @terms_version,
        terms_accepted_at: DateTime.utc_now(:second)
      )
    )
    |> Audit.add(admin, "platform_admin.accept_terms", :account, %{version: @terms_version})
    |> Audit.commit(:account)
  end

  def get_user(id), do: User |> Repo.get(id) |> Repo.preload([:user_role, :tenant])
  def get_user!(id), do: User |> Repo.get!(id) |> Repo.preload([:user_role, :tenant])

  @doc """
  The platform admin, reseller admin or tenant user with this email, the first found in that order; one of this
  installation's own before a directory's.
  """
  def find_account_by_email(email) do
    found =
      Enum.filter(
        [by_email(PlatformAdmin, email), by_email(ResellerAdmin, email), by_email(User, email)],
        & &1
      )

    account = Enum.find(found, &(DirectoryAccounts.own(&1) == :ok)) || List.first(found)
    if is_struct(account, User), do: Repo.preload(account, [:user_role, :tenant]), else: account
  end

  @doc "The account of one kind (`:platform_admin`, `:reseller_admin` or `:user`) with this email, or nil."
  def find_account_by_email(email, kind) when is_binary(email),
    do: kind |> schema() |> by_email(String.trim(email))

  def find_account_by_email(_email, _kind), do: nil

  defp by_email(User, email), do: Repo.get_by(User, email: email)

  # A directory's person whose email went to another there: the one who entered last.
  defp by_email(schema, email) do
    Repo.one(
      from a in schema,
        where: a.email == ^email,
        order_by: [asc: a.from_directory, desc: a.updated_at],
        limit: 1
    )
  end

  def list_users(%Tenant{id: tenant_id}),
    do:
      Repo.all(
        from u in User, where: u.tenant_id == ^tenant_id, order_by: u.email, preload: :user_role
      )

  ## Login

  @doc "`{:ok, admin}`, `{:error, :suspended}` (its reseller suspended) or `:error`."
  def authenticate_reseller_admin(email, password) do
    with {:ok, admin} <- authenticate(ResellerAdmin, email, password) do
      admin = Repo.preload(admin, :reseller)
      if admin.reseller.suspended_at, do: {:error, :suspended}, else: {:ok, admin}
    end
  end

  def authenticate_platform_admin(email, password),
    do: authenticate(PlatformAdmin, email, password)

  @doc "`{:ok, user}`, `{:error, :suspended | :moving | :disabled}` (the right password, its company suspended or moving, or the user disabled) or `:error`."
  def authenticate_user(email, password) do
    with {:ok, user} <- authenticate(User, email, password) do
      user = Repo.preload(user, [:user_role, :tenant])

      case QPBX.Core.Suspension.let_in(user.tenant) do
        :ok when user.disabled_at != nil -> {:error, :disabled}
        :ok -> {:ok, user}
        refused -> refused
      end
    end
  end

  defp authenticate(schema, email, password) when is_binary(email) and is_binary(password) do
    account = by_email(schema, String.trim(email))
    ok? = Credentials.valid_password?(account, password)
    # A change of password that was on its way when the account became a copy gives none back.
    if ok? and DirectoryAccounts.own(account) == :ok, do: {:ok, account}, else: :error
  end

  defp authenticate(_, _, _), do: :error

  ## Setup links (one-time: the token stops working once the password changes, or once a newer
  ## link is issued)

  @doc "A new setup link token for `account`; every earlier one stops working."
  def setup_token(%schema{} = account) do
    {1, [n]} =
      Repo.update_all(
        from(a in schema, where: a.id == ^account.id, select: a.setup_link_counter),
        inc: [setup_link_counter: 1]
      )

    Plug.Crypto.sign(secret(), @setup_salt, {kind(account), account.id, fingerprint(account), n})
  end

  def account_from_setup_token(token) when is_binary(token) do
    with {:ok, payload} <-
           Plug.Crypto.verify(secret(), @setup_salt, token, max_age: @setup_max_age),
         {kind, id, fp, n} <- with_counter(payload),
         %{} = account <- load(kind, id),
         :ok <- DirectoryAccounts.own(account),
         nil <- Map.get(account, :disabled_at),
         true <- n == account.setup_link_counter,
         true <- Plug.Crypto.secure_compare(fp, fingerprint(account)) do
      {:ok, account}
    else
      _ -> :error
    end
  end

  def account_from_setup_token(_), do: :error

  # Links issued before the counter existed count as number 0 (valid until a new one is issued).
  defp with_counter({kind, id, fp}), do: {kind, id, fp, 0}
  defp with_counter({_kind, _id, _fp, n} = payload) when is_integer(n), do: payload
  defp with_counter(_), do: :error

  def change_password(account, attrs \\ %{}), do: Credentials.password_changeset(account, attrs)

  @doc "Sets the password from a setup link. Every existing session of the account ends."
  def complete_setup(account, attrs) do
    with :ok <- DirectoryAccounts.own(account) do
      Multi.new()
      |> Multi.update(:account, Credentials.password_changeset(account, attrs))
      |> Audit.add(account, "account.setup", :account, %{})
      |> Audit.commit(:account)
      |> revoke_sessions_on_success(account)
    end
  end

  # Credentials changed: no session may outlive them.
  defp revoke_sessions_on_success({:ok, _} = ok, account) do
    {:ok, _} = Sessions.revoke_all(account, {:system, "credentials-changed"})
    ok
  end

  defp revoke_sessions_on_success(error, _account), do: error

  defp fingerprint(%{hashed_password: hash}),
    do: :crypto.hash(:sha256, hash || "") |> binary_part(0, 12) |> Base.url_encode64()

  defp kind(%PlatformAdmin{}), do: :platform_admin
  defp kind(%ResellerAdmin{}), do: :reseller_admin
  defp kind(%User{}), do: :user
  defp load(:platform_admin, id), do: get_platform_admin(id)
  defp load(:reseller_admin, id), do: get_reseller_admin(id)
  defp load(:user, id), do: get_user(id)

  defp schema(:platform_admin), do: PlatformAdmin
  defp schema(:reseller_admin), do: ResellerAdmin
  defp schema(_), do: User

  ## TOTP

  def new_totp_secret, do: NimbleTOTP.secret()

  @doc "What an authenticator app reads from the QR code: the entry is named after the account's brand."
  def totp_uri(account, secret) do
    # A colon ends the issuer in the label.
    issuer = String.replace(QPBX.Core.Brands.of(account).name, ":", " ")
    NimbleTOTP.otpauth_uri("#{issuer}:#{account.email}", secret, issuer: issuer)
  end

  def totp_enabled?(%{totp_secret: secret}), do: is_binary(secret)

  @doc "Whether the account has a second factor: the app's codes or a passkey."
  def two_factor?(account), do: totp_enabled?(account) or QPBX.Core.Passkeys.any?(account)

  @doc """
  Before a change of credentials on My account: `proof` holds the current `password` and, when
  the account has a second factor, its current `code` (from the app, or a recovery code), so a
  stolen session and password cannot replace the factor. Wrong ones count as failed sign-ins:
  from `ip` (nil for an address exempt from the limits), and a wrong code towards the account's
  limit. `{:ok, account}` (the code used up), `{:error, :password | :current_code | :blocked}`, or
  `{:error, :directory_account}`: this cell knows neither of them.
  """
  def confirm(account, %{password: password, code: code, ip: ip}) do
    cond do
      DirectoryAccounts.own(account) != :ok ->
        {:error, :directory_account}

      blocked?(account, ip) ->
        {:error, :blocked}

      not Credentials.valid_password?(account, password) ->
        _ = LoginGuard.failure(ip, account, :password, ip != nil)
        {:error, :password}

      not two_factor?(account) ->
        {:ok, account}

      true ->
        # The stored state, not the page's copy: a code used since it was loaded counts.
        fresh = Repo.reload!(account)
        current = %{account | totp_last_used_at: fresh.totp_last_used_at}

        with {:error, _} <- verify_totp(%{current | recovery_codes: fresh.recovery_codes}, code) do
          _ = LoginGuard.failure(ip, account, :totp, ip != nil)
          {:error, :current_code}
        end
    end
  end

  defp blocked?(account, ip),
    do: LoginGuard.totp_check(account) != :ok or (ip != nil and LoginGuard.check(ip) != :ok)

  @doc """
  First enrolment only (the login's 2FA step): an account that has 2FA keeps it; moving it to a
  new phone is `QPBX.Core.OwnAccount.set_totp/5`, signed in and with the current password.
  """
  def enable_totp(account, secret, code) do
    cond do
      DirectoryAccounts.own(account) != :ok -> {:error, :directory_account}
      two_factor?(Repo.reload!(account)) -> {:error, :already_enabled}
      valid_code?(secret, code, nil) -> do_enable_totp(account, secret)
      true -> {:error, :invalid_code}
    end
  end

  defp do_enable_totp(account, secret) do
    changes = %{totp_secret: secret, totp_last_used_at: now()}

    Multi.new()
    |> Multi.update(:account, Ecto.Changeset.change(account, changes))
    |> Audit.add(account, "account.totp_enable", :account, %{})
    |> Audit.commit(:account)
    |> revoke_sessions_on_success(account)
  end

  @doc """
  Checks a code and records its use, so the same code cannot be replayed. A recovery code
  (`QPBX.Core.RecoveryCodes`) works in its place once, also for an account with passkeys only.
  """
  def verify_totp(%{totp_secret: secret} = account, code) do
    cond do
      is_binary(secret) and valid_code?(secret, code, account.totp_last_used_at) ->
        mark_code_used(account)

      is_binary(code) and RecoveryCodes.shaped?(code) ->
        use_recovery_code(account, code)

      true ->
        {:error, :invalid_code}
    end
  end

  # Written only if no other request used a code since this one read the account, so two
  # requests with the same code cannot both pass.
  defp mark_code_used(%schema{id: id, totp_last_used_at: last} = account) do
    now = now()
    query = from(a in schema, where: a.id == ^id)

    query =
      if last,
        do: where(query, [a], a.totp_last_used_at == ^last),
        else: where(query, [a], is_nil(a.totp_last_used_at))

    case Repo.update_all(query, set: [totp_last_used_at: now]) do
      {1, _} -> {:ok, %{account | totp_last_used_at: now}}
      _ -> {:error, :invalid_code}
    end
  end

  # The code is removed only if it is still stored (one request wins), in the same transaction
  # as its audit entry.
  defp use_recovery_code(%schema{id: id} = account, code) do
    with {:ok, found} <- RecoveryCodes.find(account.recovery_codes || [], code),
         {:ok, rest} <- Repo.transaction(fn -> take_code(schema, id, found, account) end) do
      {:ok, %{account | recovery_codes: rest}}
    else
      _ -> {:error, :invalid_code}
    end
  end

  defp take_code(schema, id, found, account) do
    query =
      from a in schema,
        where: a.id == ^id and ^found in a.recovery_codes,
        select: a.recovery_codes,
        update: [set: [recovery_codes: fragment("array_remove(?, ?)", a.recovery_codes, ^found)]]

    case Repo.update_all(query, []) do
      {1, [rest]} ->
        {:ok, _} =
          Repo.insert(
            Audit.entry(account, "account.recovery_code_used", account, %{left: length(rest)})
          )

        rest

      _ ->
        Repo.rollback(:used)
    end
  end

  @doc false
  def valid_totp_code?(secret, code, since), do: valid_code?(secret, code, since)

  defp valid_code?(secret, code, since) when is_binary(code) do
    code = String.replace(code, ~r/\s/, "")
    now = System.os_time(:second)

    # The current and the previous 30 s window, to allow for a phone clock running slightly behind.
    String.match?(code, ~r/^\d{6}$/) and
      Enum.any?([now, now - 30], &NimbleTOTP.valid?(secret, code, since: since, time: &1))
  end

  defp valid_code?(_, _, _), do: false

  ## Helpers

  defp attrs_map(attrs), do: Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
  defp secret, do: Application.fetch_env!(:qpbx, :token_secret)
end
