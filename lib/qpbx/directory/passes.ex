defmodule QPBX.Directory.Passes do
  @moduledoc """
  How a platform admin or a reseller's admin, signed in on the directory with password and second factor,
  enters a cell: a pass of 30 seconds, used once, by that cell only. The cell learns who they are and never a
  secret; the session it starts lives as long as the one here (the cell's heartbeat asks).
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.UserSession
  alias QPBX.Directory.{Cell, Membership, Pass, Resellers}
  alias QPBX.Repo

  @seconds 30
  # Longer than any session lasts (`Core.PlatformLimits`, 12 hours).
  @kept 86_400
  @kinds ~w(platform_admin reseller_admin)
  @most 500
  # A person waits for it.
  @quick [receive_timeout: 5_000, request_timeout: 8_000]

  @type person :: %{
          pass: String.t(),
          kind: String.t(),
          id: String.t(),
          email: String.t(),
          name: String.t(),
          locale: String.t() | nil,
          reseller_id: String.t() | nil,
          terms_version: integer() | nil,
          handed_up: boolean(),
          page: String.t() | nil
        }

  ## On the directory

  @spec issue(String.t(), struct(), UserSession.t(), String.t() | nil) ::
          {:ok, String.t(), String.t()} | {:error, :not_found}
  def issue(name, account, session, page \\ nil)

  def issue(name, %{id: id} = account, %UserSession{account_id: id, account_type: kind} = s, page)
      when kind in @kinds do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    joined = from c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at)

    issue = fn ->
      cell = Repo.get_by(joined, name: name)
      if is_nil(cell) or not may_enter?(account, kind, cell), do: Repo.rollback(:not_found)

      pass =
        Repo.insert!(%Pass{
          cell_id: cell.id,
          token_hash: hash(token),
          account_type: kind,
          account_id: id,
          session_id: s.id,
          page: page,
          expires_at: DateTime.add(DateTime.utc_now(), @seconds)
        })

      details = %{address: cell.address, pass_id: pass.id, page: page}
      {:ok, _} = Core.audit(account, "directory.pass_issued", cell, details)
      cell.address
    end

    with {:ok, address} <- Repo.transaction(issue), do: {:ok, address, token}
  end

  @spec redeem(Cell.t(), term()) :: {:ok, person()} | {:error, :invalid_pass}
  def redeem(cell, token) when is_binary(token) do
    now = DateTime.utc_now()

    # One statement: of two uses at once the second finds it used.
    unused =
      from p in Pass,
        where: p.token_hash == ^hash(token) and p.cell_id == ^cell.id,
        where: is_nil(p.used_at) and p.expires_at > ^now,
        select: p

    with {1, [pass]} <- Repo.update_all(unused, set: [used_at: now]),
         {:ok, account, _} <- Core.fetch_session_by_id(pass.session_id, touch: false),
         true <- may_enter?(account, pass.account_type, cell) do
      {:ok,
       %{
         pass: pass.id,
         kind: pass.account_type,
         id: account.id,
         email: account.email,
         name: account.name,
         locale: account.locale,
         reseller_id: Map.get(account, :reseller_id),
         terms_version: Map.get(account, :terms_version),
         handed_up: Map.get(account, :handed_up, false),
         page: pass.page
       }}
    else
      _ -> {:error, :invalid_pass}
    end
  end

  def redeem(_cell, _token), do: {:error, :invalid_pass}

  defp may_enter?(%{reseller_id: id}, "reseller_admin", cell), do: Resellers.in_cell?(id, cell)
  defp may_enter?(_account, "platform_admin", _cell), do: true

  @doc """
  Which of a cell's sessions (`id`, the pass each began with; `used` in the last minute) are over here. Those in
  use keep the session here in use too. A pass of another cell is as unknown as any.
  """
  @spec ended(Cell.t(), term()) :: {:ok, [String.t()]} | {:error, :invalid_request}
  def ended(cell, sessions) when is_list(sessions) and length(sessions) <= @most do
    asked =
      for %{"id" => id, "used" => used} when is_boolean(used) <- sessions,
          {:ok, id} <- [Ecto.UUID.cast(id)],
          do: {id, used}

    if length(asked) == length(sessions) do
      begun = begun(cell, asked)
      {:ok, for({id, used} <- asked, not live?(begun[id], used), do: id)}
    else
      {:error, :invalid_request}
    end
  end

  def ended(_cell, _sessions), do: {:error, :invalid_request}

  defp begun(cell, asked) do
    ids = Enum.map(asked, &elem(&1, 0))

    Map.new(
      Repo.all(
        from p in Pass,
          where: p.cell_id == ^cell.id and p.id in ^ids and not is_nil(p.used_at),
          select: {p.id, p.session_id}
      )
    )
  end

  @doc """
  Which of the accounts a cell has from here (`id`, `kind`, `email`) it should have no more: removed, under
  another email, or of a reseller that may not be in that cell. One of its `own` that was handed up may change its email there,
  and is gone for its reseller only when an admin took that out of the cell: one that was removed and is back has none.
  None while that is awaited: this directory was restored to before it, and never had them.
  """
  @spec gone(Cell.t(), term()) :: {:ok, [String.t()]} | {:error, :invalid_request}
  def gone(cell, accounts) do
    with {:ok, asked} <- read(accounts) do
      {:ok, if(cell.hand_up == "awaited", do: [], else: gone_of(cell, asked))}
    end
  end

  defp gone_of(cell, asked) do
    resellers = Resellers.of_cell(cell)
    there = Map.new(Core.admins(Enum.map(asked, & &1.id)), &{{&1.id, &1.kind}, &1})

    for a <- asked, not there?(a, there[{a.id, a.kind}], cell, resellers), do: a.id
  end

  defp there?(_account, nil, _cell, _resellers), do: false

  defp there?(%{own: true}, %{reseller_id: id}, cell, _resellers),
    do: id not in cell.resellers_out

  defp there?(account, admin, _cell, resellers) do
    (admin.kind == "platform_admin" or admin.reseller_id in resellers) and
      account.email == String.downcase(admin.email)
  end

  @doc "Which of its `own` that were handed up have a password and a second factor here by now, with their email: the cell's go."
  @spec finished(Cell.t(), term()) ::
          {:ok, [%{id: String.t(), email: String.t()}]} | {:error, :invalid_request}
  def finished(cell, accounts) do
    with {:ok, asked} <- read(accounts) do
      ids = for %{own: true, id: id} <- asked, do: id
      resellers = if ids != [], do: Resellers.of_cell(cell)

      {:ok,
       for(
         a <- if(resellers, do: Core.admins(ids), else: []),
         a.finished and a.reseller_id in resellers,
         do: Map.take(a, [:id, :email])
       )}
    end
  end

  defp read(accounts) when is_list(accounts) and length(accounts) <= @most do
    asked =
      for %{"id" => id, "kind" => kind, "email" => email} = account when kind in @kinds <-
            accounts,
          is_binary(email) and byte_size(email) <= 1_000,
          {:ok, id} <- [Ecto.UUID.cast(id)],
          do: %{id: id, kind: kind, email: String.downcase(email), own: account["own"] == true}

    if length(asked) == length(accounts), do: {:ok, asked}, else: {:error, :invalid_request}
  end

  defp read(_accounts), do: {:error, :invalid_request}

  defp live?(nil, _used), do: false

  defp live?(session, used),
    do: match?({:ok, _, _}, Core.fetch_session_by_id(session, touch: used))

  @doc "Deletes the passes no session can come from any more: `QPBX.Directory.Passes.Prune`, nightly."
  @spec prune() :: non_neg_integer()
  def prune do
    old = DateTime.add(DateTime.utc_now(), -@kept)
    {n, _} = Repo.delete_all(from p in Pass, where: p.expires_at < ^old)
    n
  end

  ## In a cell

  @doc "Asks the directory whose pass this is; it is used up."
  @spec take(term()) :: {:ok, person()} | {:error, :invalid_pass | :unavailable}
  def take(token) do
    with true <- is_binary(token) and token =~ ~r/\A[\w-]{43}\z/,
         {:ok, reply} <- Membership.ask("/directory/pass", %{token: token}, @quick) do
      person(reply)
    else
      {:error, text} when is_binary(text) -> {:error, :unavailable}
      _ -> {:error, :invalid_pass}
    end
  end

  defp person(%{"kind" => kind, "email" => email, "name" => name} = reply)
       when kind in @kinds and is_binary(email) and is_binary(name) do
    with {:ok, pass} <- Ecto.UUID.cast(reply["pass"]),
         {:ok, id} <- Ecto.UUID.cast(reply["id"]),
         {:ok, reseller} <- reseller(kind, reply["reseller_id"]) do
      person = %{pass: pass, kind: kind, id: id, email: email, name: name}
      more = %{locale: reply["locale"], reseller_id: reseller, page: reply["page"]}
      more = Map.put(more, :handed_up, reply["handed_up"] == true)
      {:ok, person |> Map.merge(more) |> Map.put(:terms_version, reply["terms_version"])}
    else
      :error -> {:error, :unavailable}
    end
  end

  defp person(_), do: {:error, :unavailable}

  defp reseller("reseller_admin", id), do: Ecto.UUID.cast(id)
  defp reseller(_, _), do: {:ok, nil}

  @doc "Starts the person's session here (`Core.enter/2`)."
  @spec enter(person(), map()) ::
          {:ok, struct(), String.t(), UserSession.t()}
          | {:error, :invalid_pass | :own_account | :no_reseller | :suspended}
  def enter(person, meta) do
    entered =
      Repo.transaction(fn ->
        # A cell that leaves removes these accounts: after this one, or this finds no membership.
        with %Membership{} <- Repo.one(from m in Membership, lock: "FOR SHARE"),
             {:ok, account, token, session} <- Core.enter(person, meta) do
          {account, token, session}
        else
          nil -> Repo.rollback(:invalid_pass)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:ok, {account, token, session}} <- entered, do: {:ok, account, token, session}
  end

  @doc "What the heartbeats ask about, sessions and accounts, in lists the directory takes; at least one pair."
  @spec asked() :: [{[map()], [map()]}]
  def asked do
    sessions = Enum.chunk_every(Core.pass_sessions(), @most)
    accounts = Enum.chunk_every(Core.directory_accounts(), @most)
    last = max(max(length(sessions), length(accounts)), 1) - 1
    for n <- 0..last, do: {Enum.at(sessions, n, []), Enum.at(accounts, n, [])}
  end

  @doc "Ends the sessions the directory says are over, of those it was asked about."
  @spec over([map()], term()) :: :ok
  def over(asked, ended) when is_list(ended) do
    Core.end_pass_sessions(for %{id: id} <- asked, id in ended, do: id)
    :ok
  end

  # A directory of an older release.
  def over(_asked, _), do: :ok

  @doc "Removes the accounts the directory says are gone; none unless its answer is only of those it was asked about."
  @spec removed([map()], term()) :: :ok
  def removed(asked, gone) when is_list(gone) do
    if gone -- Enum.map(asked, & &1.id) == [],
      do: Core.remove_directory_accounts(Enum.filter(asked, &(&1.id in gone)))

    :ok
  end

  # A directory of an older release.
  def removed(_asked, _), do: :ok

  @doc "The accounts from before the hand-up that are finished on the directory are copies from here on, under the email they have there."
  @spec settled([map()], term()) :: :ok
  def settled(asked, finished) when is_list(finished) do
    emails = for %{"id" => id, "email" => "" <> email} <- finished, into: %{}, do: {id, email}

    changed =
      for %{own: true, id: id} = a when is_map_key(emails, id) <- asked,
          not a.copy or a.email != emails[id],
          do: %{id: id, email: emails[id]}

    if changed == [], do: :ok, else: Core.finish_directory_accounts(changed)
  end

  # A directory of an older release.
  def settled(_asked, _), do: :ok

  defp hash(token), do: :crypto.hash(:sha256, token)
end
