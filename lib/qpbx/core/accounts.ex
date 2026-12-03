defmodule QPBX.Core.Accounts do
  @moduledoc "Platform admins and tenant users: creation, login, setup links and TOTP."
  import Ecto.Query
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Credentials, PlatformAdmin, RecoveryCodes, Tenant, User, UserRole}
  alias QPBX.Repo

  @setup_salt "account setup"
  @setup_max_age 48 * 3600
  @totp_issuer "Q-PBX"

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

  def create_user(%Tenant{} = tenant, attrs, role, actor) do
    user_cs = User.changeset(%User{tenant_id: tenant.id}, attrs)
    role_cs = UserRole.changeset(%UserRole{tenant_id: tenant.id}, %{role: role})

    Multi.new()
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

  def change_user(attrs \\ %{}), do: User.changeset(%User{}, attrs)

  @doc "Emails of these platform admins and users, by id (audit log display); `tenant_id` limits to its users."
  def account_emails(ids, tenant_id \\ nil) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    users = from(u in User, where: u.id in ^ids, select: {u.id, u.email})
    users = if tenant_id, do: where(users, [u], u.tenant_id == ^tenant_id), else: users

    admins =
      if tenant_id,
        do: [],
        else: Repo.all(from a in PlatformAdmin, where: a.id in ^ids, select: {a.id, a.email})

    Map.new(Repo.all(users) ++ admins)
  end

  def list_platform_admins, do: Repo.all(from a in PlatformAdmin, order_by: a.email)

  @doc "A fresh setup link token for an account (audited); the caller sends or shows it."
  def issue_setup_link(account, actor) do
    {:ok, _} = actor |> Audit.entry("account.setup_link_issued", account, %{}) |> Repo.insert()
    {:ok, setup_token(account)}
  end

  def change_platform_admin(attrs \\ %{}), do: PlatformAdmin.changeset(%PlatformAdmin{}, attrs)

  def get_platform_admin(id), do: Repo.get(PlatformAdmin, id)
  def get_user(id), do: User |> Repo.get(id) |> Repo.preload([:user_role, :tenant])
  def get_user!(id), do: User |> Repo.get!(id) |> Repo.preload([:user_role, :tenant])

  @doc "A platform admin or tenant user with this email, platform admins first."
  def find_account_by_email(email) do
    Repo.get_by(PlatformAdmin, email: email) ||
      Repo.get_by(User, email: email) |> Repo.preload([:user_role, :tenant])
  end

  def list_users(%Tenant{id: tenant_id}),
    do:
      Repo.all(
        from u in User, where: u.tenant_id == ^tenant_id, order_by: u.email, preload: :user_role
      )

  ## Login

  def authenticate_platform_admin(email, password),
    do: authenticate(PlatformAdmin, email, password)

  def authenticate_user(email, password) do
    with {:ok, user} <- authenticate(User, email, password),
         do: {:ok, Repo.preload(user, [:user_role, :tenant])}
  end

  defp authenticate(schema, email, password) when is_binary(email) and is_binary(password) do
    account = Repo.get_by(schema, email: String.trim(email))
    if Credentials.valid_password?(account, password), do: {:ok, account}, else: :error
  end

  defp authenticate(_, _, _), do: :error

  ## Setup links (one-time: the token stops working once the password changes)

  def setup_token(account) do
    Plug.Crypto.sign(secret(), @setup_salt, {kind(account), account.id, fingerprint(account)})
  end

  def account_from_setup_token(token) when is_binary(token) do
    with {:ok, {kind, id, fp}} <-
           Plug.Crypto.verify(secret(), @setup_salt, token, max_age: @setup_max_age),
         %{} = account <- load(kind, id),
         true <- Plug.Crypto.secure_compare(fp, fingerprint(account)) do
      {:ok, account}
    else
      _ -> :error
    end
  end

  def account_from_setup_token(_), do: :error

  def change_password(account, attrs \\ %{}), do: Credentials.password_changeset(account, attrs)

  @doc "Sets the password from a setup link. Every existing session of the account ends."
  def complete_setup(account, attrs) do
    Multi.new()
    |> Multi.update(:account, Credentials.password_changeset(account, attrs))
    |> Audit.add(account, "account.setup", :account, %{})
    |> Audit.commit(:account)
    |> revoke_sessions_on_success(account)
  end

  # Credentials changed: no session may outlive them.
  defp revoke_sessions_on_success({:ok, _} = ok, account) do
    {:ok, _} = QPBX.Core.Sessions.revoke_all(account, {:system, "credentials-changed"})
    ok
  end

  defp revoke_sessions_on_success(error, _account), do: error

  defp fingerprint(%{hashed_password: hash}),
    do: :crypto.hash(:sha256, hash || "") |> binary_part(0, 12) |> Base.url_encode64()

  defp kind(%PlatformAdmin{}), do: :platform_admin
  defp kind(%User{}), do: :user
  defp load(:platform_admin, id), do: get_platform_admin(id)
  defp load(:user, id), do: get_user(id)

  ## TOTP

  def new_totp_secret, do: NimbleTOTP.secret()

  def totp_uri(account, secret),
    do: NimbleTOTP.otpauth_uri("#{@totp_issuer}:#{account.email}", secret, issuer: @totp_issuer)

  def totp_enabled?(%{totp_secret: secret}), do: is_binary(secret)

  @doc "Platform admins and tenant admins must use 2FA; tenant users once they have enrolled."
  def requires_totp?(%PlatformAdmin{}), do: true
  def requires_totp?(%User{} = user), do: admin?(user) or totp_enabled?(user)

  @doc "Whether this account may skip 2FA enrolment (tenant users only)."
  def totp_optional?(%User{} = user), do: not admin?(user)
  def totp_optional?(_), do: false

  defp admin?(user), do: User.role(Repo.preload(user, :user_role)) == "tenant_admin"

  @doc """
  First enrolment only (the login's 2FA step): an account that has 2FA keeps it; moving it to a
  new phone is `QPBX.Core.OwnAccount.set_totp/5`, signed in and with the current password.
  """
  def enable_totp(account, secret, code) do
    cond do
      totp_enabled?(Repo.reload!(account)) -> {:error, :already_enabled}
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
  (`QPBX.Core.RecoveryCodes`) works in its place once.
  """
  def verify_totp(%{totp_secret: secret} = account, code) when is_binary(secret) do
    cond do
      valid_code?(secret, code, account.totp_last_used_at) ->
        account |> Ecto.Changeset.change(totp_last_used_at: now()) |> Repo.update()

      is_binary(code) and RecoveryCodes.shaped?(code) ->
        use_recovery_code(account, code)

      true ->
        {:error, :invalid_code}
    end
  end

  def verify_totp(_, _), do: {:error, :invalid_code}

  defp use_recovery_code(account, code) do
    case RecoveryCodes.take(account.recovery_codes || [], code) do
      {:ok, rest} ->
        Multi.new()
        |> Multi.update(:account, Ecto.Changeset.change(account, recovery_codes: rest))
        |> Audit.add(account, "account.recovery_code_used", :account, %{left: length(rest)})
        |> Audit.commit(:account)

      :error ->
        {:error, :invalid_code}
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
