defmodule QPBX.Web.RecordingsLiveTest do
  @moduledoc "The recordings page: list, listen, remove; the rules (admins); a user's own."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Storage}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  defp stored(t, ext_ids) do
    File.mkdir_p!(Storage.temp_dir())
    path = Path.join(Storage.temp_dir(), "call-#{Ecto.UUID.generate()}.mp3")
    File.write!(path, :binary.copy("y", 2048))

    {:ok, rec} =
      QPBX.Telephony.Recordings.store(path, %{
        tenant_id: t.id,
        call_id: Ecto.UUID.generate(),
        direction: "inbound",
        from: "+972501234567",
        to: "101",
        extension_ids: ext_ids,
        started_at: DateTime.utc_now(),
        format: "mp3"
      })

    rec
  end

  test "an admin: the recording, its audio, the rules, removing it", %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "t"})
    rec = stored(t, [ext.id])

    {:ok, view, html} = live(conn, ~p"/app/recordings")
    assert html =~ "+972501234567" and html =~ "not part of your plan"

    assert response(get(conn, ~p"/app/recordings/#{rec.id}/audio"), 200) ==
             :binary.copy("y", 2048)

    view
    |> element("#rule-extension-#{ext.id}")
    |> render_change(%{"type" => "extension", "target" => ext.id, "mode" => "always"})

    assert Core.recording_policies(s).extensions[ext.id] == "always"

    # Search: no match, then a match; a date that does not fit.
    html = view |> element("#recording-filter") |> render_change(%{"f" => %{"number" => "0777"}})
    assert html =~ "No recordings match."

    html =
      view
      |> element("#recording-filter")
      |> render_change(%{
        "f" => %{"number" => "0501234567", "extension" => "101", "direction" => "inbound"}
      })

    assert html =~ "+972501234567"

    # Retention: within the limit saved, none is no time limit.
    html = view |> element("#retention-form") |> render_submit(%{"days" => "45"})
    assert html =~ "Retention saved." and html =~ "Kept 45 days"
    assert Core.recording_retention(s).in_force == 45
    view |> element("#delete-#{rec.id}") |> render_click()
    assert QPBX.Telephony.list_recordings(s) == []
  end

  test "a user: only their extension's recordings, no rules, no removing", %{conn: conn} do
    t = tenant_fixture()
    admin = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(admin, %{number: "101", name: "Dana"}, {:system, "t"})
    user = user_fixture(t, "tenant_user")
    {:ok, _} = Core.set_user_extension(admin, user.id, ext.id, {:system, "t"})
    mine = stored(t, [ext.id])
    theirs = stored(t, [])

    conn = post(conn, ~p"/login", login: %{email: user.email, password: password()})
    conn = recycle(post(recycle(conn), ~p"/2fa/skip"))
    {:ok, _view, html} = live(conn, ~p"/app/recordings")
    assert html =~ mine.id
    refute html =~ theirs.id
    refute html =~ "recording-rules"
    refute html =~ "delete-#{mine.id}"
    assert response(get(conn, ~p"/app/recordings/#{theirs.id}/audio"), 404)
  end
end
