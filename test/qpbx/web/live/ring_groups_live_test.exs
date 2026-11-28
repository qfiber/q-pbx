defmodule QPBX.Web.RingGroupsLiveTest do
  @moduledoc "The ring groups pages: create with members, edit, remove."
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

  setup %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    %{conn: conn, s: s, ext: ext}
  end

  test "a new group with an extension and an outside number typed the local way", %{
    conn: conn,
    s: s,
    ext: ext
  } do
    {:ok, view, html} = live(conn, ~p"/app/ring-groups")
    assert html =~ "No ring groups yet."
    view |> element("#new-ring-group") |> render_click()
    assert_patch(view, ~p"/app/ring-groups/new")

    # "Add a member" dispatches a change carrying members_sort "new": a row appears.
    html = render_change(view, "validate", %{"ring_group" => %{"members_sort" => ["new"]}})
    assert html =~ "ring_group[members][0][type]"

    params = %{
      "name" => "Sales",
      "number" => "600",
      "strategy" => "sequential",
      "ring_seconds" => "15",
      "members_sort" => ["0", "1"],
      "members" => %{
        "0" => %{"type" => "extension", "extension_id" => ext.id},
        "1" => %{"type" => "external", "number" => "050-123-4567"}
      },
      "no_answer_type" => "voicemail",
      "no_answer_id" => ext.id
    }

    render_change(view, "validate", %{"ring_group" => params})
    html = view |> form("#ring-group-form") |> render_submit(%{"ring_group" => params})
    assert html =~ "Sales saved."
    assert html =~ "One after another"

    assert [%{members: [%{extension_id: id}, %{number: "+972501234567"}]} = g] =
             Core.list_ring_groups(s)

    assert id == ext.id

    {:ok, view, _} = live(conn, ~p"/app/ring-groups/#{g.id}")
    assert render(view) =~ "+972501234567"
    {:ok, view, _} = live(conn, ~p"/app/ring-groups")
    assert view |> element("#delete-#{g.id}") |> render_click() =~ "Sales removed."
    assert Core.list_ring_groups(s) == []
  end

  test "a number already used by an extension is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/app/ring-groups/new")

    html =
      view
      |> form("#ring-group-form")
      |> render_submit(%{"ring_group" => %{"name" => "X", "number" => "101"}})

    assert html =~ "is already in use"
  end
end
