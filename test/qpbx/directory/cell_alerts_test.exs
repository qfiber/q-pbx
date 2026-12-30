defmodule QPBX.Directory.CellAlertsTest do
  @moduledoc "A cell's alerts of no company on the directory, and a cell that is silent (#9, G-7)."
  use QPBX.Web.ConnCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.CellAlertsHelpers
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Directory.{Cell, Membership, Watch}
  alias QPBX.Notify.{AlertEmail, Alerts}
  alias QPBX.Notify.Alerts.Channel
  alias QPBX.Web.{CellHistory, CellPage}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    {:ok, admin: platform_admin_fixture(), a: cell("a")}
  end

  describe "a silent cell" do
    test "is an alert after the platform's minutes, once, and over when it is back", %{a: a} do
      cell("b")
      silent_for(a, 9 * 60)
      look()
      assert alerts() == []

      silent_for(a, 10 * 60)
      look()
      look()

      assert [%{kind: "cell_silent", severity: "critical", state: "open", count: 1} = alert] =
               alerts()

      assert alert.title == "Cell not heard of: a"
      assert alert.message =~ "for 10 minutes"

      silent_for(a, -1)
      look()
      assert [%{state: "resolved"}] = alerts()
    end

    test "is over when the cell is removed; one only invited is never silent", %{a: a} do
      silent_for(a, 3600)
      look()
      assert [%{state: "open"}] = alerts()
      {:ok, _} = Directory.remove_cell("a", @actor)
      {:ok, _, _} = Directory.invite_cell(%{name: "new", address: "https://new.test"}, @actor)
      look()
      assert [%{state: "resolved"}] = alerts()
    end

    test "the minutes count from the directory's own start, and from when it could look again", %{
      a: a
    } do
      silent_for(a, 3600)
      now = DateTime.utc_now()
      assert {since, ^now} = Watch.look({ago(300), ago(30)}, now)
      assert DateTime.diff(now, since) == 300
      # Its database was away, or the machine stood still.
      assert Watch.look({ago(3600), ago(600)}, now) == {now, now}
      assert alerts() == []
      Watch.look({ago(601), ago(30)}, now)
      assert [%{kind: "cell_silent"}] = alerts()
    end

    test "how long is the platform's, on the directory only and not copied", %{a: a} do
      {:ok, _} = Core.update_platform_limits(%{directory_silent_minutes: 5}, @actor)
      silent_for(a, 5 * 60)
      look()
      assert [_] = alerts()
      assert {:error, _} = Core.update_platform_limits(%{directory_silent_minutes: 2}, @actor)
      refute Map.has_key?(DirectoryNginx.content()["platform_limits"], "directory_silent_minutes")
    end

    test "nothing runs, and no such limit is shown, on an installation that is no directory", %{
      conn: conn,
      admin: admin
    } do
      conn = signed_in_conn(conn, admin)
      field = "input[name='platform_limits[directory_silent_minutes]']"
      {:ok, view, _} = live(conn, ~p"/platform/limits")
      assert has_element?(view, field)

      DirectoryNginx.cell()
      assert Watch.start_link(nil) == :ignore
      {:ok, view, _} = live(conn, ~p"/platform/limits")
      refute has_element?(view, field)
    end
  end

  describe "a cell's alerts on the directory" do
    test "are its own, named with the cell, to every admin, shared recipient and webhook; over when the cell says so",
         %{a: a, admin: admin} do
      for {kind, address} <- [
            {"email", "it@example.com"},
            {"webhook", "https://hooks.example.com"}
          ] do
        Repo.insert!(%Channel{kind: kind, address: address, categories: ["health"], secret: "s"})
      end

      disk = said("health:disk", %{"severity" => "critical"})
      told(a, [disk])
      look()

      assert [%{state: "open", severity: "critical", category: "health", count: 1} = alert] =
               alerts()

      assert alert.title == "Cell a: Disk space low"
      assert alert.message == "Cell a says: 93% used"
      assert {title, message} = Notify.alert_text(alert, "ar")
      assert message =~ "93%"
      assert title =~ "مساحة القرص"
      assert [_] = notices("portal", admin)
      assert [_] = notices("email", admin)
      assert [_, _] = notices("email")
      assert [_] = notices("webhook")

      told(a, [])
      assert [%{state: "resolved"}] = alerts()
      assert [_, %{event: "resolved"}] = notices("email", admin)
    end

    test "keep to the admin's own choices", %{a: a, admin: admin} do
      {:ok, _} = Notify.save_my_preference(admin, %{channels: %{"health" => ["portal"]}})
      told(a, [said("health:disk")])
      assert [_] = notices("portal", admin)
      assert notices("email", admin) == []
    end

    test "a removed cell's are over; a silent one's stay", %{a: a} do
      told(a, [said("health:disk")])
      silent_for(a, 3600)
      look()
      assert [{"disk", "open"}, {_, "open"}] = states()
      {:ok, _} = Directory.remove_cell("a", @actor)
      look()
      assert [{"disk", "resolved"}, {_, "resolved"}] = states()
    end

    test "one that opens and closes all the time is told once in the repeat time", %{
      a: a,
      admin: admin
    } do
      for _ <- 1..10 do
        told(a, [said("health:disk")])
        told(a, [])
      end

      assert [{"disk", "resolved"}] = states()
      assert [_, _] = notices("email", admin)

      # Open to stay: shown at once, told once that time is over.
      again = said("health:disk")
      told(a, [again])
      assert [{"disk", "open"}] = states()
      assert [_, _] = notices("email", admin)
      earlier(16)
      told(a, [again])
      told(a, [again])
      assert [{"disk", "open"}] = states()
      assert [_, _, %{event: "raised"}] = notices("email", admin)
    end

    test "at most twenty at once and in an hour, and another cell's emails go on", %{
      a: a,
      admin: admin
    } do
      b = cell("b")
      told(a, for(n <- 1..30, do: said("x#{n}")))
      assert length(alerts()) == 20
      told(a, for(n <- 31..50, do: said("x#{n}")))
      assert length(alerts()) == 20
      assert Enum.all?(states(), &(elem(&1, 1) == "resolved"))
      sent = &Enum.count(notices("email", admin), fn n -> n.status == &1 end)
      assert sent.("skipped") == 20

      told(b, [said("health:disk")])
      {:ok, _} = Alerts.raise(%{kind: "disk", key: "health:disk", title: "Own", message: "m"})
      assert sent.("skipped") == 20
      assert sent.("pending") == 22

      earlier(61)
      told(a, for(n <- 31..50, do: said("x#{n}")))
      assert Enum.count(alerts(), &(&1.state == "open" and &1.key =~ a.id)) == 20
    end

    test "what goes on happening is told again by the directory's own repeat rule", %{
      a: a,
      admin: admin
    } do
      crash = said("crash:X", %{"kind" => "crash_loop"})
      told(a, [crash])
      told(a, [%{crash | "count" => 5}])
      assert [%{count: 5}] = alerts()
      assert [_] = notices("email", admin)
      earlier(16)
      told(a, [%{crash | "count" => 7}])
      told(a, [%{crash | "count" => 7}])
      assert [%{count: 7}] = alerts()
      assert [_, %{event: "repeated"}] = notices("email", admin)
      # Acknowledged there: the cell counts no more.
      told(a, [crash])
      assert [%{count: 7, state: "open"}] = alerts()
    end

    test "a notice, and one over within a heartbeat, are told once", %{a: a, admin: admin} do
      updates = said("server_updates", %{"open" => false, "notice" => true})
      short = said("health:freeswitch", %{"open" => false, "severity" => "critical"})
      for _ <- 1..3, do: told(a, [updates, short])
      earlier(16)
      told(a, [updates, short])

      assert [%{kind: "cell_notice", state: "resolved"}, %{kind: "cell_alert", state: "resolved"}] =
               alerts()

      assert ["raised", "raised", "resolved"] =
               admin |> then(&notices("email", &1)) |> Enum.map(& &1.event) |> Enum.sort()
    end

    test "what is no alert is left out, texts are one line and cut", %{a: a} do
      good = said("k", %{"category" => "of a newer release", "raised_at" => 1})
      long = String.duplicate("x", 5_000)
      texts = %{"en" => ["T\u{0}\nT" <> long, "M\r\nBcc: x\u{202e}" <> long], "xx" => "?"}

      bad = [
        "x",
        %{},
        Map.delete(good, "id"),
        %{good | "id" => "x"},
        %{good | "key" => 1},
        %{good | "severity" => "deadly"},
        %{good | "count" => 0},
        %{good | "count" => 1.5},
        %{good | "open" => "yes"},
        %{good | "texts" => %{"ar" => ["a", "b"]}},
        %{good | "texts" => %{"en" => "x"}},
        %{good | "texts" => %{"en" => ["x", 1]}}
      ]

      for alerts <- [nil, "x", %{}, bad], do: told(a, alerts)
      assert alerts() == []

      told(a, bad ++ [%{good | "key" => long, "texts" => texts}, good])
      assert [first, second] = Enum.sort_by(alerts(), &byte_size(&1.key), :desc)
      assert "Cell a: T T" <> _ = first.title
      assert "Cell a says: M Bcc: x x" <> _ = first.message
      assert String.length(first.title) <= 160 and String.length(first.message) <= 1_013
      assert first.category == "operations"
      assert second.title == "Cell a: Disk space low"
    end

    test "one cell that cannot be followed holds up no other", %{a: a} do
      b = cell("b")
      bad = [%{"key" => "k", "open" => true}]
      Repo.update_all(from(c in Cell, where: c.id == ^a.id), set: [alerts: bad])
      told(b, [said("health:disk")])
      assert [%{title: "Cell b: Disk space low"}] = alerts()
    end

    test "is acknowledged in its cell only, where the pages and the email lead", %{
      a: a,
      admin: admin,
      conn: conn
    } do
      told(a, [said("health:disk")])
      [alert] = alerts()
      scope = Core.scope_for(admin)
      assert Notify.acknowledge_alert(scope, alert.id, admin) == {:error, :in_its_cell}
      assert Notify.resolve_alert(scope, alert.id, admin) == {:error, :in_its_cell}

      email = AlertEmail.build(hd(notices("email", admin)), alert, "secret")
      assert email.text_body =~ "/platform/alerts/#{alert.id}"
      refute email.text_body =~ "/alerts/ack/"

      conn = signed_in_conn(conn, admin)
      [notice] = notices("portal", admin)

      its_page =
        "/platform/cells/a/open?" <> URI.encode_query(id: alert.data["id"], page: "alert")

      {:ok, view, _} = live(conn, ~p"/platform/alerts/#{alert.id}")
      assert has_element?(view, "#open-cell[href='#{its_page}']")
      refute has_element?(view, "#acknowledge")
      refute has_element?(view, "#resolve")

      for {path, id, shown} <- [
            {~p"/platform/alerts", alert.id, alert.id},
            {~p"/platform/notifications", notice.id, notice.id}
          ] do
        {:ok, view, _} = live(conn, path)
        assert has_element?(view, "#cell-#{shown}[href='#{its_page}']")
        refute has_element?(view, "#ack-#{id}")
      end

      page = conn |> post(its_page) |> html_response(200)
      assert page =~ "https://a.test/enter#pass="
      its_path = "/platform/alerts/" <> alert.data["id"]
      assert CellPage.known?("platform_admin", its_path)
    end

    test "the alert that counts those not shown leads to the cell's list", %{
      a: a,
      admin: admin,
      conn: conn
    } do
      told(a, [], [Ecto.UUID.generate()])
      assert [%{kind: "cell_more"} = alert] = alerts()
      {:ok, view, _} = live(signed_in_conn(conn, admin), ~p"/platform/alerts/#{alert.id}")
      assert has_element?(view, "#open-cell[href='/platform/cells/a/open?page=alerts']")
      assert {:ok, "/platform/alerts"} = CellPage.to("platform_admin", "alerts", nil)
    end

    test "is on the page of all cells' alerts once, from the cell", %{a: a} do
      silent_for(a, 1_200)
      alerts = [said("health:disk"), said("os", %{"open" => false, "notice" => true})]
      told(a, alerts, [hd(alerts)["id"], Ecto.UUID.generate()])

      assert ~w(cell_alert cell_more cell_notice cell_silent) =
               alerts() |> Enum.map(& &1.kind) |> Enum.sort()

      {:ok, %{rows: rows}} = CellHistory.answer("alerts", %{"limit" => 100})
      assert [%{texts: %{"en" => ["Cell not heard of: a", _]}}] = rows
    end
  end

  describe "in a cell" do
    setup do
      tenant = DirectoryNginx.older(&tenant_fixture/0)
      DirectoryNginx.join()
      {:ok, tenant: tenant}
    end

    test "it tells its open alerts of no company, the most serious first, the notices of a day and what was just over",
         %{tenant: tenant} do
      raise_here("disk", "disk")
      raise_here("trunk_down", "theirs", %{tenant_id: tenant.id})
      raise_here("test", "test")
      raise_here("login_new_ip", "a person's")
      raise_here("cell_alert", "of another cell")
      raise_here("os_updates", "updates")
      raise_here("service_down", "db")
      crash = raise_here("crash_loop", "crash")
      raise_here("crash_loop", "crash")
      raise_here("disk", "disk")
      over = raise_here("service_down", "over")
      {:ok, _} = Alerts.resolve(over, "t")

      assert [
               {"crash", 2, true},
               {"db", 1, true},
               {"disk", 1, true},
               {"over", 1, false},
               {"updates", 1, false}
             ] =
               for(a <- Notify.alerts_for_directory(), do: {a.key, a.count, a.open})
               |> Enum.sort_by(fn {key, _, open} -> {not open, key} end)

      # Of one severity the open ones first.
      assert [_, _, %{key: "over"}, %{key: "disk"}, %{key: "updates"}] =
               Notify.alerts_for_directory()

      {:ok, _} = crash |> Repo.reload!() |> Alerts.acknowledge("t")

      assert %{count: 1, open: true} =
               Enum.find(Notify.alerts_for_directory(), &(&1.key == "crash"))

      earlier(4)
      refute Enum.any?(Notify.alerts_for_directory(), &(&1.key == "over"))
      assert Enum.any?(Notify.alerts_for_directory(), &(&1.key == "updates"))
      for n <- 1..30, do: raise_here("service_down", "s#{n}")
      assert length(Notify.alerts_for_directory()) == 20
    end

    test "its words keep the direction of their values where they need it, the same way in the heartbeat and on the pages" do
      title = {"Service down: %{service}", %{service: "x"}}
      told = QPBX.Notify.AlertText.put(%{}, title, title)
      raise_here("service_down", "db", told)
      [%{texts: texts}] = Notify.alerts_for_directory()
      read = Directory.texts(texts)
      assert read["en"] == ["Service down: x", "Service down: x"]
      value = <<0x2068::utf8, "x", 0x2069::utf8>>
      assert [title, title] = read["ar"]
      assert title =~ value
      assert Directory.texts(read) == read
      {:ok, %{rows: [row]}} = CellHistory.answer("alerts", %{"limit" => 9})
      assert row.texts == read
    end

    test "over HTTPS the directory takes them, and from then on tells its people itself", %{
      admin: own
    } do
      theirs = copied()
      raise_here("disk", "disk")
      # Before the directory said it takes them.
      assert [_] = notices("email", theirs)

      :ok = Membership.beat()
      assert Core.directory_tells_alerts?()

      assert [%{alerts: [%{"key" => "disk", "open" => true, "texts" => %{"ar" => _}}]}] =
               Repo.all(from c in Cell, where: c.name == "here", select: %{alerts: c.alerts})

      raise_here("service_down", "db")
      assert [_] = notices("email", theirs)
      # The list in the cell has it, and the cell's own admins hear as before.
      assert [_, _] = notices("portal", theirs)
      assert [_, _] = notices("email", own)
    end

    test "alerts of a company, of a person and tests are the cell's to tell", %{tenant: tenant} do
      theirs = copied()
      :ok = Membership.beat()
      raise_here("trunk_down", "t", %{tenant_id: tenant.id})
      person = %{"account_type" => "platform_admin", "account_id" => theirs.id}
      raise_here("login_new_ip", "l", %{data: person})
      raise_here("test", "x", %{severity: "warning"})
      assert length(notices("email", theirs)) == 3
    end

    test "an older directory, one out of reach for minutes, or none any more: the cell tells them" do
      theirs = copied()
      :ok = Membership.beat()
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      :ok = Membership.beat()
      disk = raise_here("disk", "disk")
      assert notices("email", theirs) == []

      # Away for longer: also what was left to it meanwhile, once.
      over = raise_here("disk", "over")
      {:ok, _} = Alerts.resolve(over, "t")
      long_ago = 200 |> ago() |> DateTime.truncate(:second)
      Repo.update_all(Membership, set: [last_success_at: long_ago])
      jobs = raise_here("queue_backlog", "jobs")
      assert [%{event: "raised"}] = notices("email", theirs)
      for _ <- 1..2, do: Membership.beat()
      assert [jobs.id, disk.id] == for(n <- notices("email", theirs), do: n.alert_id)
      {:ok, _} = Alerts.resolve(disk, "t")
      assert [_, _, %{event: "resolved"}] = notices("email", theirs)

      DirectoryNginx.cell_at(nil, fn _ -> %{} end)
      :ok = Membership.beat()
      assert_received {:heartbeat, %{"alerts" => [%{"key" => "jobs"} | _]}}
      refute Core.directory_tells_alerts?()
      raise_here("service_down", "db")
      assert [_, _, _, _] = notices("email", theirs)

      Repo.update_all(Membership, set: [tells_alerts: true])
      {:ok, _} = Directory.leave(@actor)
      refute Core.directory_tells_alerts?()
    end
  end
end
