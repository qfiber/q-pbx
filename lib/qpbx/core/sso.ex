defmodule QPBX.Core.Sso do
  @moduledoc """
  Single sign-on of a company's users (#92): its settings (`QPBX.Core.SsoSettings`), and the
  account a person proven by the provider gets (`sign_in/2`). The protocol itself is
  `QPBX.Integrations.Oidc`. A provider only ever opens accounts of its own company.
  """
  import Ecto.Query
  alias QPBX.Core.{Accounts, Changes, PlanLimit, Reservations, Scope, SsoSettings, Suspension}
  alias QPBX.Core.{Tenant, User, Users}
  alias QPBX.Repo

  @actor {:system, "sso"}
  @microsoft "https://login.microsoftonline."

  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> Repo.get(SsoSettings, tid) end) || %SsoSettings{tenant_id: tid}

  def change(%SsoSettings{} = s, attrs \\ %{}), do: SsoSettings.changeset(s, attrs)

  @doc """
  Saves checked settings (`change/2`) with the provider's `issuer` and endpoints. Only by a
  person of the company: whoever sets the provider can sign in as its users.
  """
  def put(%Scope{kind: :tenant} = scope, %Ecto.Changeset{} = cs, found, %User{} = actor) do
    cs = Ecto.Changeset.change(%{cs | action: nil}, Map.take(found, [:issuer, :provider]))

    Scope.run(scope, fn ->
      # Another provider or client names people differently: they are matched by email again.
      if Enum.any?([:issuer, :client_id], &is_map_key(cs.changes, &1)), do: unlink(scope)
      Changes.save(cs, actor, "sso.update")
    end)
  end

  def put(_, _, _, _), do: {:error, :not_allowed}

  @doc "Turns single sign-on off."
  def delete(%Scope{kind: :tenant} = scope, %User{} = actor) do
    settings = fn -> Repo.get(SsoSettings, scope.tenant_id) end

    Reservations.delete(settings, fn ->
      Scope.run(scope, fn -> remove(settings.(), scope, actor) end)
    end)
  end

  def delete(_, _), do: {:error, :not_allowed}

  defp remove(nil, _scope, _actor), do: {:error, :not_found}

  defp remove(s, scope, actor) do
    unlink(scope)
    Changes.delete(s, actor, "sso.delete", %{issuer: s.issuer})
  end

  defp unlink(%Scope{tenant_id: tid}) do
    Repo.update_all(from(u in User, where: u.tenant_id == ^tid and not is_nil(u.sso_subject)),
      set: [sso_subject: nil]
    )
  end

  @doc "`{tenant, settings}` of the company with this slug when it has single sign-on, or nil."
  def of_slug(slug) when is_binary(slug) do
    Repo.one(
      from t in Tenant,
        join: s in SsoSettings,
        on: s.tenant_id == t.id,
        where: t.slug == ^slug,
        select: {t, s}
    )
  end

  def of_slug(_), do: nil

  @doc "Whether this account may not use a password: its company requires single sign-on."
  def only?(%User{tenant_id: tid} = user) do
    match?(%{required: true}, Repo.get(SsoSettings, tid)) and
      User.role(Repo.preload(user, :user_role)) != "tenant_admin"
  end

  def only?(_), do: false

  @doc """
  The account of the person in `claims` (a verified ID token's): the one linked to them before,
  else the company's with their email (linked now), else a new one. Their role follows their
  groups when admin groups are set. `{:error, reason}`: `:suspended`, `:email_missing`,
  `:email_unverified`, `:email_domain`, `:too_many_groups`, `:no_group`, `:no_account`,
  `:other_account`, `:disabled`, `:directory_unavailable` (a new account, `QPBX.Core.Reservations`).
  """
  def sign_in(%SsoSettings{} = s, %{"sub" => sub} = claims) do
    tenant = Repo.get!(Tenant, s.tenant_id)

    with :ok <- if(Suspension.suspended?(tenant), do: {:error, :suspended}, else: :ok),
         {:ok, email} <- email(s, claims),
         {:ok, role} <- role(s, claims),
         {:ok, user} <- account(s, tenant, sub, email, claims, role),
         nil <- user.disabled_at do
      {:ok, with_role(user, role)}
    else
      %DateTime{} -> {:error, :disabled}
      error -> error
    end
  end

  defp email(s, claims) do
    email = String.trim(address(s, claims) || "")
    domain = email |> String.split("@") |> List.last() |> String.downcase()

    cond do
      not String.contains?(email, "@") -> {:error, :email_missing}
      claims["email_verified"] in [false, "false"] -> {:error, :email_unverified}
      domain not in s.email_domains -> {:error, :email_domain}
      not google_member?(s, claims) -> {:error, :email_domain}
      true -> {:ok, email}
    end
  end

  # Entra ID and ADFS may send no email, but a sign-in name only their administrators set; other
  # providers' preferred_username can be the person's own choice.
  defp address(s, claims) do
    names = [claims["email"], claims["upn"]]

    names =
      if String.starts_with?(s.issuer, @microsoft),
        do: names ++ [claims["preferred_username"]],
        else: names

    Enum.find(names, &(is_binary(&1) and &1 != ""))
  end

  # Anyone can open a personal Google account with a work address; `hd` proves the company's own.
  defp google_member?(%{issuer: "https://accounts.google.com"} = s, claims),
    do: is_binary(claims["hd"]) and String.downcase(claims["hd"]) in s.email_domains

  defp google_member?(_, _), do: true

  defp role(%{admin_groups: [], user_groups: []}, _claims), do: {:ok, nil}

  defp role(s, claims) do
    groups = List.wrap(claims[s.groups_claim])
    member? = fn wanted -> Enum.any?(wanted, &(&1 in groups)) end

    cond do
      # Entra ID leaves the list out past 200 groups.
      left_out?(claims, s.groups_claim) -> {:error, :too_many_groups}
      member?.(s.admin_groups) -> {:ok, "tenant_admin"}
      s.user_groups != [] and not member?.(s.user_groups) -> {:error, :no_group}
      s.admin_groups == [] -> {:ok, nil}
      true -> {:ok, "tenant_user"}
    end
  end

  defp left_out?(claims, claim),
    do: is_map(claims["_claim_names"]) and is_map_key(claims["_claim_names"], claim)

  defp account(s, tenant, sub, email, claims, role) do
    linked = Repo.get_by(User, tenant_id: tenant.id, sso_subject: sub)

    case linked || Repo.get_by(User, email: email) do
      %User{sso_subject: ^sub, tenant_id: tid} = user when tid == tenant.id ->
        {:ok, Accounts.get_user!(user.id)}

      %User{sso_subject: nil, tenant_id: tid} = user when tid == tenant.id ->
        link(user, sub)

      %User{} ->
        {:error, :other_account}

      nil when s.create_users ->
        create(tenant, sub, email, claims, role)

      nil ->
        {:error, :no_account}
    end
  end

  defp create(tenant, sub, email, claims, role) do
    name = if is_binary(claims["name"]), do: String.trim(claims["name"]), else: ""
    name = if name == "", do: email, else: String.slice(name, 0, 200)
    attrs = %{email: email, name: name}

    case Accounts.create_user(tenant, attrs, role || "tenant_user", @actor) do
      {:ok, user} ->
        link(user, sub)

      {:error, cs} ->
        cond do
          PlanLimit.reached?(cs) -> {:error, :user_limit}
          Reservations.refusal(cs) in [:unavailable, :limited] -> {:error, :directory_unavailable}
          true -> {:error, :other_account}
        end
    end
  end

  defp link(user, sub) do
    cs =
      user
      |> Ecto.Changeset.change(sso_subject: sub)
      |> Ecto.Changeset.unique_constraint(:sso_subject, name: :users_tenant_id_sso_subject_index)

    case Repo.transact(fn -> Changes.update(cs, @actor, "user.sso_link") end) do
      {:ok, _} -> {:ok, Accounts.get_user!(user.id)}
      {:error, _} -> {:error, :other_account}
    end
  end

  # The last admin keeps the role whatever the groups say.
  defp with_role(user, role) do
    if role in [nil, User.role(user)] do
      user
    else
      scope = %Scope{kind: :tenant, tenant_id: user.tenant_id}

      case Users.set_role(scope, user.id, role, @actor) do
        {:ok, user} -> user
        {:error, :last_admin} -> user
      end
    end
  end
end
