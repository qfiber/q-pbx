defmodule QPBX.Telephony.QueueReportsTest do
  @moduledoc "The queue reports' figures, on the page, as CSV and by the API."
  use QPBX.Web.ConnCase, async: true
  import Ecto.Query, only: [where: 2]
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AgentSession
  alias QPBX.{Repo, Telephony}
  alias QPBX.Telephony.{Cdr, QueueCall}

  @actor {:system, "test"}
  # A winter day in Jerusalem (UTC+2): the local 5 January is 22:00 on the 4th to 22:00 on the 5th.
  @days %{"from" => "2026-01-05", "to" => "2026-01-06"}

  setup do
    tenant = tenant_fixture(%{timezone: "Asia/Jerusalem"})
    scope = Core.scope_for(user_fixture(tenant))

    [a, b] =
      for n <- ~w(101 102) do
        {:ok, e} = Core.create_extension(scope, %{number: n, name: "Agent #{n}"}, @actor)
        e.id
      end

    queue = fn name, target ->
      attrs = %{name: name, target_seconds: target, members: [%{extension_id: a}]}
      {:ok, q} = Core.create_queue(scope, attrs, @actor)
      q
    end

    %{
      tenant: tenant,
      scope: scope,
      a: a,
      b: b,
      support: queue.("Support", 20),
      sales: queue.("Sales", 5)
    }
  end

  # A wait of `seconds` from `at`; answered with `talk` seconds in the call records.
  defp call(c, queue_id, at, seconds, outcome, fields \\ %{}) do
    {talk, fields} = Map.pop(Map.new(fields), :talk)
    {:ok, joined, _} = DateTime.from_iso8601(at <> "Z")
    joined = %{joined | microsecond: {0, 6}}
    left = DateTime.add(joined, seconds)
    call_uuid = Ecto.UUID.generate()

    Repo.insert!(
      struct!(
        %QueueCall{
          tenant_id: c.tenant.id,
          queue_id: queue_id,
          call_uuid: call_uuid,
          joined_at: joined,
          left_at: left,
          outcome: outcome
        },
        fields
      )
    )

    if talk, do: leg(c, call_uuid, left, talk)
    {call_uuid, left}
  end

  defp leg(c, call_uuid, answered, talk) do
    at = DateTime.truncate(answered, :second)

    Repo.insert!(%Cdr{
      tenant_id: c.tenant.id,
      leg_uuid: Ecto.UUID.generate(),
      call_uuid: call_uuid,
      leg: "b",
      direction: "inbound",
      started_at: at,
      answered_at: at,
      ended_at: DateTime.add(at, talk),
      duration: talk,
      billsec: talk,
      disposition: "answered"
    })
  end

  defp pause(c, ext, reason, from, to) do
    {:ok, from, _} = DateTime.from_iso8601(from <> ".000000Z")
    to = to && elem(DateTime.from_iso8601(to <> ".000000Z"), 1)

    Repo.insert!(%AgentSession{
      tenant_id: c.tenant.id,
      extension_id: ext,
      status: "paused",
      reason: reason,
      started_at: from,
      ended_at: to
    })
  end

  defp sample(c) do
    # Just after the local midnight of the 5th, still the 4th in UTC.
    call(c, c.support.id, "2026-01-04T22:00:00", 10, "answered", %{
      agent_extension_id: c.a,
      talk: 60,
      wrapup_seconds: 10
    })

    # Late for the target; 102 (no agent any more) missed it twice, then 101 took it and passed
    # the caller on: only its own leg counts.
    {uuid, left} =
      call(c, c.support.id, "2026-01-05T08:15:00", 30, "answered", %{
        agent_extension_id: c.a,
        talk: 40,
        wrapup_seconds: 10,
        missed: [c.b, c.b]
      })

    leg(c, uuid, DateTime.add(left, 45), 300)
    call(c, c.support.id, "2026-01-05T08:30:00", 8, "abandoned")
    call(c, c.sales.id, "2026-01-06T08:30:00", 50, "overflow", %{missed: [c.a]})
    # Before and after the days.
    call(c, c.support.id, "2026-01-04T21:59:59", 5, "abandoned")
    call(c, c.support.id, "2026-01-06T22:00:00", 5, "abandoned")

    # Only the part inside the days; two short ones.
    pause(c, c.a, "lunch", "2026-01-04T21:50:00", "2026-01-04T22:05:00")
    pause(c, c.a, "lunch", "2026-01-05T10:00:00", "2026-01-05T10:01:00")
    pause(c, c.a, nil, "2026-01-05T11:00:00", "2026-01-05T11:00:30")
    pause(c, c.a, "break", "2026-01-07T11:00:00", "2026-01-07T12:00:00")
  end

  test "per queue, day, hour and agent, by the tenant's days", c do
    sample(c)
    assert {:ok, r} = Telephony.queue_report(c.scope, @days)

    assert %{
             calls: 4,
             answered: 2,
             in_time: 1,
             abandoned: 1,
             overflow: 1,
             average_answer_seconds: 20,
             average_abandon_seconds: 8,
             longest_wait_seconds: 50
           } = r.total

    assert [
             %{name: "Sales", calls: 1, overflow: 1, average_answer_seconds: nil},
             %{name: "Support", calls: 3, answered: 2, in_time: 1, longest_wait_seconds: 30}
           ] = r.queues

    assert [
             %{day: ~D[2026-01-05], answered: 2, abandoned: 1, overflow: 0},
             %{day: ~D[2026-01-06], answered: 0, abandoned: 0, overflow: 1}
           ] = r.days

    assert length(r.hours) == 24
    assert %{hour: 0, answered: 1} = Enum.at(r.hours, 0)
    assert %{hour: 10, answered: 1, abandoned: 1, overflow: 1} = Enum.at(r.hours, 10)

    assert [a, b] = r.agents
    assert %{number: "101", taken: 2, talk_seconds: 100, wrapup_seconds: 20, missed: 1} = a
    assert a.paused_seconds == 390

    assert Enum.sort_by(a.pauses, & &1.reason) == [
             %{reason: nil, count: 1, seconds: 30},
             %{reason: "lunch", count: 2, seconds: 360}
           ]

    assert %{number: "102", taken: 0, missed: 2, talk_seconds: 0, pauses: []} = b
  end

  test "callbacks: asked for, answered (the agent's call, its talk time), given up", c do
    back = %{callback_status: "answered", agent_extension_id: c.a, wrapup_seconds: 5}
    {uuid, left} = call(c, c.sales.id, "2026-01-05T08:00:00", 900, "callback_requested", back)
    placed = Ecto.UUID.generate()
    Repo.update_all(where(QueueCall, call_uuid: ^uuid), set: [callback_call_uuid: placed])
    leg(c, placed, left, 45)
    failed = %{callback_status: "failed", callback_reason: "no_answer"}
    call(c, c.sales.id, "2026-01-05T08:10:00", 40, "callback_requested", failed)

    call(c, c.sales.id, "2026-01-05T08:20:00", 30, "callback_requested",
      callback_status: "waiting"
    )

    assert {:ok, r} = Telephony.queue_report(c.scope, @days)

    assert %{
             calls: 3,
             answered: 0,
             callback_requested: 3,
             callback_answered: 1,
             callback_failed: 1,
             longest_wait_seconds: 0
           } = r.total

    assert %{taken: 1, talk_seconds: 45, wrapup_seconds: 5} = hd(r.agents)
    assert %{callback_requested: 3, answered: 0} = hd(r.days)
  end

  test "one queue; a removed queue and extension; another company sees nothing", c do
    sample(c)
    assert {:ok, r} = Telephony.queue_report(c.scope, Map.put(@days, "queue_id", c.sales.id))
    assert r.total.calls == 1
    assert [%{name: "Sales"}] = r.queues
    assert [%{number: "101", taken: 0, missed: 1}] = r.agents

    {:ok, _} = Core.delete_queue(c.scope, c.support, @actor)
    {:ok, _} = Core.delete_extension(c.scope, Core.get_extension!(c.scope, c.b), @actor)
    assert {:ok, r} = Telephony.queue_report(c.scope, @days)
    assert %{name: nil, calls: 3, in_time: nil} = List.last(r.queues)
    assert %{number: nil, missed: 2} = List.last(r.agents)

    other = Core.scope_for(user_fixture(tenant_fixture()))

    assert {:ok, %{total: %{calls: 0}, agents: [], queues: []}} =
             Telephony.queue_report(other, @days)

    assert {:error, _} = Telephony.queue_report(other, %{"queue_id" => c.sales.id})
  end

  test "a pause going on counts until now; no filters: the last 7 days", c do
    from = DateTime.utc_now() |> DateTime.add(-90) |> DateTime.truncate(:second)
    pause(c, c.a, "lunch", from |> DateTime.to_iso8601() |> String.trim_trailing("Z"), nil)
    assert {:ok, r} = Telephony.queue_report(c.scope, %{"from" => ""})
    assert Date.diff(r.to, r.from) == 6
    assert [%{pauses: [%{seconds: s}]}] = r.agents
    assert s in 90..95
  end

  test "filters that make no sense", c do
    for f <- [
          %{"from" => "2026-01-06", "to" => "2026-01-05"},
          %{"from" => "2024-01-01", "to" => "2026-01-05"},
          %{"from" => "yesterday"},
          %{"queue_id" => "x"}
        ],
        do: assert({:error, _} = Telephony.queue_report(c.scope, f))
  end

  describe "for a tenant admin" do
    setup c do
      {conn, admin} = signed_in(c.conn, user_fixture(c.tenant))
      sample(c)
      %{conn: conn, admin: admin}
    end

    test "the page: figures, filters, a wrong range", c do
      {:ok, view, _} = live(c.conn, ~p"/app/queues/reports?#{@days}")
      assert has_element?(view, "#stat-calls", "4")
      assert has_element?(view, "#stat-in-time", "25%")
      assert has_element?(view, "#queue-#{c.support.id}", "33%")
      assert has_element?(view, "#agent-#{c.a}", "1:40")
      assert has_element?(view, "#agent-#{c.a}", "Paused: lunch")

      assert has_element?(
               view,
               "#by-hour [aria-label='10:00: Answered 1, Hung up waiting 1, Waited too long 1, Asked for a call back 0']"
             )

      view |> form("#report-filter", f: %{queue_id: c.sales.id}) |> render_change()
      assert has_element?(view, "#stat-calls", "1")
      refute has_element?(view, "#queue-#{c.support.id}")

      # Longer than two months: by week.
      view |> element("#last-90") |> render_click()
      assert has_element?(view, "#by-day", "Calls by week")

      {:error, {_, %{to: to}}} =
        live(c.conn, ~p"/app/queues/reports?from=2026-02-01&to=2026-01-01")

      assert to == "/app/queues/reports"
    end

    test "CSV of the queues and of the agents; not for a user", c do
      export = fn conn, part ->
        get(conn, ~p"/app/queues/reports/export?#{Map.put(@days, "part", part)}")
      end

      conn = export.(c.conn, "queues")

      assert [~s(attachment; filename="queues-2026-01-05-2026-01-06.csv")] =
               get_resp_header(conn, "content-disposition")

      assert [
               "name,calls,answered,in_time," <> _,
               "Sales,1,0,0,5,0,1,,,50,0,0,0",
               "Support,3,2,1,20,1,0,20,8,30,0,0,0",
               ""
             ] =
               conn |> response(200) |> String.split("\r\n")

      assert [head, "101,Agent 101,2,100,20,1,390,0,360,0,0,0,30", "102," <> _, ""] =
               c.conn |> export.("agents") |> response(200) |> String.split("\r\n")

      assert head =~ "paused_lunch_seconds"

      # The company's list changed: its columns, and the reasons used in those days.
      {:ok, _} = Core.save_call_settings(c.scope, %{pause_reasons: ["School run"]}, @actor)
      [head | _] = c.conn |> export.("agents") |> response(200) |> String.split("\r\n")
      assert head =~ "paused_School run_seconds" and head =~ "paused_lunch_seconds"
      refute head =~ "paused_meeting_seconds"
      assert c.conn |> export.("x") |> response(404)

      {conn, _} = signed_in(build_conn(), user_fixture(c.tenant, "tenant_user"))
      assert conn |> export.("queues") |> response(404)
    end

    test "the API", c do
      conn =
        put_req_header(
          build_conn(),
          "authorization",
          "Bearer " <> api_token_fixture(c.scope, ["read"])
        )

      assert %{
               "data" => %{"total" => %{"calls" => 4}, "from" => "2026-01-05", "agents" => [_, _]}
             } =
               conn |> get("/v1/queues/report", @days) |> json_response(200)

      assert conn |> get("/v1/queues/report", %{from: "x"}) |> json_response(400)
    end
  end
end
