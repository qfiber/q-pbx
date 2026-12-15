defmodule QPBX.Web.VoiceAgentsLiveTest do
  @moduledoc "The AI voice agent pages (#68): made, the password never shown, changed, removed, offered as a destination."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias QPBX.Core

  setup :sign_in_tenant_admin

  setup do
    old = Application.get_env(:qpbx, QPBX.Integrations)

    Application.put_env(:qpbx, QPBX.Integrations,
      resolver: fn
        "inside.example.com" -> [{10, 0, 0, 5}]
        _ -> [{93, 184, 216, 34}]
      end
    )

    on_exit(fn -> Application.put_env(:qpbx, QPBX.Integrations, old || []) end)
  end

  test "made, changed with its password kept, removed", %{conn: conn, scope: s} do
    {:ok, view, _html} = live(conn, ~p"/app/voice-agents/new")

    params = %{
      "name" => "Nora",
      "sip_user" => "proj_1",
      "host" => "inside.example.com",
      "username" => "u",
      "password" => "s3cret-word"
    }

    save = fn view, params ->
      view |> form("#voice-agent-form") |> render_submit(%{"voice_agent" => params})
    end

    assert save.(view, params) =~ "points to an internal address"
    assert save.(view, %{params | "host" => "sip.example.com"}) =~ "Nora saved."
    [a] = Core.list_voice_agents(s)
    assert a.password == "s3cret-word"

    {:ok, view, html} = live(conn, ~p"/app/voice-agents/#{a.id}")
    refute html =~ "s3cret-word"
    assert html =~ "Password (empty: keep)"
    assert save.(view, %{"name" => "Nora 2", "password" => ""}) =~ "Nora 2 saved."
    assert Core.get_voice_agent!(s, a.id).password == "s3cret-word"

    # The picker every destination form uses.
    {:ok, view, _html} = live(conn, ~p"/app/announcements/new")
    params = %{"announcement" => %{"name" => "x", "next_type" => "voice_agent"}}
    assert render_change(view, "validate", params) =~ "Nora 2"

    {:ok, view, _html} = live(conn, ~p"/app/voice-agents")
    assert view |> element("#delete-#{a.id}") |> render_click() =~ "Nora 2 removed."
  end
end
