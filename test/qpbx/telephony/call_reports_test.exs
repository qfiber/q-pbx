defmodule QPBX.Telephony.CallReportsTest do
  @moduledoc "The call reports' figures, on the page, as CSV and by the API."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Repo, Telephony}
  alias QPBX.Telephony.{CallPath, Cdr}

  @actor {:system, "test"}
  @days %{"from" => "2026-01-05", "to" => "2026-01-06"}
  @number "+97221234567"
  @group "5b3f0e0c-0000-4000-8000-000000000001"

  setup do
    tenant = tenant_fixture(%{timezone: "Asia/Jerusalem"})
    scope = Core.scope_for(user_fixture(tenant))

    for n <- ~w(101 102),
        do: {:ok, _} = Core.create_extension(scope, %{number: n, name: "Ext #{n}"}, @actor)

    c = %{tenant: tenant, scope: scope, trunk: Ecto.UUID.generate()}
    sample(c)
    c
  end

  defp leg(c, uuid, leg, at, fields) do
    {:ok, at, _} = DateTime.from_iso8601(at <> "Z")

    Repo.insert!(
      struct!(
        %Cdr{
          tenant_id: c.tenant.id,
          leg_uuid: if(leg == "a", do: uuid, else: Ecto.UUID.generate()),
          call_uuid: uuid,
          leg: leg,
          direction: "inbound",
          started_at: at,
          ended_at: at,
          duration: 0,
          billsec: 0,
          disposition: "no_answer"
        },
        fields
      )
    )
  end

  # A call from a carrier: its own leg, as the menu or voicemail that answered it left it, then a
  # leg for each phone rung `{number, seconds talked or why it was not answered}`.
  defp incoming(c, at, number, phones, opts \\ []) do
    uuid = Ecto.UUID.generate()

    leg(c, uuid, "a", at, %{
      direction: opts[:direction] || "inbound",
      trunk_id: c.trunk,
      caller_number: "+972501112222",
      destination: number,
      disposition: opts[:disposition] || "answered",
      billsec: 500
    })

    for {to, result} <- phones do
      fields =
        if is_integer(result),
          do: %{disposition: "answered", billsec: result},
          else: %{hangup_cause: result}

      trunk = if String.starts_with?(to, "+"), do: c.trunk
      leg(c, uuid, "b", at, Map.merge(fields, %{destination: to, trunk_id: trunk}))
    end

    if steps = opts[:path],
      do: Repo.insert!(%CallPath{call_uuid: uuid, tenant_id: c.tenant.id, steps: steps})
  end

  defp outgoing(c, at, from, seconds) do
    uuid = Ecto.UUID.generate()

    # A click-to-call call's own leg is answered by the extension, whatever comes after.
    leg(c, uuid, "a", at, %{
      direction: "outbound",
      caller_number: from,
      destination: "0501234567",
      disposition: "answered",
      billsec: 3
    })

    if seconds,
      do:
        leg(c, uuid, "b", at, %{
          destination: "+972501234567",
          trunk_id: c.trunk,
          disposition: "answered",
          billsec: seconds
        })
  end

  defp sample(c) do
    group = %{type: "ring_group", id: @group, name: "Sales"}
    ring = &%{type: "ring", numbers: &1, result: &2, by: nil}

    # 101 and 102 ring together, 102 takes it; the local 5 January begins at 22:00 on the 4th.
    incoming(c, "2026-01-04T22:00:00", @number, [{"101", "LOSE_RACE"}, {"102", 60}],
      path: [group, ring.(["101", "102"], "answered")]
    )

    # The carrier writes it without the +; nobody answers, then voicemail.
    incoming(
      c,
      "2026-01-05T08:10:00",
      "97221234567",
      [{"101", "NO_ANSWER"}, {"101", "NO_ANSWER"}],
      path: [group, ring.(["101"], "no_answer"), %{type: "voicemail", number: "101"}]
    )

    # The group did not answer, the extension after it did.
    incoming(c, "2026-01-05T08:20:00", @number, [{"102", "NO_ANSWER"}, {"101", 30}],
      path: [
        group,
        ring.(["102"], "no_answer"),
        %{type: "forward", number: "102", to: "101", reason: "no_answer"},
        ring.(["101"], "answered")
      ]
    )

    # Hung up in the menu; a conference room; picked up from another phone.
    incoming(c, "2026-01-06T08:00:00", "+97231111111", [])

    incoming(c, "2026-01-06T08:00:00", "+97231111111", [],
      path: [%{type: "conference", id: @group, name: "Room"}]
    )

    incoming(c, "2026-01-06T08:00:00", "+97231111111", [{"101", "PICKED_OFF"}],
      path: [ring.(["101"], "picked_up")]
    )

    # Forwarded to a mobile: still a call that came in, though its record says outbound.
    incoming(c, "2026-01-06T09:00:00", @number, [{"+972509999999", 20}], direction: "outbound")

    outgoing(c, "2026-01-06T10:00:00", "101", 100)
    outgoing(c, "2026-01-06T10:00:00", "101", nil)

    # Between extensions, and outside the days: not counted.
    leg(c, Ecto.UUID.generate(), "a", "2026-01-06T10:00:00", %{
      direction: "internal",
      caller_number: "101",
      destination: "102",
      disposition: "answered"
    })

    outgoing(c, "2026-01-04T21:59:59", "101", 5)
    outgoing(c, "2026-01-06T22:00:00", "101", 5)
  end

  test "totals, days, hours, numbers, extensions and ring groups", c do
    assert {:ok, r} = Telephony.call_report(c.scope, @days)

    # The calls without a phone's leg count their own length (500 s): the room and the pick-up.
    assert r.total == %{
             incoming: 7,
             answered: 5,
             missed: 2,
             outgoing: 2,
             outgoing_answered: 1,
             talk_seconds: 60 + 30 + 20 + 1000 + 100,
             average_talk_seconds: 202
           }

    assert r.days == [
             %{day: ~D[2026-01-05], answered: 2, missed: 1, outgoing: 0},
             %{day: ~D[2026-01-06], answered: 3, missed: 1, outgoing: 2}
           ]

    assert length(r.hours) == 24
    assert Enum.at(r.hours, 10) == %{hour: 10, answered: 3, missed: 2, outgoing: 0}
    assert Enum.at(r.hours, 0).answered == 1

    assert [
             %{number: @number, calls: 4, answered: 3, missed: 1, talk_seconds: 110},
             %{number: "+97231111111", calls: 3, answered: 2, missed: 1}
           ] = r.numbers

    assert r.extensions == [
             %{
               number: "101",
               name: "Ext 101",
               placed: 2,
               answered: 1,
               missed: 1,
               talk_seconds: 130
             },
             %{
               number: "102",
               name: "Ext 102",
               placed: 0,
               answered: 1,
               missed: 1,
               talk_seconds: 60
             }
           ]

    assert [%{id: @group, name: "Sales", calls: 3, answered: 1, missed: 2}] = r.ring_groups
  end

  test "one number, one extension; its own company only; wrong filters", c do
    report = fn filters -> Telephony.call_report(c.scope, Map.merge(@days, filters)) end

    assert {:ok, %{total: %{incoming: 4, outgoing: 0}}} = report.(%{"number" => @number})
    assert {:ok, %{total: %{incoming: 4}}} = report.(%{"number" => "021234567"})
    assert {:ok, %{total: %{incoming: 2, outgoing: 0}}} = report.(%{"extension" => "102"})
    assert {:ok, %{total: %{incoming: 4, outgoing: 2}}} = report.(%{"extension" => "101"})
    assert {:ok, %{total: %{incoming: 0}}} = report.(%{"extension" => "999"})
    assert {:ok, %{total: %{incoming: 7}}} = report.(%{"extension" => ["x"], "number" => ""})

    other = Core.scope_for(user_fixture(tenant_fixture()))

    assert {:ok, %{total: %{incoming: 0, average_talk_seconds: nil}, numbers: []}} =
             Telephony.call_report(other, @days)

    assert {:error, _} = report.(%{"from" => "2026-02-01"})
    assert {:error, _} = report.(%{"from" => "2024-01-01"})
  end

  test "the page: figures, filters, a wrong range", c do
    {conn, _} = signed_in(c.conn, user_fixture(c.tenant))
    {:ok, view, _} = live(conn, ~p"/app/calls/reports?#{@days}")
    assert has_element?(view, "#stat-incoming", "7")
    assert has_element?(view, "#stat-missed", "29%")
    assert has_element?(view, "#extension-101", "Ext 101")

    assert has_element?(
             view,
             "#by-hour [aria-label='10:00: Came in, answered 3, Came in, missed 2, Went out 0']"
           )

    view |> form("#report-filter", f: %{extension: "102"}) |> render_change()
    assert has_element?(view, "#stat-incoming", "2")

    view |> element("#last-90") |> render_click()
    assert has_element?(view, "#by-day", "Calls by week")

    assert {:error, {_, %{to: "/app/calls/reports"}}} =
             live(conn, ~p"/app/calls/reports?from=2026-02-01&to=2026-01-01")
  end

  test "CSV of each table; not for a user", c do
    export = fn conn, part ->
      get(conn, ~p"/app/calls/reports/export?#{Map.put(@days, "part", part)}")
    end

    lines = fn part ->
      {conn, _} = signed_in(build_conn(), user_fixture(c.tenant))
      conn |> export.(part) |> response(200) |> String.split("\r\n")
    end

    assert ["day,answered,missed,outgoing", "2026-01-05,2,1,0", "2026-01-06,3,1,2", ""] =
             lines.("days")

    assert ["number,calls,answered,missed,talk_seconds", "+97221234567,4,3,1,110", _, ""] =
             lines.("numbers")

    assert [_, "101,Ext 101,1,1,2,130", "102,Ext 102,1,1,0,60", ""] = lines.("extensions")
    assert [_, "Sales,3,1,2", ""] = lines.("ring_groups")

    {conn, _} = signed_in(build_conn(), user_fixture(c.tenant))
    assert conn |> export.("x") |> response(404)
    {conn, _} = signed_in(build_conn(), user_fixture(c.tenant, "tenant_user"))
    assert conn |> export.("days") |> response(404)
  end

  test "the API", c do
    token = api_token_fixture(c.scope, ["read"])
    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)

    assert %{"data" => %{"total" => %{"incoming" => 7}, "from" => "2026-01-05"}} =
             conn |> get("/v1/calls/report", @days) |> json_response(200)

    assert conn |> get("/v1/calls/report", %{from: "x"}) |> json_response(400)
  end
end
