defmodule QPBX.Directory.CellAlertsLimitsTest do
  @moduledoc "How much of a cell's alerts is told on the directory, in which words, and for how long they are kept (#9, G-7)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import QPBX.CellAlertsHelpers
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Directory.{Membership, Watch}
  alias QPBX.Notify.{AlertEmail, CellAlerts}
  alias QPBX.Notify.Alerts.{Alert, Channel, Notification}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    {:ok, admin: platform_admin_fixture(), a: cell("a")}
  end

  defp critical(key, more \\ %{}), do: said(key, Map.merge(%{"severity" => "critical"}, more))
  defp sent(admin), do: Enum.count(notices("email", admin), &(&1.status == "pending"))
  defp ids(alerts), do: Enum.map(alerts, & &1["id"])
  defp more, do: Repo.one(from a in Alert, where: a.kind == "cell_more" and a.state != "resolved")

  test "small alerts never hold up a serious one, nor its email", %{a: a, admin: admin} do
    for n <- 1..30, do: told(a, [said("w#{n}")])
    assert length(alerts()) == 20
    assert sent(admin) == 20

    told(a, [critical("db")])

    assert %{state: "open", severity: "critical"} =
             Enum.find(alerts(), &String.ends_with?(&1.key, ":db"))

    assert sent(admin) == 21
  end

  test "information does not count for a warning", %{a: a} do
    Repo.insert!(%Channel{
      kind: "email",
      address: "it@example.com",
      categories: ["health"],
      secret: "s"
    })

    for n <- 1..20, do: told(a, [said("i#{n}", %{"severity" => "info"})])
    told(a, [said("disk")])
    assert %{state: "open"} = Enum.find(alerts(), &String.ends_with?(&1.key, ":disk"))
    disk = Enum.find(alerts(), &String.ends_with?(&1.key, ":disk"))
    mails = Enum.filter(notices("email"), &(&1.address == "it@example.com"))
    assert [%{status: "pending"}] = Enum.filter(mails, &(&1.alert_id == disk.id))
    assert Enum.count(mails, &(&1.status == "pending")) == 21
  end

  test "critical ones have a limit of their own", %{a: a, admin: admin} do
    # A real outage: all a cell tells at once, over, and back.
    outage = for n <- 1..20, do: critical("c#{n}")
    told(a, outage)
    told(a, [])
    earlier(6)
    told(a, outage)
    assert sent(admin) == 60

    # One that opens others all the time.
    for m <- 1..5, do: told(a, for(n <- 1..20, do: critical("m#{m}.#{n}")))
    assert Enum.count(alerts(), &(&1.key =~ ":m")) == 20
    assert sent(admin) == 60
  end

  test "a critical one that comes back is open at once, and told within minutes", %{
    a: a,
    admin: admin
  } do
    told(a, [critical("db")])
    told(a, [])
    assert sent(admin) == 2
    again = critical("db")
    told(a, [again])
    assert [%{state: "open"}] = alerts()
    assert sent(admin) == 2
    earlier(5)
    told(a, [again])
    told(a, [again])
    assert [%{state: "open"}] = alerts()
    assert ["raised", "resolved", "raised"] = Enum.map(notices("email", admin), & &1.event)

    # All the time: nobody hears of what came and went meanwhile.
    for _ <- 1..10, do: told(a, []) && told(a, [critical("db")])
    assert sent(admin) == 4
  end

  test "one that turns critical is told as such", %{a: a, admin: admin} do
    told(a, [said("disk")])
    told(a, [critical("disk")])
    assert [%{state: "open", severity: "critical"}] = alerts()
    assert sent(admin) == 2
  end

  test "of more than twenty open ones none is over before its cell says so, and the rest is counted",
       %{a: a, admin: admin} do
    first = for n <- 1..5, do: said("first#{n}")
    told(a, first, ids(first))
    others = for n <- 1..20, do: critical("c#{n}")
    told(a, others, ids(others ++ first))
    assert length(alerts()) == 25
    assert Enum.all?(alerts(), &(&1.state == "open"))
    assert more() == nil

    unseen = for n <- 1..3, do: said("unseen#{n}")
    told(a, others, ids(others ++ first ++ unseen))
    # As severe as the last one told in full, at most.
    assert %{severity: "critical", title: "More open alerts in cell a", message: "3 more" <> _} =
             more()

    mail = sent(admin)
    told(a, others, ids(others ++ first ++ tl(unseen)))
    assert "2 more" <> _ = more().message
    assert sent(admin) == mail
    assert Notify.resolve_alert(Core.scope_for(admin), more().id, admin) == {:error, :in_its_cell}

    told(a, others, ids(others ++ tl(first)))
    assert more() == nil
    assert %{state: "resolved"} = Enum.find(alerts(), &(&1.key =~ "first1"))
    assert %{state: "open"} = Enum.find(alerts(), &(&1.key =~ "first2"))
  end

  test "those too many for an hour are counted too", %{a: a} do
    for n <- 1..20, do: told(a, [said("w#{n}")])
    late = said("late")
    told(a, [late], ids([late]))
    assert %{severity: "warning", message: "1 more" <> _} = more()
  end

  test "more open ones than a cell can list: what is not listed is unknown", %{a: a} do
    told(a, [said("disk")])
    told(a, [], for(_ <- 1..2_500, do: Ecto.UUID.generate()))
    assert %{state: "open"} = Enum.find(alerts(), &(&1.key =~ "disk"))
    assert "2000 more" <> _ = more().message
  end

  test "one not named for a day by a cell with more than it can list is over", %{a: a} do
    full = for _ <- 1..2_000, do: Ecto.UUID.generate()
    named = said("named")
    told(a, [said("gone"), named], full)
    earlier(23 * 60)
    told(a, [], [named["id"] | tl(full)])
    assert Enum.all?(alerts(), &(&1.state == "open"))
    earlier(2 * 60)
    told(a, [], [named["id"] | tl(full)])
    told(a, [], full)
    assert %{state: "resolved"} = Enum.find(alerts(), &(&1.key =~ "gone"))
    assert %{state: "open"} = Enum.find(alerts(), &(&1.key =~ "named"))
  end

  test "at most 200 of a cell are open here, the rest is counted", %{a: a} do
    full = for _ <- 1..2_000, do: Ecto.UUID.generate()

    for r <- 1..12 do
      told(a, for(n <- 1..20, do: critical("r#{r}.#{n}")), full)
      earlier(61)
    end

    open = Enum.filter(alerts(), &(&1.state == "open"))
    assert Enum.count(open, &(&1.kind == "cell_alert")) == 200
    assert more().severity == "critical"

    # What is over makes room, and one over before comes back only then.
    [first | _] = Enum.filter(open, &(&1.kind == "cell_alert"))
    told(a, [], [first.data["id"]])
    told(a, [critical("late")])
    assert %{state: "open"} = Enum.find(alerts(), &(&1.key =~ "late"))
  end

  test "200 small ones open hold up no critical one", %{a: a} do
    for r <- 1..11 do
      told(
        a,
        for(n <- 1..20, do: said("r#{r}.#{n}")),
        for(_ <- 1..2_000, do: Ecto.UUID.generate())
      )

      earlier(61)
    end

    told(a, [critical("db"), said("late")])

    keys =
      for a <- alerts(), a.kind == "cell_alert", do: a.key |> String.split(":") |> List.last()

    assert length(keys) == 201
    assert "db" in keys and "late" not in keys
  end

  test "more open ones are as severe as those that could not be read, or as the last of the list allows",
       %{a: a} do
    disk = said("disk")
    told(a, [disk, %{"id" => "bad"}], ids([disk, said("bad")]))
    assert more().severity == "critical"
    told(a, [disk], ids([disk]))
    assert more() == nil

    b = cell("b")
    list = for n <- 1..20, do: critical("c#{n}", %{"open" => n < 20})
    told(b, list, ids(Enum.take(list, 19) ++ [said("unlisted")]))
    assert more().severity == "warning"
  end

  test "one that comes and goes within the time it waits is not counted as another", %{
    a: a,
    admin: admin
  } do
    told(a, [critical("db")])

    for _ <- 1..3 do
      told(a, [], [])
      # Twice between two heartbeats.
      for _ <- 1..2,
          do:
            (
              db = critical("db")
              told(a, [db], ids([db]))
            )
    end

    assert more() == nil
    assert [%{kind: "cell_alert", state: "open"}] = alerts()
    assert sent(admin) == 2
  end

  test "one lowered meanwhile still counts as what it was", %{a: a, admin: admin} do
    for r <- 1..6 do
      for severity <- ~w(critical info) do
        told(a, for(n <- 1..20, do: said("r#{r}.#{n}", %{"severity" => severity})))
        told(a, [])
      end
    end

    assert Enum.count(notices("portal", admin), &(&1.event == "raised")) == 60
    assert sent(admin) == 60
  end

  test "a directory that starts again does not take a silent cell for back", %{a: a} do
    silent_for(a, 3600)
    look()
    assert [%{state: "open"}] = alerts()
    Watch.look({ago(10), ago(10)}, DateTime.utc_now())
    assert [%{state: "open"}] = alerts()
    silent_for(a, -1)
    Watch.look({ago(10), ago(10)}, DateTime.utc_now())
    assert [%{state: "resolved"}] = alerts()
  end

  test "a heartbeat without alerts, of an older release, says nothing about them", %{a: a} do
    told(a, [said("disk")], [])
    {:ok, []} = Directory.heartbeat(a, %{})
    look()
    assert [%{state: "open"}] = alerts()
    {:ok, []} = Directory.heartbeat(a, %{"alerts" => [], "open_alerts" => []})
    look()
    assert [%{state: "resolved"}] = alerts()
  end

  test "values keep their direction in Arabic, and English has no marks", %{a: a} do
    value = "\u{2068}93\u{2069}"

    texts = %{
      "en" => ["Disk #{value}% full", "On #{value}\u{202e}"],
      "ar" => ["ممتلئ #{value}", "\u{2069}قيمة \u{2068}93"]
    }

    told(a, [said("disk", %{"texts" => texts})])
    [alert] = alerts()
    assert alert.title == "Cell a: Disk 93% full"
    assert {"Cell a: Disk 93% full", "Cell a says: On 93" <> _} = Notify.alert_text(alert, "en")

    {title, message} = Notify.alert_text(alert, "ar")
    assert title =~ value
    assert message =~ "قيمة \u{2068}93\u{2069}"

    for text <- [title, message],
        do: assert(count(text, "\u{2068}") == count(text, "\u{2069}"))
  end

  defp count(text, mark), do: length(String.split(text, mark)) - 1

  test "a cell's links are no links nor buttons, in any language", %{a: a, admin: admin} do
    for {message, n} <-
          Enum.with_index([
            "https://portal.evil.test/platform/login",
            "Sign in again: HTTPS://evil.test/x",
            "\u{2068}https://evil.test\u{2069}",
            "https:\u{2068}//evil.test/a\u{2069}",
            "https:\u{202e}//evil.test/a",
            "www.evil.test/x mailto:x@evil.test",
            "https:/evil.test https:evil.test",
            "HTTPS:\\\\evil.test/x https:/\\/evil.test",
            "https:/\u{2068}/evil.test/a\u{2069}",
            "https:\u{200b}//evil.test",
            "//evil.test (//evil.test/x",
            "evil.test/login or x.evil.test:8443/login",
            fullwidth("https://evil.test"),
            "{acknowledge_url} {portal_url} <b>x</b>"
          ]) do
      texts = Map.new(~w(en ar), &{&1, [message, message]})
      told(a, [critical("k#{n}", %{"texts" => texts})])
      alert = Repo.one!(from x in Alert, where: x.state == "open")

      n =
        Repo.one!(from n in Notification, where: n.alert_id == ^alert.id and n.channel == "email")

      for locale <- ~w(en ar) do
        email =
          Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
            AlertEmail.build(n, alert, "t")
          end)

        refute "#{email.subject} #{email.html_body} #{email.text_body}" =~ "evil.test"
        links = Regex.scan(~r/<a href="([^"]*)"/, email.html_body, capture: :all_but_first)
        assert Enum.all?(links, fn [link] -> String.starts_with?(link, Core.portal_url(nil)) end)
        assert [_] = Regex.scan(~r/<td style="background:#0f2b38;border-radius/, email.html_body)
      end

      assert "Cell a says: " <> _ = alert.message
      told(a, [])
    end

    assert sent(admin) > 0
  end

  defp fullwidth(text), do: for(<<c <- text>>, into: "", do: <<c + 0xFEE0::utf8>>)

  test "names, paths and addresses without a link stay", %{a: a} do
    text = "HTTPS: the certificate of pbx.example.com is over; /dev/sda1 93%, 192.0.2.0/24, 1/2"
    told(a, [said("disk", %{"texts" => %{"en" => ["T", text]}})])
    assert [%{message: message}] = alerts()
    assert message =~ text
  end

  test "old ones go, others stay", %{a: a} do
    told(a, [said("old"), said("open")])
    told(a, [said("open")])
    earlier(91 * 24 * 60)
    raise_here("release_available", "own")

    Repo.update_all(from(x in Alert, where: x.key == "own"),
      set: [state: "resolved", resolved_at: ~U[2020-01-01 00:00:00Z]]
    )

    assert CellAlerts.prune() == 1
    assert [{"open", "open"}, {"own", "resolved"}] = states()
  end

  describe "in a cell" do
    setup do
      DirectoryNginx.join()
      :ok = Membership.beat()
      {:ok, theirs: copied()}
    end

    test "a short critical one is told although twenty others are open" do
      for n <- 1..20, do: raise_here("disk", "w#{n}")

      for _ <- 1..3,
          do: {:ok, _} = "service_down" |> raise_here("db") |> Notify.Alerts.resolve("t")

      assert [%{key: "db", open: false}, %{key: "w20"} | rest] = Notify.alerts_for_directory()
      assert length(rest) == 18
      raise_here("service_down", "db")
      assert [%{key: "db", open: true}, %{key: "w20"} | _] = Notify.alerts_for_directory()
    end

    test "one raised while the heartbeat is made is not one more" do
      test = self()

      raising = fn _, _, %{query: sql}, _ ->
        if self() == test and sql =~ ~s(FROM "alerts") and !Process.put(:raised, true),
          do: raise_here("disk", "between")
      end

      :telemetry.attach("between", [:qpbx, :repo, :query], raising, nil)
      on_exit(fn -> :telemetry.detach("between") end)
      :ok = Membership.beat()
      assert Process.get(:raised)
      look()

      assert [%{alerts: [%{"key" => "between"}]}] =
               Repo.all(
                 from c in Directory.Cell, where: c.name == "here", select: %{alerts: c.alerts}
               )

      assert more() == nil
    end

    test "what was left to a directory out of reach goes out worst first, the rest when there is room",
         %{theirs: theirs} do
      for n <- 1..12, do: raise_here("disk", "w#{n}")
      for n <- 1..5, do: raise_here("service_down", "c#{n}")
      for n <- 13..24, do: raise_here("disk", "w#{n}")
      # The directory tells the twenty it was given; these are what it was not.
      told = length(notices("email", theirs))

      Repo.delete_all(
        from n in Notification, where: n.account_id == ^theirs.id and n.channel == "email"
      )

      assert told < 20

      Repo.update_all(Membership,
        set: [
          address: DirectoryNginx.closed(),
          last_success_at: DateTime.truncate(ago(200), :second)
        ]
      )

      for _ <- 1..3, do: Membership.beat()
      mails = notices("email", theirs)
      sent = Enum.filter(mails, &(&1.status == "pending"))
      by_id = Map.new(alerts(), &{&1.id, &1})
      assert length(sent) == 20
      assert Enum.all?(Enum.take(sent, 5), &(by_id[&1.alert_id].severity == "critical"))
      # Logged once each, however often it is tried.
      capped = Enum.filter(mails, &(&1.reason == "rate_cap"))
      assert length(capped) == 9

      # Nobody hears that one is over that they never heard of.
      {:ok, _} = Notify.Alerts.resolve(by_id[hd(capped).alert_id], "t")
      assert length(notices("email", theirs)) == 29

      # Room again: those that failed do not count.
      Repo.update_all(from(n in Notification, where: n.id in ^Enum.map(sent, & &1.id)),
        set: [status: "failed"]
      )

      Membership.beat()
      assert length(notices("email", theirs)) == 29 + 8
    end

    test "what is not told in full it tells itself, and that it is over", %{theirs: theirs} do
      for n <- 1..20, do: raise_here("service_down", "s#{n}")
      assert notices("email", theirs) == []
      disk = raise_here("disk", "disk")
      assert [%{event: "raised"}] = notices("email", theirs)
      :ok = Membership.beat()

      assert [%{open_alerts: open, alerts: told}] =
               Repo.all(
                 from c in Directory.Cell,
                   where: c.name == "here",
                   select: %{alerts: c.alerts, open_alerts: c.open_alerts}
               )

      assert length(told) == 20 and length(open) == 21 and disk.id in open
      {:ok, _} = Notify.Alerts.resolve(disk, "t")
      assert [_, %{event: "resolved"}] = notices("email", theirs)
    end
  end

  test "an open one is kept with what was open when its cell was removed", %{a: a} do
    told(a, [said("disk")], [Ecto.UUID.generate()])
    assert more()
    {:ok, _} = Directory.remove_cell("a", @actor)
    look()
    assert Enum.all?(alerts(), &(&1.state == "resolved"))
  end
end
