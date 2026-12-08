defmodule QPBX.Web.MailSettingsLiveTest do
  @moduledoc "The company's Email server page (#17): the plan's switch, saving, the test email, removing; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  test "off without the plan; saved, tested, removed; the API", %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)

    {:ok, _view, html} = live(conn, ~p"/app/email")
    assert html =~ "Your plan does not include"

    {:ok, _} =
      Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"smtp" => true}}, @actor)

    {:ok, view, html} = live(conn, ~p"/app/email")
    assert html =~ "Not set: emails go through the provider"

    view
    |> form("#mail-form",
      mail: %{
        smtp_host: "8.8.8.8",
        smtp_port: "587",
        smtp_username: "pbx",
        smtp_password: "secret",
        mail_from: "pbx@company.test"
      }
    )
    |> render_submit()

    html = render(view)
    assert html =~ "In use: emails go through 8.8.8.8" and not (html =~ "secret")
    assert %{smtp_password: "secret"} = Core.mail_settings(s)

    view |> element("#test-mail") |> render_click()
    assert has_element?(view, "#test-ok")
    assert_email_sent(from: {t.name, "pbx@company.test"}, to: [admin.email])

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"smtp_host" => "8.8.8.8", "password_set" => true, "in_use" => true} = d} =
             api.() |> get("/v1/mail-settings") |> json_response(200)

    refute Map.has_key?(d, "smtp_password")

    assert api.() |> post("/v1/mail-settings/test", %{to: "x@company.test"}) |> response(204)
    assert api.() |> post("/v1/mail-settings/test", %{}) |> json_response(400)

    assert %{"error" => _} =
             api.() |> patch("/v1/mail-settings", %{smtp_host: "a b"}) |> json_response(422)

    view |> element("#remove-mail") |> render_click()
    assert render(view) =~ "Not set"
    assert Core.tenant_mail(t.id) == nil

    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{}}, @actor)

    assert %{"error" => %{"code" => "not_in_plan"}} =
             api.() |> patch("/v1/mail-settings", %{smtp_host: "8.8.8.8"}) |> json_response(422)
  end
end
