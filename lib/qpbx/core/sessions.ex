defmodule QPBX.Core.Sessions do
  @moduledoc """
  Server-side sessions: checked on every request, ended after `idle_timeout/0` without
  activity or `session_hours` after login (`QPBX.Core.PlatformLimits`), and revocable at once. Revocations publish
  `QPBX.Events.SessionsRevoked` so live pages disconnect immediately.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, PlatformAdmin, PlatformLimits, ResellerAdmin, User, UserSession}
  alias QPBX.Events
  alias QPBX.Events.SessionsRevoked
  alias QPBX.Repo

  # Write "last seen" at most this often; every request is still checked.
  @touch_every 30

  @doc """
  Idle timeout in seconds: the platform's limit (15 minutes at most), or the installation's
  (`qpbx_session_idle_timeout`) when that is shorter.
  """
  def idle_timeout do
    limit = PlatformLimits.get().session_idle_minutes * 60
    min(Application.get_env(:qpbx, :session_idle_timeout, limit), limit)
  end

  # A cell's heartbeat asks its directory once a minute; "last seen" is up to @touch_every behind.
  @in_use 60 + @touch_every

  @doc """
  Starts a session. Returns `{token, session}`; the token goes in the cookie only. `meta`: `ip`, `user_agent`
  and, for one begun with a directory's pass, `directory_pass`, its id.
  """
  def create(account, meta \\ %{}) do
    token = :crypto.strong_rand_bytes(32)
    now = now()

    session =
      Repo.insert!(%UserSession{
        token_hash: hash(token),
        account_type: type(account),
        account_id: account.id,
        tenant_id: Map.get(account, :tenant_id),
        ip: meta[:ip],
        user_agent: meta[:user_agent] && String.slice(meta[:user_agent], 0, 255),
        directory_pass_id: meta[:directory_pass],
        last_seen_at: now,
        expires_at: DateTime.add(now, PlatformLimits.get().session_hours * 3600)
      })

    note_ip(account, meta[:ip])
    {Base.url_encode64(token, padding: false), session}
  end

  # A login from an address this account has not used lately is a security alert (not on
  # the very first login). The last 10 addresses are kept.
  defp note_ip(_account, nil), do: :ok

  defp note_ip(%{login_ips: known} = account, ip) do
    if known != [] and ip not in known do
      Events.publish(%QPBX.Events.LoginAlert{
        kind: "new_ip",
        account_type: type(account),
        account_id: account.id,
        tenant_id: Map.get(account, :tenant_id),
        ip: ip,
        at: DateTime.utc_now()
      })
    end

    ips = Enum.take([ip | List.delete(known, ip)], 10)

    Repo.update_all(from(a in account.__struct__, where: a.id == ^account.id),
      set: [login_ips: ips]
    )

    :ok
  end

  defp note_ip(_account, _ip), do: :ok

  @doc """
  Checks a token: returns `{:ok, account, session}` while the session is live, and records
  activity (pass `touch: false` for checks that are not user activity). Ends a session that
  ran out.
  """
  def fetch(token, opts \\ [])

  def fetch(token, opts) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, raw} -> UserSession |> Repo.get_by(token_hash: hash(raw)) |> checked(opts)
      :error -> :error
    end
  end

  def fetch(_, _), do: :error

  @doc "The same for a session known by its id: one a directory's cell asks about."
  def fetch_by_id(id, opts), do: UserSession |> Repo.get(id) |> checked(opts)

  defp checked(session, opts) do
    with %UserSession{} = s <- session,
         :ok <- live?(s),
         %{} = account <- load(s),
         false <- suspended?(account) do
      {:ok, account, maybe_touch(s, Keyword.get(opts, :touch, true))}
    else
      {:expired, s} ->
        delete_and_publish(from(x in UserSession, where: x.id == ^s.id))
        :error

      _ ->
        :error
    end
  end

  defp live?(s) do
    now = now()
    idle = DateTime.diff(now, s.last_seen_at)

    if idle <= idle_timeout() and DateTime.compare(now, s.expires_at) == :lt,
      do: :ok,
      else: {:expired, s}
  end

  defp maybe_touch(s, false), do: s

  defp maybe_touch(s, true) do
    if DateTime.diff(now(), s.last_seen_at) >= @touch_every do
      now = now()
      Repo.update_all(from(x in UserSession, where: x.id == ^s.id), set: [last_seen_at: now])
      %{s | last_seen_at: now}
    else
      s
    end
  end

  def list(account) do
    Repo.all(
      from s in UserSession,
        where: s.account_type == ^type(account) and s.account_id == ^account.id,
        order_by: [desc: s.last_seen_at]
    )
  end

  @doc "Ends one session of `account` (its own sessions only)."
  def revoke(account, session_id, actor) do
    query =
      from s in UserSession,
        where:
          s.id == ^session_id and s.account_type == ^type(account) and s.account_id == ^account.id

    audited(actor, "session.revoke", account, query)
  end

  @doc "Ends every session of `account`, optionally keeping one (\"sign out everywhere else\")."
  def revoke_all(account, actor, opts \\ []) do
    query =
      from s in UserSession,
        where: s.account_type == ^type(account) and s.account_id == ^account.id

    query =
      case Keyword.get(opts, :except) do
        nil -> query
        keep -> from s in query, where: s.id != ^keep
      end

    audited(actor, "session.revoke_all", account, query)
  end

  @doc """
  Ends every session of the accounts a query selects (their ids; `kind` `:user` or
  `:reseller_admin`), without an audit line each.
  """
  def end_all(kind, ids) do
    type = to_string(kind)

    delete_and_publish(
      from s in UserSession, where: s.account_type == ^type and s.account_id in subquery(ids)
    )
  end

  @doc "Deletes every session of `account` in the caller's transaction: their ids, for `announce/1` after it."
  def delete_of(account), do: account |> of() |> delete_and_return()

  @doc "The same but for those begun with a directory's pass."
  def delete_of(account, :without_pass),
    do: account |> of() |> where([s], is_nil(s.directory_pass_id)) |> delete_and_return()

  defp of(account) do
    from s in UserSession,
      where: s.account_type == ^type(account) and s.account_id == ^account.id
  end

  @doc "Tells the live pages of these deleted sessions."
  @spec announce([String.t()]) :: :ok
  def announce(ids) do
    publish(ids)
    :ok
  end

  @doc "The sessions begun with a directory's pass: its `id` and whether it was `used` since the last heartbeat."
  @spec passes() :: [%{id: String.t(), used: boolean()}]
  def passes do
    since = DateTime.add(now(), -@in_use)

    Repo.all(
      from s in UserSession,
        where: not is_nil(s.directory_pass_id),
        select: %{id: s.directory_pass_id, used: s.last_seen_at >= ^since}
    )
  end

  @doc "Ends the sessions begun with these passes, or with any."
  def end_passes,
    do: delete_and_publish(from s in UserSession, where: not is_nil(s.directory_pass_id))

  def end_passes(ids),
    do: delete_and_publish(from s in UserSession, where: s.directory_pass_id in ^ids)

  @doc "Ends the session behind a token (log out)."
  def delete_by_token(token) do
    with {:ok, raw} <- Base.url_decode64(token, padding: false) do
      delete_and_publish(from(s in UserSession, where: s.token_hash == ^hash(raw)))
    end

    :ok
  end

  @doc "Ends every idle or expired session; run by `QPBX.Core.SessionSweeper`."
  def sweep do
    now = now()
    idle_cutoff = DateTime.add(now, -idle_timeout())

    delete_and_publish(
      from(s in UserSession, where: s.last_seen_at < ^idle_cutoff or s.expires_at <= ^now)
    )
  end

  defp audited(actor, action, account, query) do
    {:ok, ids} =
      Repo.transaction(fn ->
        ids = delete_and_return(query)

        # Automatic revocations that ended nothing (e.g. first password) are not worth a log line.
        if ids != [] or not match?({:system, _}, actor),
          do:
            {:ok, _} = Repo.insert(Audit.entry(actor, action, account, %{sessions: length(ids)}))

        ids
      end)

    publish(ids)
    {:ok, length(ids)}
  end

  defp delete_and_publish(query), do: query |> delete_and_return() |> publish() |> length()

  defp delete_and_return(query) do
    {_, rows} = Repo.delete_all(select(query, [s], s.id))
    rows
  end

  defp publish([]), do: []

  defp publish(ids) do
    Events.publish(%SessionsRevoked{session_ids: ids, at: DateTime.utc_now()})
    ids
  end

  defp load(%UserSession{account_type: "platform_admin", account_id: id}),
    do: Repo.get(PlatformAdmin, id)

  defp load(%UserSession{account_type: "reseller_admin", account_id: id}),
    do: ResellerAdmin |> Repo.get(id) |> Repo.preload(:reseller)

  defp load(%UserSession{account_type: "user", account_id: id}),
    do: User |> Repo.get(id) |> Repo.preload([:user_role, :tenant])

  defp suspended?(%User{disabled_at: at}) when at != nil, do: true
  defp suspended?(%User{tenant: t}), do: QPBX.Core.Suspension.suspended?(t)
  defp suspended?(%ResellerAdmin{reseller: r}), do: r.suspended_at != nil
  defp suspended?(_), do: false

  defp type(%PlatformAdmin{}), do: "platform_admin"
  defp type(%ResellerAdmin{}), do: "reseller_admin"
  defp type(%User{}), do: "user"
  defp hash(raw), do: :crypto.hash(:sha256, raw)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
