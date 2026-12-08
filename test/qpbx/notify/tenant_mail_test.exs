defmodule QPBX.Notify.TenantMailTest do
  @moduledoc "A company's own email server (#17): its plan, its rules, its emails and the address check."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import Swoosh.TestAssertions
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Notify.SetupLinkEmail

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    %{t: t, scope: scope}
  end

  defp plan_smtp(t, on),
    do:
      {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"smtp" => on}}, @actor)

  test "saving needs the plan's feature; a server needs a sender; the password stays when empty",
       %{t: t, scope: scope} do
    attrs = %{"smtp_host" => "8.8.8.8", "smtp_port" => 587, "mail_from" => "pbx@company.test"}
    assert {:error, :not_in_plan} = Core.put_mail_settings(scope, attrs, @actor)

    plan_smtp(t, true)
    assert {:error, cs} = Core.put_mail_settings(scope, Map.delete(attrs, "mail_from"), @actor)
    assert %{mail_from: ["can't be blank"]} = errors_on(cs)
    assert {:error, cs} = Core.put_mail_settings(scope, %{attrs | "smtp_host" => "a b"}, @actor)
    assert %{smtp_host: [_]} = errors_on(cs)

    attrs = Map.merge(attrs, %{"smtp_username" => "pbx", "smtp_password" => "secret"})
    {:ok, _} = Core.put_mail_settings(scope, attrs, @actor)

    {:ok, s} =
      Core.put_mail_settings(scope, %{"smtp_password" => "", "smtp_port" => 2525}, @actor)

    assert s.smtp_password == "secret" and s.smtp_port == 2525
    assert %{smtp_host: "8.8.8.8"} = Core.tenant_mail(t.id)

    # The plan without it: the platform's server again (the settings are kept).
    plan_smtp(t, false)
    assert Core.tenant_mail(t.id) == nil
    assert Core.mail_settings(scope).smtp_host == "8.8.8.8"
  end

  test "the company's emails come from its sender through its server; others' do not",
       %{t: t, scope: scope} do
    plan_smtp(t, true)

    {:ok, _} =
      Core.put_mail_settings(
        scope,
        %{"smtp_host" => "8.8.8.8", "mail_from" => "pbx@company.test"},
        @actor
      )

    args = %{"email" => "a@x.test", "name" => "A", "locale" => "en", "url" => "https://p.test/s"}
    assert :ok = perform_job(SetupLinkEmail, Map.put(args, "tenant_id", t.id))
    assert_email_sent(from: {t.name, "pbx@company.test"}, to: [{"A", "a@x.test"}])

    # Another company, or the platform's own mail: the platform's sender.
    assert :ok = perform_job(SetupLinkEmail, Map.put(args, "tenant_id", tenant_fixture().id))
    assert_email_sent(fn e -> elem(e.from, 1) != "pbx@company.test" end)
    assert :ok = perform_job(SetupLinkEmail, args)
    assert_email_sent(fn e -> elem(e.from, 1) != "pbx@company.test" end)
  end

  test "a server inside a private network is refused, in plain words", %{t: t, scope: scope} do
    plan_smtp(t, true)

    {:ok, _} =
      Core.put_mail_settings(
        scope,
        %{"smtp_host" => "127.0.0.1", "mail_from" => "pbx@company.test"},
        @actor
      )

    assert {:error, words} = QPBX.Notify.send_test_email("a@x.test", "en", t.id)
    assert words =~ "private network"
    refute_email_sent()
  end
end
