defmodule QPBX.Web.ParkingLiveTest do
  @moduledoc "The call parking page: settings, refused overlaps, the parked calls."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  test "settings saved; numbers taken by an extension refused; nothing parked", %{conn: conn} do
    {conn, admin} = signed_in(conn, user_fixture(tenant_fixture(), "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, _} = Core.create_extension(s, %{number: "605", name: "X"}, {:system, "t"})
    {:ok, view, html} = live(conn, ~p"/app/parking")
    assert html =~ "No calls are parked." and html =~ ~s(value="70")

    html =
      view
      |> form("#parking-form", parking_lot: %{number: "600", first_slot: "601", slots: "5"})
      |> render_submit()

    assert html =~ "605"
    assert %{number: "70"} = Core.parking(s)

    html =
      view
      |> form("#parking-form",
        parking_lot: %{number: "700", first_slot: "701", slots: "4", timeout_seconds: "30"}
      )
      |> render_submit()

    assert html =~ "Call parking saved."
    assert %{number: "700", first_slot: 701, timeout_seconds: 30} = Core.parking(s)
  end
end
