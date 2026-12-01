defmodule QPBX.Web.IncomingRulesLiveTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  test "rules added from the page, quick buttons, try a caller, the API", %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.7"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97231110009", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Reception"}, @actor)

    {:ok, view, _} = live(conn, ~p"/app/incoming-rules")

    assert view
           |> form("#rule-form", rule: %{match: "number", pattern: "050123456X"})
           |> render_change() =~
             "Matches numbers like"

    view
    |> form("#rule-form",
      rule: %{
        did_id: "",
        match: "number",
        pattern: "0501234567",
        action: "block",
        name: "Spammer"
      }
    )
    |> render_submit()

    # Sent elsewhere needs a destination.
    view
    |> form("#rule-form", rule: %{did_id: did.id, match: "private", action: "send"})
    |> render_change()

    view |> form("#rule-form", rule: %{destination_type: "voicemail"}) |> render_change()

    view
    |> form("#rule-form",
      rule: %{
        did_id: did.id,
        match: "private",
        action: "send",
        destination_type: "voicemail",
        destination_id: ext.id
      }
    )
    |> render_submit()

    view |> element("#quick-only-listed") |> render_click()
    assert [_, _, _] = Core.list_inbound_rules(s)
    assert has_element?(view, "#rules-#{did.id}")

    html =
      view |> form("#try-form", try: %{did: did.id, caller: "050-123-4567"}) |> render_change()

    assert html =~ "blocked by" and html =~ "Spammer"

    assert view |> form("#try-form", try: %{did: did.id, caller: ""}) |> render_change() =~
             "A private caller: sent to"

    assert view |> form("#try-form", try: %{did: did.id, caller: "0521112222"}) |> render_change() =~
             "blocked by"

    assert view |> form("#try-form", try: %{did: "", caller: "0521112222"}) |> render_change() =~
             "let in (no rule matches)"

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn conn -> conn |> recycle() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"result" => "blocked", "explanation" => expl}} =
             build_conn()
             |> api.()
             |> post("/v1/incoming-rules/check", %{caller: "0501234567", number: "03-111-0009"})
             |> json_response(200)

    assert expl =~ "Spammer"

    assert %{"data" => %{"match" => "everyone", "action" => "allow"}} =
             build_conn()
             |> api.()
             |> post("/v1/incoming-rules", %{match: "everyone", action: "allow"})
             |> json_response(201)

    assert build_conn()
           |> api.()
           |> post("/v1/incoming-rules", %{match: "number", action: "block"})
           |> json_response(422)
  end
end
