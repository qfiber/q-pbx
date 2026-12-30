defmodule QPBX.Core.LoginGuard do
  @moduledoc """
  Failed-login limits per client IP (an IPv6 client counts by its /64, which one client
  usually holds whole): 5 failures block the IP for 1 hour; 5 more after that block it for 24
  hours (the platform's limits, `QPBX.Core.PlatformLimits`). Strikes are forgotten after 24 hours
  without a failure, or the longer block's length. Passwords are never locked
  per account: every 5th failure on one account writes an audit entry and raises a brute-force
  alert (`LoginAlert`), as does a blocked IP. The 2FA step is limited per account: 10 wrong
  codes refuse it for 15 minutes (`totp_check/1`). Counters live in the database, so they hold
  across restarts and across servers.
  """
  import Ecto.Query
  require Logger
  alias QPBX.Core.{Audit, IP, PlatformLimits}
  alias QPBX.Repo

  @forget_hours 24
  @totp_limit 10
  @totp_block 15 * 60

  defmodule Failure do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:key, :string, autogenerate: false}
    schema "login_failures" do
      field :failures, :integer, default: 0
      field :strikes, :integer, default: 0
      field :blocked_until, :utc_datetime
      field :last_failure_at, :utc_datetime
    end
  end

  @doc "`:ok`, or `{:blocked, until}` while the IP is blocked."
  def check(ip) do
    case Repo.get(Failure, ip_key(ip)) do
      %Failure{blocked_until: %DateTime{} = until} = f ->
        if future?(until), do: {:blocked, f.blocked_until}, else: :ok

      _ ->
        :ok
    end
  end

  @doc """
  Records a failure from `ip` (and for `account`, if known; `kind` `:totp` for a wrong 2FA
  code). Returns `:ok` or `{:blocked, until}`. With `count_ip?` false (an address exempt from
  the limits) only the account's counts move: its wrong 2FA codes are limited from anywhere.
  """
  def failure(ip, account \\ nil, kind \\ :password, count_ip? \\ true) do
    if account, do: count_account(account)
    if account && kind == :totp, do: count_totp(account, ip)

    if count_ip? do
      {:ok, result} = Repo.transaction(fn -> record(ip_key(ip), now()) end)
      result
    else
      :ok
    end
  end

  defp record(key, now) do
    f =
      Repo.one(from(x in Failure, where: x.key == ^key, lock: "FOR UPDATE")) || %Failure{key: key}

    limits = PlatformLimits.get()
    f = forget_if_quiet(f, now, limits)
    f = maybe_block(%{f | failures: f.failures + 1, last_failure_at: now}, now, limits)
    Repo.insert!(f, on_conflict: :replace_all, conflict_target: :key)
    if f.blocked_until && future?(f.blocked_until), do: {:blocked, f.blocked_until}, else: :ok
  end

  # A long quiet period wipes earlier strikes.
  defp forget_if_quiet(%Failure{last_failure_at: %DateTime{} = last} = f, now, limits) do
    if DateTime.diff(now, last) > forget_after(limits),
      do: %{f | strikes: 0, failures: 0},
      else: f
  end

  defp forget_if_quiet(f, _now, _limits), do: f

  defp forget_after(limits), do: max(@forget_hours, limits.login_next_block_hours) * 3600

  defp maybe_block(%Failure{failures: n} = f, now, %{login_failures: limit} = limits)
       when n >= limit do
    strikes = f.strikes + 1
    hours = if strikes == 1, do: limits.login_block_hours, else: limits.login_next_block_hours
    Logger.warning("login: blocking #{f.key} for #{hours} h after #{n} failures")

    "ip:" <> ip = f.key
    until = DateTime.add(now, hours * 3600)
    alert("ip_blocked", ip, nil, "#{hours} h", until)

    %{f | failures: 0, strikes: strikes, blocked_until: until}
  end

  defp maybe_block(f, _now, _limits), do: f

  @doc """
  A successful login from `ip`: its failure count starts over (strikes stay until they expire);
  with `account` (after its 2FA step), so does the account's count of wrong codes.
  """
  def success(ip, account \\ nil) do
    Repo.update_all(from(x in Failure, where: x.key == ^ip_key(ip)), set: [failures: 0])
    if account, do: Repo.delete_all(from(x in Failure, where: x.key == ^totp_key(account)))
    :ok
  end

  @doc "Lifts the sign-in block of `ip` (an address, or an IPv6 /64 it is in) and forgets its failures."
  def unblock(ip) do
    {n, _} = Repo.delete_all(from(x in Failure, where: x.key == ^ip_key(ip)))
    if n > 0, do: :ok, else: {:error, :not_found}
  end

  @doc "`:ok`, or `{:blocked, until}` while the account's 2FA step is refused (too many wrong codes)."
  def totp_check(account) do
    case Repo.get(Failure, totp_key(account)) do
      %Failure{blocked_until: %DateTime{} = until} ->
        if future?(until), do: {:blocked, until}, else: :ok

      _ ->
        :ok
    end
  end

  defp count_totp(account, ip) do
    alert("failed_2fa", ip, account)
    key = totp_key(account)

    {:ok, _} =
      Repo.transaction(fn ->
        f =
          Repo.one(from(x in Failure, where: x.key == ^key, lock: "FOR UPDATE")) ||
            %Failure{key: key}

        f = %{f | failures: f.failures + 1, last_failure_at: now()}

        f =
          if f.failures >= @totp_limit,
            do: %{f | failures: 0, blocked_until: DateTime.add(now(), @totp_block)},
            else: f

        Repo.insert!(f, on_conflict: :replace_all, conflict_target: :key)
      end)
  end

  @doc "Removes counters with no failure for twice as long as strikes are kept, and no active block."
  def sweep do
    cutoff = DateTime.add(now(), -2 * forget_after(PlatformLimits.get()))
    now = now()

    Repo.delete_all(
      from x in Failure,
        where: x.last_failure_at < ^cutoff and (is_nil(x.blocked_until) or x.blocked_until < ^now)
    )
  end

  defp count_account(account) do
    key = "account:" <> account_ref(account)
    now = now()

    {_, [f]} =
      Repo.insert_all(Failure, [%{key: key, failures: 1, strikes: 0, last_failure_at: now}],
        on_conflict: [inc: [failures: 1], set: [last_failure_at: now]],
        conflict_target: :key,
        returning: [:failures]
      )

    if rem(f.failures, PlatformLimits.get().login_failures) == 0 do
      Logger.warning("login: #{f.failures} failed attempts on #{key}")

      {:ok, _} =
        Repo.insert(
          Audit.entry({:system, "login-guard"}, "account.login_failures_alert", account, %{
            failures: f.failures
          })
        )

      alert("account_failures", nil, account, "#{f.failures} failed logins")
    end
  end

  defp account_type(%QPBX.Core.PlatformAdmin{}), do: "platform_admin"
  defp account_type(%QPBX.Core.ResellerAdmin{}), do: "reseller_admin"
  defp account_type(_), do: "user"

  defp alert(kind, ip, account, detail \\ nil, until \\ nil) do
    QPBX.Events.publish(%QPBX.Events.LoginAlert{
      kind: kind,
      ip: IP.to_string(ip),
      account_type: account && account_type(account),
      account_id: account && account.id,
      tenant_id: account && Map.get(account, :tenant_id),
      detail: detail,
      until: until,
      at: DateTime.utc_now()
    })
  end

  defp account_ref(account),
    do: "#{account.__struct__ |> Module.split() |> List.last()}:#{account.id}"

  defp totp_key(account), do: "totp:" <> account_ref(account)

  # IPv4 by address (an IPv4-mapped IPv6 address as its IPv4 one), IPv6 by its /64.
  defp ip_key({0, 0, 0, 0, 0, 0xFFFF, ab, cd}),
    do: ip_key({div(ab, 256), rem(ab, 256), div(cd, 256), rem(cd, 256)})

  defp ip_key(ip) when tuple_size(ip) == 8 do
    {:ok, net, _, _} = IP.parse_cidr(IP.to_string(ip) <> "/64")
    "ip:" <> net
  end

  defp ip_key(ip) when is_tuple(ip), do: "ip:" <> IP.to_string(ip)

  defp ip_key(ip) when is_binary(ip) do
    case IP.parse(ip) do
      {:ok, tuple} -> ip_key(tuple)
      :error -> "ip:" <> ip
    end
  end

  defp future?(at), do: DateTime.compare(at, DateTime.utc_now()) == :gt
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
