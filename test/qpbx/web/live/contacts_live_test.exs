defmodule QPBX.Web.ContactsLiveTest do
  @moduledoc "The phonebook pages: a contact with numbers typed the local way, search, export, remove."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.Core

  setup :sign_in_tenant_admin

  test "a contact saved, listed, found, exported; a wrong number refused; removed", %{
    conn: conn,
    scope: s
  } do
    {:ok, view, html} = live(conn, ~p"/app/contacts")
    assert html =~ "No contacts yet."
    view |> element("#new-contact") |> render_click()
    assert_patch(view, ~p"/app/contacts/new")

    html =
      view
      |> form("#contact-form", contact: %{name: "Dana", numbers_text: "12x"})
      |> render_submit()

    assert html =~ "must be E.164"

    html =
      view
      |> form("#contact-form",
        contact: %{
          name: "Dana Levi",
          company: "Acme",
          numbers_text: "050-123-4567, 03-999-0001",
          speed_dial: "55"
        }
      )
      |> render_submit()

    assert html =~ "Dana Levi saved."
    assert html =~ "0501234567, 039990001"
    assert [c] = Core.list_contacts(s)
    assert c.numbers == ["+972501234567", "+97239990001"]

    csv = get(conn, ~p"/app/contacts/export")
    assert csv.resp_body =~ "name,company,numbers,speed_dial"
    assert csv.resp_body =~ "Dana Levi,Acme,0501234567; 039990001,55"
    assert get_resp_header(csv, "cache-control") == ["private, no-store"]

    {:ok, _view, html} = live(conn, ~p"/app/contacts/#{c.id}")
    assert html =~ "0501234567, 039990001"
    {:ok, view, _} = live(conn, ~p"/app/contacts")
    view |> element("#delete-#{c.id}") |> render_click()
    assert Core.list_contacts(s) == []
  end

  test "the import page takes a contacts file", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/app/contacts/import")
    assert html =~ "Import contacts"
    assert html =~ "speed_dial"
  end
end
