defmodule QPBX.Core.DirectoryAccounts do
  @moduledoc """
  Platform admins and resellers' admins whose accounts are on the directory of the cells (#9, G-5), in a cell:
  a row with the directory's id and `from_directory`, without password or second factor, made when they
  enter with a pass (`QPBX.Directory.Passes`). Everything about the account is changed on the directory:
  here it is `{:error, :directory_account}`. The admins a reseller had here before it was handed up to the directory
  (`QPBX.Core.HandedUp`) have one account in both places: the one here keeps its password and second factor until the one
  there has both, and is a copy from then on (`finish/1`).
  """
  import Ecto.Query

  alias QPBX.Core.{
    Accounts,
    Audit,
    HandedUp,
    Passkey,
    Passkeys,
    PlatformAdmin,
    Reseller,
    ResellerAdmin
  }

  alias QPBX.Core.Sessions
  alias QPBX.Repo

  @kinds %{"platform_admin" => PlatformAdmin, "reseller_admin" => ResellerAdmin}

  @type listed :: %{
          id: String.t(),
          kind: String.t(),
          email: String.t(),
          row: String.t(),
          own: boolean(),
          copy: boolean()
        }

  @doc "`:ok` for an account of this installation's own, else `{:error, :directory_account}`."
  @spec own(struct()) :: :ok | {:error, :directory_account}
  def own(%{from_directory: true}), do: {:error, :directory_account}
  def own(_account), do: :ok

  @doc """
  The session of a person the directory vouched for (audited `account.login`): `{:ok, account, token, session}`.
  `:own_account`: the id is an account of this installation, which is never changed (but an admin of that very reseller,
  a copy, had it here before and enters as themselves); `:no_reseller`: it is not in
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
      nil ->
        {:error, :no_reseller}

      %{suspended_at: %DateTime{}} ->
        {:error, :suspended}

      # Removed here in between, one that came with this cell's hand-up is still one of those.
      %{moved: true} when person.handed_up ->
        put(%ResellerAdmin{reseller_id: id, handed_up: true}, person, [:reseller_id, :handed_up])

      _ ->
        put(%ResellerAdmin{reseller_id: id}, person, [:reseller_id])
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
      %ResellerAdmin{from_directory: false, handed_up: true, reseller_id: id} = own
      when id == account.reseller_id ->
        if Repo.exists?(from r in Reseller, where: r.id == ^id and r.from_directory),
          do: {:ok, own},
          else: {:error, :own_account}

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

  @doc "On the directory: the platform's and resellers' admins with these ids; `finished`: with a password and a second factor."
  @spec admins([String.t()]) :: [
          %{
            id: String.t(),
            kind: String.t(),
            email: String.t(),
            reseller_id: String.t() | nil,
            finished: boolean()
          }
        ]
  def admins(ids) do
    passkeys =
      from p in Passkey,
        where: p.platform_admin_id == parent_as(:a).id or p.reseller_admin_id == parent_as(:a).id

    for {kind, schema} <- @kinds,
        {a, finished} <-
          Repo.all(
            from a in schema,
              as: :a,
              where: a.id in ^ids,
              select:
                {a,
                 not is_nil(a.hashed_password) and
                   (not is_nil(a.totp_secret) or exists(passkeys))}
          ) do
      %{
        id: a.id,
        kind: kind,
        email: a.email,
        reseller_id: Map.get(a, :reseller_id),
        finished: finished
      }
    end
  end

  @doc """
  In a cell: the directory's accounts here, for its heartbeat to ask about; `own`: one from before its reseller was
  handed up, a `copy` by now or not; `row`: for `remove/1`.
  """
  @spec list() :: [listed()]
  def list do
    for {kind, schema} <- @kinds,
        {a, row} <-
          Repo.all(from a in theirs(schema), order_by: a.id, select: {a, fragment("xmin::text")}) do
      %{
        id: a.id,
        kind: kind,
        email: a.email,
        row: row,
        own: Map.get(a, :handed_up, false),
        copy: a.from_directory
      }
    end
  end

  defp theirs(ResellerAdmin) do
    from a in ResellerAdmin,
      where: a.from_directory or a.id in subquery(select(HandedUp.admins(), [a], a.id))
  end

  defp theirs(schema), do: from(a in schema, where: a.from_directory)

  @doc """
  Removes these of `list/0`, which the directory has no more, with their sessions (audited
  `directory.account_removed`). They are made again when they enter; their alert choices wait for that.
  """
  @spec remove([listed()]) :: :ok
  def remove(listed) do
    {:ok, sessions} = Repo.transaction(fn -> Enum.flat_map(listed, &remove_one/1) end)
    Sessions.announce(sessions)
  end

  defp remove_one(%{id: id} = listed) do
    case Repo.delete_all(from a in same(listed), where: a.id == ^id, select: a) do
      {1, [account]} ->
        Repo.insert!(
          Audit.entry({:system, "directory"}, "directory.account_removed", account, %{})
        )

        Sessions.delete_of(account)

      {0, _} ->
        []
    end
  end

  # Whoever entered since it was listed has another version of the row (Postgres's xmin), and stays; not an account from
  # before the hand-up, whose row changes with every sign-in here.
  defp same(%{kind: kind, copy: true, row: row}),
    do: from(a in theirs(@kinds[kind]), where: fragment("xmin::text") == ^row)

  defp same(%{kind: kind}), do: theirs(@kinds[kind])

  @doc """
  The directory has these `own` ones of `list/0` with a password and a second factor, under this `email`: they are copies from
  here on, without either and without the sessions begun with them (audited `directory.account_finished`). A copy already
  only gets its email.
  """
  @spec finish([%{id: String.t(), email: String.t()}]) :: :ok
  def finish(finished) do
    {:ok, sessions} =
      Repo.transaction(fn ->
        for %{id: id, email: email} <- finished,
            a <- Repo.all(from a in HandedUp.admins(), where: a.id == ^id, lock: "FOR UPDATE"),
            session <- finish(a, email),
            do: session
      end)

    Sessions.announce(sessions)
  end

  defp finish(%{from_directory: true} = copy, email) do
    copy |> Ecto.Changeset.change(email: email) |> Repo.update!()
    []
  end

  defp finish(own, email) do
    copy =
      own
      |> Ecto.Changeset.change(
        email: email,
        from_directory: true,
        hashed_password: nil,
        totp_secret: nil,
        totp_last_used_at: nil,
        recovery_codes: [],
        setup_link_counter: own.setup_link_counter + 1
      )
      |> Repo.update!()

    Passkeys.delete_all(copy)
    Repo.insert!(Audit.entry({:system, "directory"}, "directory.account_finished", copy, %{}))
    Sessions.delete_of(copy, :without_pass)
  end

  @doc """
  The cell is in that directory no more: its people's accounts and sessions here go, in the caller's transaction. Those
  this cell had before stay, its own again and without a password, unless another of its own has the email by now.
  """
  @spec leave() :: :ok
  def leave do
    Sessions.end_passes()
    Repo.delete_all(from a in PlatformAdmin, where: a.from_directory)
    Repo.delete_all(from a in ResellerAdmin, where: a.from_directory and not a.handed_up)

    for a <- Repo.all(from a in ResellerAdmin, where: a.from_directory, order_by: a.id) do
      same = from o in ResellerAdmin, where: o.email == ^a.email and not o.from_directory

      if Repo.exists?(same),
        do: Repo.delete!(a),
        else: a |> Ecto.Changeset.change(from_directory: false) |> Repo.update!()
    end

    :ok
  end
end
