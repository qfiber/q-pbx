defmodule QPBX.Core.DirectoryAccounts do
  @moduledoc """
  Platform admins and resellers' admins whose accounts are on the directory of the cells (#9, G-5), in a cell:
  a row with the directory's id and `from_directory`, without password or second factor, made when they
  enter with a pass (`QPBX.Directory.Passes`). Everything about the account is changed on the directory:
  here it is `{:error, :directory_account}`.
  """
  import Ecto.Query
  alias QPBX.Core.{Accounts, Audit, PlatformAdmin, Reseller, ResellerAdmin, Sessions}
  alias QPBX.Repo

  @kinds %{"platform_admin" => PlatformAdmin, "reseller_admin" => ResellerAdmin}

  @doc "`:ok` for an account of this installation's own, else `{:error, :directory_account}`."
  @spec own(struct()) :: :ok | {:error, :directory_account}
  def own(%{from_directory: true}), do: {:error, :directory_account}
  def own(_account), do: :ok

  @doc """
  The session of a person the directory vouched for (audited `account.login`): `{:ok, account, token, session}`.
  `:own_account`: the id is an account of this installation, which is never changed; `:no_reseller`: it is not in
  this cell; `:suspended`: it is, here. An email that one of the cell's own admins has changes nothing: they
  stay two accounts.
  """
  @spec enter(map(), map()) ::
          {:ok, struct(), String.t(), struct()}
          | {:error, :own_account | :no_reseller | :suspended}
  def enter(person, meta) do
    entered =
      Repo.transaction(fn ->
        case put(person) do
          {:ok, account} ->
            {token, session} =
              Sessions.create(account, Map.put(meta, :directory_pass, person.pass))

            details = Map.merge(meta, %{method: "directory", pass_id: person.pass})
            Repo.insert!(Audit.entry(account, "account.login", account, details))
            {account, token, session}

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)

    with {:ok, {account, token, session}} <- entered, do: {:ok, account, token, session}
  end

  # The current terms, accepted on the directory, are accepted here; when is in the directory's audit log.
  defp put(%{kind: "platform_admin"} = person) do
    admin = %PlatformAdmin{terms_version: person[:terms_version]}

    if Accounts.terms_accepted?(admin),
      do: put(admin, person, [:terms_version]),
      else: put(%PlatformAdmin{}, person, [])
  end

  defp put(%{kind: "reseller_admin", reseller_id: id} = person) do
    case Repo.get(Reseller, id) do
      nil -> {:error, :no_reseller}
      %{suspended_at: %DateTime{}} -> {:error, :suspended}
      _ -> put(%ResellerAdmin{reseller_id: id}, person, [:reseller_id])
    end
  end

  defp put(%schema{} = account, person, more) do
    locale = if person.locale in QPBX.Core.locales(), do: person.locale, else: "en"

    account =
      struct(account, %{
        id: person.id,
        email: person.email,
        name: person.name,
        locale: locale,
        from_directory: true
      })

    case Repo.get(schema, person.id) do
      %{from_directory: false} ->
        {:error, :own_account}

      _ ->
        Repo.insert(account,
          on_conflict: {:replace, [:email, :name, :locale, :updated_at | more]},
          conflict_target: :id,
          returning: true
        )
    end
  end

  @doc "On the directory: the platform's and resellers' admins with these ids."
  @spec admins([String.t()]) :: [
          %{id: String.t(), kind: String.t(), email: String.t(), reseller_id: String.t() | nil}
        ]
  def admins(ids) do
    platform = from a in PlatformAdmin, where: a.id in ^ids, select: map(a, [:id, :email])
    resellers = from a in ResellerAdmin, where: a.id in ^ids

    for(a <- Repo.all(platform), do: Map.merge(a, %{kind: "platform_admin", reseller_id: nil})) ++
      for a <- Repo.all(select(resellers, [a], map(a, [:id, :email, :reseller_id]))),
          do: Map.put(a, :kind, "reseller_admin")
  end

  @doc "In a cell: the directory's accounts here, for its heartbeat to ask about; `row`: for `remove/1`."
  @spec list() :: [%{id: String.t(), kind: String.t(), email: String.t(), row: String.t()}]
  def list do
    for {kind, schema} <- @kinds,
        a <-
          Repo.all(
            from a in schema,
              where: a.from_directory,
              order_by: a.id,
              select: %{id: a.id, email: a.email, row: fragment("xmin::text")}
          ),
        do: Map.put(a, :kind, kind)
  end

  @doc """
  Removes these of `list/0`, which the directory has no more, with their sessions (audited
  `directory.account_removed`). They are made again when they enter; their alert choices wait for that.
  """
  @spec remove([map()]) :: :ok
  def remove(listed) do
    {:ok, sessions} = Repo.transaction(fn -> Enum.flat_map(listed, &remove_one/1) end)
    Sessions.announce(sessions)
  end

  defp remove_one(%{kind: kind, id: id, row: row}) do
    # Whoever entered since it was listed has another version of the row (Postgres's xmin), and stays.
    same =
      from a in @kinds[kind],
        where: a.id == ^id and a.from_directory and fragment("xmin::text") == ^row,
        select: a

    case Repo.delete_all(same) do
      {1, [account]} ->
        Repo.insert!(
          Audit.entry({:system, "directory"}, "directory.account_removed", account, %{})
        )

        Sessions.delete_of(account)

      {0, _} ->
        []
    end
  end

  @doc "The cell is in that directory no more: its people's accounts and sessions here go, in the caller's transaction."
  @spec leave() :: :ok
  def leave do
    Sessions.end_passes()

    for schema <- [PlatformAdmin, ResellerAdmin],
        do: Repo.delete_all(from a in schema, where: a.from_directory)

    :ok
  end
end
