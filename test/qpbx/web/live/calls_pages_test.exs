defmodule QPBX.Web.CallsPagesTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.Cdrs
  alias QPBX.Web.CallsController

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    conn = post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})
    recycle(conn)
  end

  defp cdr(t, vars) do
    u = Ecto.UUID.generate()

    base = %{
      "uuid" => u,
      "call_uuid" => u,
      "direction" => "inbound",
      "qpbx_tenant" => t.id,
      "qpbx_caller" => "101",
      "caller_id_name" => "=HYPERLINK(\"x\")",
      "qpbx_destination" => "+972501234567",
      "qpbx_direction" => "outbound",
      "start_epoch" => "#{System.os_time(:second) - 100}",
      "answer_epoch" => "#{System.os_time(:second) - 95}",
      "end_epoch" => "#{System.os_time(:second) - 30}",
      "duration" => "70",
      "billsec" => "65",
      "hangup_cause" => "NORMAL_CLEARING"
    }

    Cdrs.from_json(%{"variables" => Map.merge(base, vars)})
  end

  setup %{conn: conn} do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")

    Cdrs.insert_batch(
      [
        cdr(t, %{}),
        cdr(t, %{
          "qpbx_destination" => "103",
          "qpbx_direction" => "internal",
          "answer_epoch" => "0",
          "billsec" => "0",
          "hangup_cause" => "NO_ANSWER"
        })
      ],
      %{t.id => t.timezone}
    )

    %{conn: signed_in(conn, admin), t: t}
  end

  test "the call history: rows, filters, daily totals", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/app/calls")
    assert html =~ "+972501234567" and html =~ "1:05" and html =~ "Not answered"
    html = view |> form("#calls-filter", f: %{direction: "internal"}) |> render_submit()
    assert_patch(view, ~p"/app/calls?direction=internal&leg=a")
    refute html =~ "+972501234567"
    assert html =~ "103"
    {:ok, _view, html} = live(conn, ~p"/app/calls?number=5012")
    assert html =~ "+972501234567"
    refute html =~ ">103<"
    assert html =~ ~r/id="usage"/
  end

  test "CSV export: the tenant's calls, formulas neutralised; only for tenant admins", %{
    conn: conn,
    t: t
  } do
    resp = get(conn, ~p"/app/calls/export?direction=outbound")
    assert resp.status == 200
    assert get_resp_header(resp, "content-type") |> hd() =~ "text/csv"
    [header, row] = String.split(resp.resp_body, "\r\n", trim: true)
    assert header =~ "started_at,answered_at"
    assert row =~ ",outbound,a,101,\"'=HYPERLINK(\"\"x\"\")\",+972501234567,answered,"

    user = user_fixture(t, "tenant_user")
    assert get(signed_in(build_conn(), user), ~p"/app/calls/export").status == 404
    other = user_fixture(tenant_fixture(), "tenant_admin")

    [only_header] =
      String.split(get(signed_in(build_conn(), other), ~p"/app/calls/export").resp_body, "\r\n",
        trim: true
      )

    assert only_header =~ "started_at"
  end

  test "calls and faxes in one CSV, oldest first; days; only for tenant admins", %{
    conn: conn,
    t: t
  } do
    actor = {:system, "test"}
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, actor)
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, box} = Core.create_fax_box(s, %{name: "Out"}, actor)

    # A fax received before the calls, one sent (queued now) after them.
    QPBX.Repo.insert!(%QPBX.Fax.Record{
      tenant_id: t.id,
      fax_box_id: box.id,
      direction: "in",
      status: "received",
      remote_number: "+97239998888",
      pages: 3,
      duration: 61,
      received_at: DateTime.utc_now() |> DateTime.add(-200) |> DateTime.truncate(:second)
    })

    {:ok, _} =
      QPBX.Fax.submit(
        s,
        %{"to" => "0521234567", "fax_box_id" => box.id, "document" => "%PDF-1.4 page"},
        actor
      )

    {:ok, view, _} = live(conn, ~p"/app/calls")
    assert has_element?(view, "#export-history")

    resp = get(conn, ~p"/app/history/export")
    assert get_resp_header(resp, "content-type") |> hd() =~ "text/csv"
    [header | rows] = String.split(resp.resp_body, "\r\n", trim: true)
    assert header == "time,type,direction,from,to,duration,pages,result,id"

    assert [
             "fax,in,+97239998888,,61,3,received",
             "call,outbound,101,+972501234567,70,,answered",
             "call,internal,101,103,70,,no_answer",
             "fax,out,,+972521234567,,0,queued"
           ] = Enum.map(rows, &(&1 |> String.split(",") |> Enum.slice(1, 7) |> Enum.join(",")))

    tomorrow = Date.utc_today() |> Date.add(2) |> Date.to_iso8601()

    assert [_header] =
             String.split(get(conn, "/app/history/export?from=#{tomorrow}").resp_body, "\r\n",
               trim: true
             )

    user = user_fixture(t, "tenant_user")
    assert get(signed_in(build_conn(), user), ~p"/app/history/export").status == 404
  end

  test "CSV cells" do
    assert CallsController.cell("+972501234567") == "+972501234567"
    assert CallsController.cell("-1") == "-1"
    assert CallsController.cell("@SUM(A1)") == "'@SUM(A1)"
    assert CallsController.cell("a,b") == "\"a,b\""
  end
end
