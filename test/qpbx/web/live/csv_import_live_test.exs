defmodule QPBX.Web.CSVImportLiveTest do
  @moduledoc "The CSV import page: a tenant's extensions and numbers, the platform's numbers."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  defp signed_in(conn, account, login) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, login, login: %{email: account.email, password: password()})
    recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)}))
  end

  defp upload(view, text) do
    file =
      file_input(view, "#upload-form", :csv, [%{name: "x.csv", content: text, type: "text/csv"}])

    render_upload(file, "x.csv")
    view |> form("#upload-form") |> render_submit()
  end

  test "extensions: the template, the check, the import, new passwords shown", %{conn: conn} do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    scope = Core.scope_for(admin)
    conn = signed_in(conn, admin, ~p"/login")

    {:ok, _view, html} = live(conn, ~p"/app/extensions")
    assert html =~ "Import from CSV"

    {:ok, view, html} = live(conn, ~p"/app/extensions/import")
    assert html =~ "number, name, caller_id"
    assert view |> element("#template") |> render() =~ "data:text/csv"

    html = upload(view, "number,name\n501,Ann\n502,\n")
    assert html =~ "What the import would do" and html =~ "501 Ann" and html =~ "Not imported"
    assert Core.list_extensions(scope) == []

    html = view |> element("#do-import") |> render_click()
    assert html =~ "What was imported" and html =~ "SIP login 501, new password:"
    assert [%{number: "501"}] = Core.list_extensions(scope)

    view |> element("#again") |> render_click()
    assert upload(view, <<0xFF, 0xFE, 0x41>>) =~ "CSV UTF-8"
  end

  test "numbers: a tenant points its own; the platform adds them", %{conn: conn} do
    t = tenant_fixture()
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    pconn = signed_in(conn, platform_admin_fixture(), ~p"/platform/login")
    {:ok, view, html} = live(pconn, ~p"/platform/numbers/import")
    assert html =~ "number, trunk, company"
    upload(view, "number,trunk,company\n039990021,carrier,#{t.slug}\n")
    assert view |> element("#do-import") |> render_click() =~ "What was imported"
    assert [%{trunk_id: tid}] = Core.list_dids(Core.scope_for(user_fixture(t)))
    assert tid == trunk.id

    admin = user_fixture(t, "tenant_admin")
    conn = signed_in(build_conn(), admin, ~p"/login")
    {:ok, view, html} = live(conn, ~p"/app/numbers/import")
    assert html =~ "number, destination_type, destination"
    assert upload(view, "number,destination_type\n039990021,hangup\n") =~ "New"
    view |> element("#do-import") |> render_click()
    assert [%{destination_type: "hangup"}] = Core.list_dids(Core.scope_for(admin))
  end
end
