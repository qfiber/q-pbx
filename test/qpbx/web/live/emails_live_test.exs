defmodule QPBX.Web.EmailsLiveTest do
  @moduledoc "Platform admin: rewording the emails per language; tenant admins have no way in."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Notify}

  defp signed_in(conn, account, login) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, login, login: %{email: account.email, password: password()})
    recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)}))
  end

  test "reword the setup email in Arabic with a preview; English untouched; back to the built-in",
       %{conn: conn} do
    conn = signed_in(conn, platform_admin_fixture(), ~p"/platform/login")
    {:ok, view, html} = live(conn, ~p"/platform/emails?kind=setup_link&locale=ar")
    assert html =~ "{url}"
    assert html =~ ~s(dir="rtl")

    html =
      render_change(view, "validate", %{
        "template" => %{"subject" => "مرحبا {name}", "body" => "ادخل: {url}"}
      })

    # The preview fills in the example values.
    # The name is isolated (its own direction inside the Arabic sentence).
    assert html =~ "مرحبا \u2068Dana Levi\u2069" and
             html =~ "https://portal.example.com/setup/abc123"

    assert render_change(view, "validate", %{
             "template" => %{"subject" => "x", "body" => "no link"}
           }) =~
             "must contain {url}"

    html =
      view
      |> form("#template-form", template: %{subject: "مرحبا {name}", body: "ادخل: {url}"})
      |> render_submit()

    assert html =~ "Saved."
    assert %{subject: "مرحبا {name}"} = Notify.email_template("setup_link", "ar")
    assert %{subject: "Set up your Q-PBX account"} = Notify.email_template("setup_link", "en")

    view |> element("#reset-template") |> render_click()
    refute Notify.email_template("setup_link", "ar").subject == "مرحبا {name}"
  end

  test "a tenant admin cannot open it", %{conn: conn} do
    conn = signed_in(conn, user_fixture(tenant_fixture(), "tenant_admin"), ~p"/login")
    assert {:error, {:redirect, _}} = live(conn, ~p"/platform/emails")
  end
end
