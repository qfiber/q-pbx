defmodule QPBX.Web.QueueLiveTest do
  @moduledoc "The wallboard: callers waiting and agents by state, on the page and by the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Telephony}
  alias QPBX.Telephony.{Cache, Calls, Queues}

  @actor {:system, "test"}

  setup :sign_in_tenant_admin

  setup %{scope: s} do
    start_supervised!(Queues)
    Cache.clear()

    exts =
      for n <- ~w(101 102 103 104) do
        {:ok, e} = Core.create_extension(s, %{number: n, name: "Agent #{n}"}, @actor)
        e.id
      end

    members = Enum.map(exts, &%{extension_id: &1})

    {:ok, q} =
      Core.create_queue(s, %{name: "Support", members: members, wrapup_seconds: 60}, @actor)

    %{q: q, exts: exts}
  end

  # A stand-in call process waiting in the queue since `ago` seconds.
  defp caller(c, number, ago) do
    test = self()
    call_id = Ecto.UUID.generate()
    since = DateTime.add(DateTime.utc_now(), -ago)
    info = %{call_id: call_id, caller: number, since: since}

    pid =
      spawn_link(fn ->
        {:ok, _} = Queues.join(c.q, c.tenant.id, info)
        send(test, :joined)
        loop(c.q.id)
      end)

    # The first join loads the company from the database: slow on a busy machine.
    assert_receive :joined, 5_000
    {pid, call_id}
  end

  defp loop(qid) do
    receive do
      {:answered, ext} -> Queues.answered(qid, ext)
      {:in_use, ext} -> Calls.mark_in_use(ext)
      :hang_up -> exit(:normal)
      _ -> :ok
    end

    loop(qid)
  end

  defp states(c),
    do: Map.new(Telephony.queue_live(c.scope, c.q.id).agents, &{&1.number, &1.state})

  test "callers and agents by state, followed on the page without a reload", c do
    [a, _b, d, e] = c.exts
    {:ok, _} = Core.set_agent_status(c.scope, d, %{status: "paused", reason: "lunch"}, @actor)
    {:ok, _} = Core.set_agent_status(c.scope, e, %{status: "logged_out"}, @actor)
    Cache.clear()

    {:ok, view, _} = live(c.conn, ~p"/app/queues/#{c.q.id}/live")
    assert has_element?(view, "#no-callers")
    assert has_element?(view, "#stat-available", "2")

    {p1, _} = caller(c, "0501111111", 75)
    {_p2, _} = caller(c, "0502222222", 10)
    {_p3, id3} = caller(c, nil, 5)

    live = Telephony.queue_live(c.scope, c.q.id)
    assert %{waiting: 3} = live
    assert live.longest_wait_seconds in 75..77

    assert [%{caller: "0501111111", ringing: true}, %{ringing: true}, %{call_id: ^id3} = last] =
             live.callers

    refute last.ringing

    assert %{"101" => "ringing", "102" => "ringing", "103" => "paused", "104" => "logged_out"} =
             states(c)

    send(view.pid, :tick)
    assert has_element?(view, "#stat-waiting", "3")
    assert has_element?(view, "#stat-longest", "1:1")
    assert has_element?(view, "#callers", "0501111111")
    assert has_element?(view, "#agent-#{a} span", "Ringing")
    assert has_element?(view, "#agent-#{d} span", "Paused: lunch")

    # Answered: out of the waiting, its agent on a call.
    send(p1, {:answered, a})
    wait_for(fn -> states(c)["101"] == "on_call" end)
    send(view.pid, :tick)
    assert has_element?(view, "#stat-waiting", "2")
    assert has_element?(view, "#agent-#{a} span", "On a call")
  end

  test "an agent's state through a call: ringing, on a call, resting; busy with another call",
       c do
    [a, b | _] = c.exts
    {p, _} = caller(c, "0501111111", 1)
    assert %{"101" => "ringing", "102" => "available"} = states(c)
    send(p, {:answered, a})
    wait_for(fn -> states(c)["101"] == "on_call" end)

    assert %{waiting: 0, longest_wait_seconds: 0, callers: []} =
             Telephony.queue_live(c.scope, c.q.id)

    # 102 on a call of its own, even paused: still on a call.
    {:ok, _} = Core.set_agent_status(c.scope, b, %{status: "paused"}, @actor)
    Cache.clear()
    send(p, {:in_use, b})
    wait_for(fn -> states(c)["102"] == "on_call" end)

    send(p, :hang_up)
    wait_for(fn -> states(c)["101"] == "wrapup" end)
    wait_for(fn -> states(c)["102"] == "paused" end)
  end

  test "the admin changes a status on the page", c do
    [a | _] = c.exts
    {:ok, view, _} = live(c.conn, ~p"/app/queues/#{c.q.id}/live")
    view |> element("#agent-form-#{a}") |> render_change(%{"status" => "paused:lunch"})
    assert %{status: "paused", reason: "lunch"} = Core.get_agent(c.scope, a)
    Cache.clear()
    send(view.pid, :tick)
    assert has_element?(view, "#agent-#{a} span", "Paused: lunch")
  end

  test "the API; another organization's queue is not found", c do
    {_p, id} = caller(c, "0501111111", 3)
    token = api_token_fixture(c.scope, ["read"])
    conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)

    assert %{
             "data" =>
               %{"waiting" => 1, "callers" => [%{"call_id" => ^id, "ringing" => true}]} = d
           } =
             conn |> get("/v1/queues/#{c.q.id}/live") |> json_response(200)

    assert [%{"number" => "101", "state" => "ringing", "status" => "available"} | _] = d["agents"]

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    token = api_token_fixture(other, ["read"])
    conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)
    assert_error_sent 404, fn -> get(conn, "/v1/queues/#{c.q.id}/live") end
  end

  defp wait_for(fun, n \\ 100) do
    cond do
      fun.() -> :ok
      n == 0 -> flunk("not within 5 seconds")
      true -> Process.sleep(50) && wait_for(fun, n - 1)
    end
  end
end
