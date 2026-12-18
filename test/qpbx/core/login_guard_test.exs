defmodule QPBX.Core.LoginGuardTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core.LoginGuard
  alias QPBX.Core.LoginGuard.Failure

  # Both parts from one number: two calls never give the same address (until 62,500).
  defp ip do
    n = System.unique_integer([:positive])
    {10, 9, rem(div(n, 250), 250), rem(n, 250)}
  end

  defp key(ip), do: "ip:" <> to_string(:inet.ntoa(ip))
  defp fail(ip, n), do: Enum.map(1..n, fn _ -> LoginGuard.failure(ip) end) |> List.last()

  defp hours_until(%DateTime{} = t),
    do: Float.round(DateTime.diff(t, DateTime.utc_now()) / 3600, 1)

  defp expire_block(ip) do
    f = Repo.get!(Failure, key(ip))

    Repo.update!(
      Ecto.Changeset.change(f,
        blocked_until: DateTime.utc_now() |> DateTime.add(-1) |> DateTime.truncate(:second)
      )
    )
  end

  test "5 failures block the IP for 1 hour, 5 more for 24 hours" do
    ip = ip()
    assert fail(ip, 4) == :ok
    assert LoginGuard.check(ip) == :ok
    assert {:blocked, until} = LoginGuard.failure(ip)
    assert hours_until(until) == 1.0
    assert {:blocked, _} = LoginGuard.check(ip)

    expire_block(ip)
    assert LoginGuard.check(ip) == :ok
    assert fail(ip, 4) == :ok
    assert {:blocked, until} = LoginGuard.failure(ip)
    assert hours_until(until) == 24.0
  end

  test "other IPs are not affected" do
    a = ip()
    fail(a, 5)
    assert LoginGuard.check(ip()) == :ok
  end

  test "a success clears the failure count; strikes are forgotten after a quiet day" do
    ip = ip()
    fail(ip, 4)
    LoginGuard.success(ip)
    assert fail(ip, 4) == :ok

    fail(ip, 1)
    expire_block(ip)
    f = Repo.get!(Failure, key(ip))

    Repo.update!(
      Ecto.Changeset.change(f,
        last_failure_at:
          DateTime.utc_now() |> DateTime.add(-25 * 3600) |> DateTime.truncate(:second)
      )
    )

    # After a quiet day the next round of 5 is a first strike again (1 hour).
    {:blocked, until} = fail(ip, 5)
    assert hours_until(until) == 1.0
  end

  test "accounts are never blocked, but 5 failures write an alert entry" do
    user = user_fixture()
    Enum.each(1..5, fn _ -> LoginGuard.failure(ip(), user) end)

    assert Repo.exists?(
             from a in QPBX.Core.AuditLog,
               where: a.action == "account.login_failures_alert" and a.target_id == ^user.id
           )
  end

  test "IPv6 addresses count by their /64" do
    net = rem(System.unique_integer([:positive]), 65_535) + 1
    in_net = fn host -> {0x2001, 0xDB8, net, 0, 0, 0, 0, host} end
    for host <- 1..4, do: assert(LoginGuard.failure(in_net.(host)) == :ok)
    assert {:blocked, _} = LoginGuard.failure(in_net.(5))
    assert {:blocked, _} = LoginGuard.check({0x2001, 0xDB8, net, 0, 9, 9, 9, 9})
    assert LoginGuard.check({0x2001, 0xDB8, net, 1, 0, 0, 0, 1}) == :ok

    assert Repo.get(
             Failure,
             "ip:2001:db8:#{Integer.to_string(net, 16) |> String.downcase()}::/64"
           )
  end

  test "an IPv4-mapped IPv6 address counts as its IPv4 address" do
    ip = ip()
    {a, b, c, d} = ip
    fail({0, 0, 0, 0, 0, 0xFFFF, a * 256 + b, c * 256 + d}, 5)
    assert {:blocked, _} = LoginGuard.check(ip)
  end

  test "10 wrong 2FA codes refuse the account's 2FA step for 15 minutes; a success clears them" do
    user = user_fixture()
    for _ <- 1..9, do: LoginGuard.failure(ip(), user, :totp)
    assert LoginGuard.totp_check(user) == :ok
    LoginGuard.success(ip(), user)
    for _ <- 1..9, do: LoginGuard.failure(ip(), user, :totp)
    assert LoginGuard.totp_check(user) == :ok
    LoginGuard.failure(ip(), user, :totp)
    assert {:blocked, until} = LoginGuard.totp_check(user)
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 15 * 60, 5
    assert LoginGuard.totp_check(user_fixture()) == :ok
  end
end
