defmodule QPBX.Core.Scim do
  @moduledoc """
  Users kept by a company's own directory over SCIM 2.0 (#92, `docs/SSO.md`): its token (part of
  `QPBX.Core.SsoSettings`) and what the directory may do with it. It reaches only users with an
  email in the company's single sign-on domains, and never chooses a role: that follows the groups
  at sign-in. The protocol itself is `QPBX.Web.Scim`.
  """
  import Ecto.Query, only: [from: 2, where: 3]

  alias QPBX.Core.{
    Accounts,
    Changes,
    PlanLimit,
    Reservations,
    Scope,
    SsoSettings,
    Suspension,
    Tenant
  }

  alias QPBX.Core.{User, Users}
  alias QPBX.Repo

  @actor {:system, "scim"}

  @doc """
  A new token for the directory, shown once; the one before stops working. Only by a person of the
  company, once single sign-on is set up.
  """
  def new_token(%Scope{kind: :tenant} = scope, %User{} = actor) do
    token = "scim_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    with {:ok, _} <- save(scope, hash(token), actor, "scim.token"), do: {:ok, token}
  end

  def new_token(_, _), do: {:error, :not_allowed}

  @doc "Shuts the directory out; its users stay."
  def revoke_token(%Scope{kind: :tenant} = scope, %User{} = actor),
    do: save(scope, nil, actor, "scim.token_revoke")

  def revoke_token(_, _), do: {:error, :not_allowed}

  defp save(%Scope{tenant_id: tid} = scope, hash, actor, action) do
    change = fn ->
      with %SsoSettings{} = s <- Repo.get(SsoSettings, tid) || {:error, :no_sso},
           do: Ecto.Changeset.change(s, scim_token_hash: hash, scim_last_used_at: nil)
    end

    write = fn ->
      with %Ecto.Changeset{} = cs <- change.(), do: Changes.update(cs, actor, action)
    end

    # No single sign-on: nothing to reserve, and the write says so.
    new = fn -> with({:error, :no_sso} <- change.(), do: []) end
    Reservations.write(new, actor, fn -> Scope.run(scope, write) end)
  end

  @doc "The company's settings behind a directory's token: `{:ok, settings}`, `{:error, :suspended}` or `:error`."
  def authenticate("scim_" <> _ = token) do
    with %SsoSettings{} = s <- Repo.get_by(SsoSettings, scim_token_hash: hash(token)) || :error do
      if Suspension.suspended?(Repo.get!(Tenant, s.tenant_id)),
        do: {:error, :suspended},
        else: {:ok, touch(s)}
    end
  end

  def authenticate(_), do: :error

  defp touch(%{scim_last_used_at: last} = s) do
    now = DateTime.utc_now(:second)

    if is_nil(last) or DateTime.diff(now, last) >= 60,
      do:
        Repo.update_all(from(x in SsoSettings, where: x.tenant_id == ^s.tenant_id),
          set: [scim_last_used_at: now]
        )

    s
  end

  @doc """
  The users the directory sees: `{total, users}`, from `offset`. `filter`: nil, or `{:user_name |
  :external_id | :email | :id, value}`.
  """
  def list(%SsoSettings{} = s, filter, offset, limit) do
    query = s |> visible() |> filtered(filter)
    page = from(u in query, order_by: [u.inserted_at, u.id], offset: ^offset, limit: ^limit)
    run(s, fn -> {Repo.aggregate(query, :count), Repo.all(page)} end)
  end

  @doc "One of them, or `{:error, :not_found}`."
  def fetch(%SsoSettings{} = s, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {_, [user]} <- list(s, {:id, id}, 0, 1) do
      {:ok, user}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Makes the person's account, or takes over the one the company already has with their email.
  `attrs`: `:user_name`, `:email`, `:name`, `:external_id`, `:active`. `{:error, :taken}` when the
  user name or the email is someone else's, `:email_domain`, `:last_admin`, `:user_limit` (the plan's), `:directory_unavailable`
  (`QPBX.Core.Reservations`) or a changeset.
  """
  def create(%SsoSettings{} = s, attrs) do
    with :ok <- in_domains(s, attrs[:email]),
         do: place(s, Repo.get_by(User, email: attrs.email), attrs)
  end

  defp place(s, nil, attrs) do
    tenant = Repo.get!(Tenant, s.tenant_id)
    profile = %{email: attrs.email, name: attrs[:name] || attrs.email, locale: tenant.locale}

    checked = fn ->
      %User{tenant_id: tenant.id} |> User.changeset(profile) |> names(attrs) |> free_here()
    end

    Reservations.write(checked, @actor, fn ->
      Repo.transact(fn -> insert(s, tenant, profile, attrs) end)
    end)
    |> refused()
    |> taken()
    |> full()
  end

  defp place(%{tenant_id: tid} = s, %User{tenant_id: tid, scim_username: nil} = user, attrs),
    do: update(s, user, attrs)

  defp place(_, _, _), do: {:error, :taken}

  defp insert(s, tenant, profile, attrs) do
    with {:ok, user} <- Accounts.insert_user(tenant, profile, "tenant_user", @actor),
         do: update(s, user, attrs)
  end

  @doc "Changes what `attrs` names (as in `create/2`); `active: false` ends the person's sessions at once."
  def update(%SsoSettings{} = s, %User{} = user, attrs) do
    renamed = Map.has_key?(attrs, :email) and attrs.email != user.email

    with :ok <- if(renamed, do: in_domains(s, attrs.email), else: :ok),
         {:ok, user} <- profile(user, attrs) do
      active(s, user, attrs[:active])
    end
  end

  defp profile(user, attrs) do
    cs = user |> User.changeset(Map.take(attrs, [:email, :name])) |> names(attrs)
    update = fn -> Repo.transact(fn -> Changes.update(cs, @actor, "user.update") end) end

    if cs.changes == %{},
      do: {:ok, user},
      else: fn -> free_here(cs) end |> Reservations.write(@actor, update) |> refused() |> taken()
  end

  defp names(%{data: user} = cs, attrs) do
    email = user.email || Ecto.Changeset.get_field(cs, :email)

    cs
    |> Ecto.Changeset.cast(
      %{
        scim_username: attrs[:user_name] || user.scim_username || email,
        scim_external_id: Map.get(attrs, :external_id, user.scim_external_id)
      },
      [:scim_username, :scim_external_id]
    )
    |> Ecto.Changeset.validate_length(:scim_username, max: 320)
    |> Ecto.Changeset.validate_length(:scim_external_id, max: 500)
    |> Ecto.Changeset.unique_constraint(:scim_username,
      name: :users_tenant_id_scim_username_index
    )
  end

  # Before a reservation, what the index would refuse.
  defp free_here(cs),
    do: Ecto.Changeset.unsafe_validate_unique(cs, [:tenant_id, :scim_username], Repo)

  # The directory's refusal of an email (`QPBX.Core.Reservations`).
  defp refused({:error, %Ecto.Changeset{} = cs} = error) do
    case Reservations.refusal(cs) do
      :taken -> {:error, :taken}
      nil -> error
      _ -> {:error, :directory_unavailable}
    end
  end

  defp refused(result), do: result

  # A name in use is a conflict; anything else wrong stays a changeset.
  defp taken({:error, %Ecto.Changeset{errors: errors}} = error) do
    if Enum.any?(errors, fn {_, {_, opts}} ->
         opts[:constraint] == :unique or opts[:validation] == :unsafe_unique
       end),
       do: {:error, :taken},
       else: error
  end

  defp taken(ok), do: ok

  defp full({:error, %Ecto.Changeset{} = cs} = error),
    do: if(PlanLimit.reached?(cs), do: {:error, :user_limit}, else: error)

  defp full(result), do: result

  defp active(s, user, active) when is_boolean(active),
    do: Users.set_active(scope(s), user.id, active, @actor)

  defp active(_, user, _), do: {:ok, user}

  @doc "Removes the person's account and ends their sessions."
  def delete(%SsoSettings{} = s, %User{} = user), do: Users.delete(scope(s), user.id, @actor)

  defp in_domains(s, email) do
    domain = (email || "") |> String.split("@") |> List.last() |> String.downcase()
    if domain in s.email_domains, do: :ok, else: {:error, :email_domain}
  end

  defp visible(%{tenant_id: tid, email_domains: domains}) do
    from u in User,
      where:
        u.tenant_id == ^tid and
          fragment("lower(split_part(?::text, '@', 2)) = ANY(?)", u.email, ^domains)
  end

  defp filtered(query, nil), do: query
  defp filtered(query, {:id, id}), do: where(query, [u], u.id == ^id)
  defp filtered(query, {:email, email}), do: where(query, [u], u.email == ^email)
  defp filtered(query, {:external_id, id}), do: where(query, [u], u.scim_external_id == ^id)

  # An account made before the directory came is found by its email.
  defp filtered(query, {:user_name, name}),
    do:
      where(
        query,
        [u],
        fragment("coalesce(?, ?) = ?::citext", u.scim_username, u.email, type(^name, :string))
      )

  defp scope(s), do: %Scope{kind: :tenant, tenant_id: s.tenant_id}
  defp run(s, fun), do: Scope.run(scope(s), fun)
  defp hash(token), do: :crypto.hash(:sha256, token)
end
