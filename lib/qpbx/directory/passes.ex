defmodule QPBX.Directory.Passes do
  @moduledoc """
  How a platform admin or a reseller's admin, signed in on the directory with password and second factor,
  enters a cell: a pass of 30 seconds, used once, by that cell only. The cell learns who they are and never a
  secret; the session it starts lives as long as the one here (the cell's heartbeat asks).
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.UserSession
  alias QPBX.Directory.{Cell, Membership, Pass}
  alias QPBX.Repo

  @seconds 30
  # Longer than any session lasts (`Core.PlatformLimits`, 12 hours).
  @kept 86_400
  @kinds ~w(platform_admin reseller_admin)
  @most_sessions 500
  # A person waits for it.
  @quick [receive_timeout: 5_000, request_timeout: 8_000]

  @type person :: %{
          pass: String.t(),
          kind: String.t(),
          id: String.t(),
          email: String.t(),
          name: String.t(),
          locale: String.t() | nil,
          reseller_id: String.t() | nil
        }

  ## On the directory

  @spec issue(String.t(), struct(), UserSession.t()) ::
          {:ok, String.t(), String.t()} | {:error, :not_found}
  def issue(name, %{id: id} = account, %UserSession{account_id: id, account_type: kind} = session)
      when kind in @kinds do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    joined = from c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at)

    issue = fn ->
      cell = Repo.get_by(joined, name: name) || Repo.rollback(:not_found)

      pass =
        Repo.insert!(%Pass{
          cell_id: cell.id,
          token_hash: hash(token),
          account_type: kind,
          account_id: id,
          session_id: session.id,
          expires_at: DateTime.add(DateTime.utc_now(), @seconds)
        })

      details = %{address: cell.address, pass_id: pass.id}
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
         {:ok, account, _} <- Core.fetch_session_by_id(pass.session_id, touch: false) do
      {:ok,
       %{
         pass: pass.id,
         kind: pass.account_type,
         id: account.id,
         email: account.email,
         name: account.name,
         locale: account.locale,
         reseller_id: Map.get(account, :reseller_id)
       }}
    else
      _ -> {:error, :invalid_pass}
    end
  end

  def redeem(_cell, _token), do: {:error, :invalid_pass}

  @doc """
  Which of a cell's sessions (`id`, the pass each began with; `used` in the last minute) are over here. Those in
  use keep the session here in use too. A pass of another cell is as unknown as any.
  """
  @spec ended(Cell.t(), term()) :: {:ok, [String.t()]} | {:error, :invalid_request}
  def ended(cell, sessions) when is_list(sessions) and length(sessions) <= @most_sessions do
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
      {:ok, Map.merge(person, %{locale: reply["locale"], reseller_id: reseller})}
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

  @doc "What the heartbeats ask about, in lists the directory takes; at least one, maybe empty."
  @spec asked() :: [[map()]]
  def asked do
    case Enum.chunk_every(Core.pass_sessions(), @most_sessions) do
      [] -> [[]]
      lists -> lists
    end
  end

  @doc "Ends the sessions the directory says are over, of those it was asked about."
  @spec over([map()], term()) :: :ok
  def over(asked, ended) when is_list(ended) do
    Core.end_pass_sessions(for %{id: id} <- asked, id in ended, do: id)
    :ok
  end

  # A directory of an older release.
  def over(_asked, _), do: :ok

  defp hash(token), do: :crypto.hash(:sha256, token)
end
