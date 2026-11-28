defmodule QPBX.Web.IvrsLiveTest do
  @moduledoc "The IVR menu pages: greeting, keys, nested menus, remove."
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
    {conn, admin} = signed_in(conn, user_fixture(tenant_fixture(), "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    {:ok, sub} = Core.create_ivr(s, %{name: "Sales menu"}, {:system, "test"})
    %{conn: conn, s: s, ext: ext, sub: sub}
  end

  test "a menu with a system greeting, a key to an extension and one to another menu", %{
    conn: conn,
    s: s,
    ext: ext,
    sub: sub
  } do
    {:ok, view, html} = live(conn, ~p"/app/ivrs/new")
    assert html =~ "Thank you for calling"
    # Every signed-in page carries the maker's credit and the source link in the sidebar.
    assert html =~ ~s(id="credit-qfiber") and html =~ ~s(id="credit-source")

    html = render_change(view, "validate", %{"ivr" => %{"options_sort" => ["new"]}})
    assert html =~ "ivr[options][0][key]"

    params = %{
      "name" => "Main",
      "greeting" => "s:ivr/ivr-thank_you_for_calling.wav",
      "timeout_seconds" => "5",
      "attempts" => "3",
      "direct_dial" => "true",
      "options_sort" => ["0", "1"],
      "options" => %{
        "0" => %{"key" => "1", "type" => "extension", "id" => ext.id},
        "1" => %{"key" => "2", "type" => "ivr", "id" => sub.id}
      },
      "timeout_type" => "voicemail",
      "timeout_id" => ext.id
    }

    render_change(view, "validate", %{"ivr" => params})
    html = view |> form("#ivr-form") |> render_submit(%{"ivr" => params})
    assert html =~ "Main saved."

    main = Enum.find(Core.list_ivrs(s), &(&1.name == "Main"))

    assert %{
             system_prompt: "ivr/ivr-thank_you_for_calling.wav",
             prompt_id: nil,
             direct_dial: true
           } = main

    assert [%{key: "1", type: "extension"}, %{key: "2", type: "ivr"}] = main.options

    {:ok, _view, html} = live(conn, ~p"/app/ivrs/#{main.id}")

    assert html =~
             ~r/<option[^>]*(selected[^>]*value="s:ivr\/ivr-thank_you_for_calling.wav"|value="s:ivr\/ivr-thank_you_for_calling.wav"[^>]*selected)/

    {:ok, view, _} = live(conn, ~p"/app/ivrs")
    assert view |> element("#delete-#{main.id}") |> render_click() =~ "Main removed."
  end

  test "every kind is offered; one with nothing to pick says so and links to make one", %{
    conn: conn,
    s: s,
    sub: sub
  } do
    # Editing the only menu: no other menu exists to point at.
    {:ok, _} = Core.delete_ivr(s, sub, {:system, "test"})
    {:ok, main} = Core.create_ivr(s, %{name: "Only"}, {:system, "test"})

    {:ok, view, _} = live(conn, ~p"/app/ivrs/#{main.id}")

    html =
      render_change(view, "validate", %{
        "ivr" => %{
          "options_sort" => ["0"],
          "options" => %{"0" => %{"key" => "1", "type" => "ivr"}}
        }
      })

    assert html =~ "A ring group" and html =~ "A time condition" and html =~ "An IVR menu"
    assert html =~ "No other IVR menu yet."
    assert html =~ ~s(href="/app/ivrs/new")
  end

  test "the same key twice is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/app/ivrs/new")

    html =
      view
      |> form("#ivr-form")
      |> render_submit(%{
        "ivr" => %{
          "name" => "X",
          "options_sort" => ["0", "1"],
          "options" => %{
            "0" => %{"key" => "1", "type" => "hangup"},
            "1" => %{"key" => "1", "type" => "hangup"}
          }
        }
      })

    assert html =~ "each key can be used once"
  end
end
