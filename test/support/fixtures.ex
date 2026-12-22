defmodule QPBX.Fixtures do
  @moduledoc "Test data builders that go through the public APIs."
  use Boundary, top_level?: true, check: [in: false, out: false]

  @actor {:system, "test"}

  def unique, do: System.unique_integer([:positive])

  def plan_fixture(attrs \\ %{}) do
    {:ok, plan} =
      QPBX.Core.create_plan(
        Enum.into(attrs, %{name: "plan-#{unique()}", max_extensions: 10}),
        @actor
      )

    plan
  end

  def tenant_fixture(attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        name: "Acme",
        slug: "t#{unique()}",
        timezone: "Asia/Jerusalem",
        locale: "en"
      })

    attrs = Map.put_new_lazy(attrs, :plan_id, fn -> plan_fixture().id end)
    {:ok, tenant} = QPBX.Core.create_tenant(attrs, @actor)
    tenant
  end

  @doc "A rule letting the tenant's phones and routing call every outside number (none: no number)."
  def allow_outside(%QPBX.Core.Scope{} = scope) do
    {:ok, rule} =
      QPBX.Core.create_dial_rule(
        scope,
        %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"},
        @actor
      )

    rule
  end

  def password, do: "correct horse battery"

  @doc "What My account's changes of credentials ask for: the password and a current code."
  def proof(code \\ "", password \\ password()), do: %{password: password, code: code, ip: nil}

  @doc "A platform admin who accepted the terms, the welcome steps finished; `welcome: false` neither."
  def platform_admin_fixture(attrs \\ %{}) do
    {welcome, attrs} = attrs |> Map.new() |> Map.pop(:welcome, true)

    {:ok, admin} =
      QPBX.Core.create_platform_admin(
        Enum.into(attrs, %{email: "admin#{unique()}@example.com", name: "Admin"}),
        @actor
      )

    # The welcome is finished for the whole test run (test_helper.exs); only a test that wants it
    # open changes the row, inside its own transaction.
    admin =
      if welcome do
        {:ok, admin} = QPBX.Core.accept_terms(admin)
        admin
      else
        settings = QPBX.Core.platform_settings()
        QPBX.Repo.update!(Ecto.Changeset.change(settings, welcome_finished_at: nil))
        admin
      end

    with_password(admin)
  end

  def user_fixture(tenant \\ tenant_fixture(), role \\ "tenant_admin", attrs \\ %{}) do
    {:ok, user} =
      QPBX.Core.create_user(
        tenant,
        Enum.into(attrs, %{email: "user#{unique()}@example.com", name: "User"}),
        role,
        @actor
      )

    with_password(user)
  end

  @doc "A reseller (`attrs` its fields) and one of its admins with a password: `{reseller, admin}`."
  def reseller_admin_fixture(attrs \\ %{}) do
    {:ok, reseller} =
      QPBX.Core.create_reseller(
        Enum.into(attrs, %{name: "Reseller #{unique()}", slug: "r#{unique()}"}),
        @actor
      )

    {:ok, admin} =
      QPBX.Core.create_reseller_admin(
        reseller,
        %{email: "radmin#{unique()}@example.com", name: "Reseller admin"},
        @actor
      )

    {reseller, admin |> with_password() |> QPBX.Repo.preload(:reseller)}
  end

  defp with_password(account) do
    {:ok, account} =
      QPBX.Core.complete_setup(account, %{password: password(), password_confirmation: password()})

    account
  end

  @doc """
  `account` with two-factor on: `{account, secret}`. The last-used mark is moved back so a code
  from the current window is accepted at once.
  """
  def totp_enabled(account) do
    secret = QPBX.Core.new_totp_secret()
    {:ok, account} = QPBX.Core.enable_totp(account, secret, totp_code(secret))
    change = Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z])
    {QPBX.Repo.update!(change), secret}
  end

  @doc "An API key for `scope`: `{key, token}`."
  def api_key_fixture(scope, scopes \\ ["read"], attrs \\ %{}) do
    {:ok, key, token} =
      QPBX.Core.create_api_key(scope, Map.merge(%{name: "k", scopes: scopes}, attrs), @actor)

    {key, token}
  end

  @doc "`api_key_fixture/3` when only the token is needed."
  def api_token_fixture(scope, scopes), do: scope |> api_key_fixture(scopes) |> elem(1)

  @doc "A valid TOTP code for `secret` in the given 30 s window offset."
  def totp_code(secret, offset \\ 0) do
    # An earlier window's code is accepted only while that window is the previous one: near the
    # end of a window, wait for the next, so the check does not cross a boundary (a flaky test).
    left = 30 - rem(System.os_time(:second), 30)
    if offset < 0 and left <= 3, do: Process.sleep(left * 1000 + 100)
    NimbleTOTP.verification_code(secret, time: System.os_time(:second) + offset * 30)
  end

  @doc """
  A stand-in for a call process in progress: registered under its id, it answers `:summary`
  (answered a minute ago unless `fields` say otherwise) until `end_live_call/1` or the test ends.
  Returns the call id.
  """
  def live_call_fixture(tenant_id, from, to, fields \\ %{}) do
    id = Ecto.UUID.generate()
    me = self()
    started = DateTime.add(DateTime.utc_now(), -65)

    summary =
      Map.merge(
        %{
          call_id: id,
          tenant_id: tenant_id,
          direction: "inbound",
          from: from,
          to: to,
          extension_id: nil,
          rung: [],
          answered: true,
          answered_at: started,
          recording: false,
          started_at: started
        },
        fields
      )

    pid =
      spawn_link(fn ->
        {:ok, _} = Registry.register(QPBX.Telephony.Registry, id, nil)
        if summary[:emergency], do: QPBX.Telephony.Calls.mark_emergency(summary.extension_id)
        send(me, {:registered, id})
        answer_summary(summary)
      end)

    receive do
      {:registered, ^id} -> :ok
    after
      1_000 -> raise "the fake call did not register"
    end

    ExUnit.Callbacks.on_exit(fn -> send(pid, :stop) end)
    id
  end

  @doc "Ends a call made by `live_call_fixture/4`."
  def end_live_call(id) do
    for {pid, _} <- Registry.lookup(QPBX.Telephony.Registry, id), do: send(pid, :stop)
    :ok
  end

  defp answer_summary(summary) do
    receive do
      {:"$gen_call", from, :summary} ->
        GenServer.reply(from, summary)
        answer_summary(summary)

      :stop ->
        :ok
    end
  end
end
