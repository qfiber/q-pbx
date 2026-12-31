defmodule QPBX.Web.CellsHistoryTest do
  @moduledoc "The alerts and the audit log of all cells on the directory (G-7): in order, page by page, nobody else's, as text."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, MadeUpCells, Notify, Repo}
  alias QPBX.Core.{AuditLog, Scope}
  alias QPBX.Notify.Alerts.Alert
  alias QPBX.Web.CellHistory

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}
  @start ~U[2026-06-01 10:00:00.000000Z]

  setup do
    [t, other] = for n <- ~w(Ours Theirs), do: tenant_fixture(%{name: n})
    DirectoryNginx.setup_directory()
    {reseller, admin} = reseller_admin_fixture()
    {:ok, reseller} = Core.finish_reseller_onboarding(reseller, admin)
    # What making these wrote is of no interest here.
    Repo.delete_all(AuditLog)
    Repo.delete_all(Alert)
    %{reseller: reseller, admin: admin, tenant: t, other: other}
  end

  defp at(n), do: DateTime.add(@start, n, :microsecond)

  defp alert(n, attrs \\ %{}) do
    Map.merge(
      %{
        id: Ecto.UUID.generate(),
        at: at(n),
        state: "resolved",
        category: "health",
        severity: "warning",
        count: 1,
        company: "Dental",
        reseller_id: nil,
        texts: %{"en" => ["Alert #{n}", "What #{n}"], "ar" => ["تنبيه #{n}", "ما #{n}"]}
      },
      attrs
    )
  end

  defp entry(n, attrs \\ %{}) do
    Map.merge(
      %{
        id: Ecto.UUID.generate(),
        at: at(n),
        actor_type: "user",
        actor: "dana#{n}@example.test",
        action: "extension.create",
        target: "10#{n} Front",
        tenant_id: Ecto.UUID.generate(),
        company: "Dental",
        removed: false,
        reseller_id: nil,
        changes: [["recorded", true], ["name", "Front"]]
      },
      attrs
    )
  end

  # Honest: as `CellHistory` does.
  defp holds(rows) do
    fn _, body ->
      {:ok, before} = Directory.history_place(body["before"])
      key = fn {open?, at, id} -> {open?, DateTime.to_unix(at, :microsecond), id} end

      rows =
        rows
        |> Enum.map(&{key.({&1[:state] == "open", &1.at, &1.id}), &1})
        |> Enum.filter(fn {k, r} ->
          (before == nil or k < key.(before)) and
            Enum.all?(~w(state category severity), &(body[&1] in [nil, r[String.to_atom(&1)]])) and
            body["tenant"] in [nil, r[:tenant_id]] and body["reseller"] in [nil, r.reseller_id]
        end)
        |> Enum.sort(:desc)
        |> Enum.take(body["limit"])

      %{rows: Enum.map(rows, &elem(&1, 1))}
    end
  end

  defp history(question, scope, params \\ %{}),
    do: Directory.all_history(question, scope, params, &CellHistory.answer(question, &1))

  defp all(question, params \\ %{}) do
    page = history(question, @platform, params)
    assert page.silent == [] and length(page.rows) <= 100

    [
      page.rows
      | if(page.older, do: all(question, Map.put(params, :before, page.older)), else: [])
    ]
  end

  # Without the entries of inviting them.
  defp made(cells) do
    MadeUpCells.cells(cells)
    Repo.delete_all(AuditLog)
  end

  defp signed(account), do: build_conn() |> signed_in(account) |> elem(0)

  defp page(%Plug.Conn{} = conn, path) do
    {:ok, view, _} = live(conn, path)
    render_async(view, 10_000)
    view
  end

  defp page(account, path), do: page(signed(account), path)

  test "page by page over cells of any size, no row lost or repeated, many at the same moment",
       c do
    # Of each cell's, 40 share one moment.
    rows = fn n, make ->
      for i <- 1..n//1, do: make.(if(i <= 40, do: 0, else: rem(i * 37, 500)))
    end

    audit = %{"a" => rows.(230, &entry/1), "b" => rows.(45, &entry/1), "c" => []}

    alerts =
      Map.new(audit, fn {k, v} ->
        {k, rows.(length(v), &alert(&1, %{state: Enum.random(~w(open acknowledged resolved))}))}
      end)

    by = fn
      "audit", b, name -> holds(audit[name]).("audit", b)
      "alerts", b, name -> holds(alerts[name]).("alerts", b)
    end

    made(Map.new(audit, fn {name, _} -> {name, &by.(&1, &2, name)} end))

    own =
      for n <- 1..30 do
        {:ok, a} =
          Notify.raise_alert(%{
            kind: "trunk_down",
            key: "k#{n}",
            tenant_id: c.tenant.id,
            title: "T#{n}",
            message: "M"
          })

        Repo.update!(Ecto.Changeset.change(a, inserted_at: at(n)))
        Repo.insert!(%AuditLog{action: "did.create", actor_type: "system:x", inserted_at: at(0)})
      end

    for {question, held} <- [{"audit", audit}, {"alerts", alerts}] do
      pages = all(question)

      assert Enum.map(pages, &length/1) == [100, 100, 100, 5]
      rows = List.flatten(pages)
      assert length(rows) == 305 and rows == Enum.uniq_by(rows, & &1.id)
      ids = held |> Map.values() |> List.flatten() |> MapSet.new(& &1.id)
      assert MapSet.subset?(ids, MapSet.new(rows, & &1.id))

      order =
        for r <- rows,
            do: {r[:state] == "open", DateTime.to_unix(r.inserted_at, :microsecond), r.id}

      assert order == Enum.sort(order, :desc)
    end

    assert length(own) == 30
  end

  test "a page of the cells' alerts: filters, the way back, each opened in its cell", c do
    mine = alert(2, %{state: "open", severity: "critical", count: 4})

    made(%{
      "a" => holds([mine | for(n <- 10..120, do: alert(n))]),
      "b" => holds([alert(3, %{category: "usage"})])
    })

    MadeUpCells.cell("closed", DirectoryNginx.closed())

    {:ok, _} =
      Notify.raise_alert(%{
        kind: "service_down",
        key: "s",
        title: "Kamailio is down",
        message: "M"
      })

    admin = signed(platform_admin_fixture())
    view = page(admin, ~p"/platform/cells/alerts")
    assert has_element?(view, "#silent-closed")
    assert has_element?(view, "#cell-alerts", "Kamailio is down")
    assert has_element?(view, "#alert-a-#{mine.id}", "What 2")
    assert has_element?(view, "#alert-a-#{mine.id}", "×4")

    assert has_element?(
             view,
             "#alert-a-#{mine.id} a[href='/platform/cells/a/open?id=#{mine.id}&page=alert']"
           )

    assert has_element?(view, "#cell-alerts a[href^='/platform/alerts/']")
    assert has_element?(view, "#nav-alerts[href='/platform/cells/alerts']")
    refute has_element?(view, "#newest")

    view |> element("#older") |> render_click()
    render_async(view, 10_000)
    refute has_element?(view, "#alert-a-#{mine.id}")
    assert has_element?(view, "#newest")

    view
    |> element("#alert-filter")
    |> render_change(%{f: %{category: "usage", state: "", severity: ""}})

    render_async(view, 10_000)
    assert_patched(view, "/platform/cells/alerts?category=usage")
    assert has_element?(view, "#cell-alerts", "Alert 3")
    refute has_element?(view, "#cell-alerts", "Kamailio is down")
    refute has_element?(view, "#older")

    # Addresses made by hand: the first page, no filter.
    for q <- ["before=x", "before[a]=1", "before=true|2026-01-01|1", "state=gone", "severity[]=1"] do
      assert has_element?(page(admin, "/platform/cells/alerts?" <> q), "#alert-a-#{mine.id}")
    end

    view = page(get(admin, ~p"/locale/ar"), ~p"/platform/cells/alerts")
    assert has_element?(view, "#alert-a-#{mine.id}", "تنبيه 2")
    assert c.reseller
  end

  test "the audit log by company; the directory's own beside it", c do
    mine = entry(1)
    gone = entry(2, %{tenant_id: nil, company: "Old", removed: true, action: "a.new.thing"})

    dental = %{
      id: mine.tenant_id,
      name: "Dental",
      sip_domain: "d",
      reseller_id: nil,
      plan: nil,
      suspended: false,
      extensions: 1,
      numbers: 1
    }

    made(%{
      "a" => fn
        "companies", _ -> %{companies: [dental]}
        q, body -> holds([mine, gone]).(q, body)
      end
    })

    {:ok, _} =
      Core.audit(@actor, "trunk.create", c.tenant, %{name: "Own", secret_id: "no", host: nil})

    view = page(platform_admin_fixture(), ~p"/platform/cells/audit")
    html = render(view)
    assert html =~ "dana1@example.test" and html =~ "created extension" and html =~ "101 Front"

    assert html =~ "recorded:" and html =~ "yes" and html =~ "Old (removed)" and
             html =~ "a.new.thing"

    assert html =~ "added the trunk" and html =~ "System (t)"
    assert has_element?(view, "#cell-audit a[href='/platform/cells/a/open?page=audit']")
    assert has_element?(view, "#cell-audit a[href='/platform/audit']")
    assert has_element?(view, "#audit-filter option", "Dental (a)")

    view |> element("#audit-filter") |> render_change(%{f: %{tenant: mine.tenant_id}})
    render_async(view, 10_000)
    html = render(view)
    assert html =~ "dana1@example.test"
    refute html =~ "added the trunk" or html =~ "a.new.thing"
  end

  test "broken and lying cells are named, the others shown", c do
    ok = alert(1)
    e = entry(1)

    one = fn alert, entry ->
      fn
        "alerts", _ -> %{rows: [alert]}
        "audit", _ -> %{rows: [entry]}
      end
    end

    many = for n <- 1..102, do: n

    broken = %{
      "status" => fn _, _ -> {500, "no"} end,
      "text" => fn _, _ -> {200, "<html>"} end,
      "empty" => fn _, _ -> %{} end,
      "older" => fn _, _ -> {404, "{}"} end,
      "id" => one.(%{ok | id: "x"}, %{e | id: 7}),
      "year" => one.(%{ok | at: "9999-01-01T00:00:00Z"}, %{e | at: "now"}),
      "state" => one.(%{ok | state: "new"}, %{e | action: nil}),
      "kind" => one.(%{ok | category: "other"}, %{e | actor_type: %{}}),
      "severity" => one.(%{ok | severity: 1}, %{e | changes: %{a: 1}}),
      "count" => one.(%{ok | count: 0}, %{e | changes: [["a", %{b: 1}]]}),
      "words" => one.(%{ok | texts: %{"en" => "x"}}, %{e | changes: [["a"]]}),
      "language" =>
        one.(%{ok | texts: %{"ar" => ["x", "y"]}}, %{
          e
          | changes: for(n <- 1..7, do: ["#{n}", "x"])
        }),
      "many" => fn
        "alerts", _ -> %{rows: Enum.map(many, &alert/1)}
        "audit", _ -> %{rows: Enum.map(many, &entry/1)}
      end,
      "large" => fn _, _ -> {200, String.duplicate(" ", 2_000_001)} end
    }

    good = fn
      "alerts", b -> holds([ok]).("alerts", b)
      "audit", b -> holds([e]).("audit", b)
    end

    made(Map.put(broken, "good", good))

    for {question, id} <- [{"alerts", ok.id}, {"audit", e.id}] do
      answer = history(question, @platform)
      assert [%{id: ^id, cell: "good"}] = answer.rows
      assert answer.answered == ["good"]

      assert answer.silent |> Enum.map(&elem(&1, 0)) |> Enum.sort() ==
               broken |> Map.keys() |> Enum.sort()
    end

    # Rows from before the place, or outside the filter, would come again and again.
    place = "false|#{DateTime.to_iso8601(at(1))}|#{ok.id}"
    assert %{silent: silent} = history("alerts", @platform, %{before: place})
    refute Enum.any?(silent, &(elem(&1, 0) == "good"))
    liar = fn _, _ -> %{rows: [ok]} end
    made(%{"liar" => liar})
    assert "liar" in names(history("alerts", @platform, %{before: place}).silent)
    assert "liar" in names(history("alerts", @platform, %{severity: "critical"}).silent)
    assert "liar" in history("alerts", @platform).answered
    assert c.tenant
  end

  defp names(silent), do: Enum.map(silent, &elem(&1, 0))

  test "a cell's texts are text, one line, cut", _ do
    bad = "<script>x</script>" <> <<0x202E::utf8>> <> "\n" <> String.duplicate("a", 5_000)
    long = %{company: bad, texts: %{"en" => [bad, bad]}}

    all = %{
      actor: bad,
      target: bad,
      company: bad,
      action: bad,
      actor_type: bad,
      changes: [[bad, bad]]
    }

    made(%{
      "a" => fn
        "alerts", b -> holds([alert(1, long)]).("alerts", b)
        "audit", b -> holds([entry(1, all)]).("audit", b)
        "companies", _ -> %{companies: []}
      end
    })

    assert %{rows: [row]} = history("alerts", @platform)
    {title, message} = row.texts["en"]

    assert String.length(title) <= 255 and String.length(message) <= 1_000 and
             title =~ "</script> aaa"

    assert %{rows: [%{changes: [{field, value}]}]} = history("audit", @platform)
    assert String.length(field) <= 60 and String.length(value) <= 60

    for path <- [~p"/platform/cells/alerts", ~p"/platform/cells/audit"] do
      html = render(page(platform_admin_fixture(), path))
      refute html =~ "<script>x"
      assert html =~ "&lt;script&gt;x"
    end
  end

  test "a reseller sees its own only, in its own cells, whatever a cell answers", c do
    id = c.reseller.id
    of = %{reseller_id: id, company: "Mine"}
    mine = %{alerts: alert(1, of), audit: entry(1, of)}

    theirs = %{
      alerts: alert(2, %{company: "Theirs"}),
      audit: entry(2, %{company: "Theirs", reseller_id: Ecto.UUID.generate()})
    }

    honest = fn q, b -> holds([mine[String.to_atom(q)], theirs[String.to_atom(q)]]).(q, b) end
    liar = fn q, _ -> %{rows: [theirs[String.to_atom(q)]]} end

    made(%{
      "honest" => honest,
      "liar" => liar,
      "elsewhere" => fn q, _ -> %{rows: [%{mine[String.to_atom(q)] | company: "Away"}]} end
    })

    :ok = Directory.put_reseller_cells(c.reseller, ["honest", "liar"], @actor)
    Repo.delete_all(AuditLog)

    # The directory's own companies: another's stay out here too, and what is one person's or the platform's.
    c.tenant |> Ecto.Changeset.change(reseller_id: id) |> Repo.update!()

    raise = fn t, kind, title ->
      {:ok, _} =
        Notify.raise_alert(%{
          kind: kind,
          key: title,
          tenant_id: t && t.id,
          title: title,
          message: "M",
          data: %{}
        })
    end

    raise.(c.tenant, "trunk_down", "Own trunk")
    raise.(c.other, "trunk_down", "Other trunk")
    raise.(c.tenant, "voicemail", "Private voicemail")
    raise.(nil, "service_down", "Platform service")
    {:ok, _} = Core.audit(@actor, "did.create", Core.get_tenant!(c.tenant.id), %{})
    {:ok, _} = Core.audit(@actor, "trunk.create", c.other, %{})

    admin = signed(c.admin)

    for path <- [~p"/reseller/cells/alerts", ~p"/reseller/cells/audit"] do
      view = page(admin, path)
      html = render(view)
      assert html =~ "Mine"

      for text <- [
            "Theirs",
            "Away",
            "elsewhere",
            "Other trunk",
            "Private",
            "Platform service",
            "added the trunk"
          ],
          do: refute(html =~ text, text)

      assert has_element?(view, "#silent-liar")
      # Which, not why.
      refute html =~ "unexpected answer"
      page = path |> String.split("/") |> List.last()
      opens = if page == "alerts", do: "id=#{mine.alerts.id}&page=alert", else: "page=audit"
      assert has_element?(view, "a[href='/reseller/cells/honest/open?#{opens}']")
      assert has_element?(view, "#nav-#{page}[href='#{path}']")
    end

    assert render(page(admin, ~p"/reseller/cells/alerts")) =~ "Own trunk"
    assert_received {:asked, "honest", "alerts", %{"reseller" => ^id}}
    assert_received {:asked, "honest", "audit", %{"reseller" => ^id}}
    refute_received {:asked, "elsewhere", _, _}
  end

  test "one cell's alone, or the directory's; nothing from a clock that is ahead", c do
    soon = DateTime.add(DateTime.utc_now(), 240)
    [a, b] = for n <- 1..2, do: {alert(n, %{at: DateTime.add(soon, n)}), entry(n)}
    late = %{at: DateTime.add(soon, 120)}

    of = fn {alert, entry} ->
      fn
        "alerts", body -> holds([alert]).("alerts", body)
        "audit", body -> holds([entry]).("audit", body)
        "companies", _ -> %{companies: []}
      end
    end

    made(%{"a" => of.(a), "b" => of.(b), "ahead" => of.({alert(3, late), entry(3, late)})})
    for q <- ~w(alerts audit), do: assert(names(history(q, @platform).silent) == ["ahead"])

    {:ok, _} =
      Notify.raise_alert(%{kind: "service_down", key: "s", title: "Here is down", message: "M"})

    admin = signed(platform_admin_fixture())
    view = page(admin, ~p"/platform/cells/alerts")
    flush()
    choose = &(view |> element("#alert-filter") |> render_change(%{f: %{cell: &1}}))
    choose.("b")
    render_async(view, 10_000)
    assert has_element?(view, "#cell-alerts", "Alert 2")
    refute has_element?(view, "#cell-alerts", "Alert 1") or has_element?(view, "#silent-cells")
    refute has_element?(view, "#cell-alerts", "Here is down")
    assert_received {:asked, "b", "alerts", _}
    refute_received {:asked, _, _, _}
    choose.("-")
    render_async(view, 10_000)
    assert_patched(view, "/platform/cells/alerts?cell=-")
    assert has_element?(view, "#cell-alerts", "Here is down")
    refute has_element?(view, "#cell-alerts", "Alert 2")

    view = page(admin, ~p"/platform/cells/audit?cell=b")
    assert render(view) =~ "dana2@"
    refute render(view) =~ "dana1@"
    # A reseller chooses among its own cells only, and any other name is no choice.
    :ok = Directory.put_reseller_cells(c.reseller, ["a"], @actor)
    view = page(c.admin, ~p"/reseller/cells/audit?cell=b")
    assert has_element?(view, "#audit-filter option[value=a]")
    refute has_element?(view, "#audit-filter option[value=b]")
  end

  test "an alert that got worse shows as it is now, in the list and on its page", c do
    [_, {:ok, alert}] =
      for severity <- ~w(warning critical) do
        Notify.raise_alert(%{
          kind: "trunk_down",
          key: "t",
          tenant_id: c.tenant.id,
          severity: severity,
          title: "Trunk " <> severity,
          message: "M"
        })
      end

    conn = signed(platform_admin_fixture())
    assert [[%{severity: "critical"}]] = all("alerts")

    for path <- [~p"/platform/cells/alerts", "/platform/alerts/#{alert.id}"] do
      html = conn |> page(path) |> render()
      assert html =~ ~r/Critical\s*<\/span>/
      assert html =~ "Trunk critical"
      refute html =~ "Trunk warning"
    end
  end

  test "paging fast, only the first and the last page ask the cells" do
    # Longer than a slow machine needs for a page: a question is given up while it waits, never in the
    # middle of a query, which would take the test's database connection with it.
    Application.put_env(:qpbx, :cells_wait_ms, 2_000)
    on_exit(fn -> Application.delete_env(:qpbx, :cells_wait_ms) end)
    made(%{"a" => fn _, _ -> %{rows: []} end})
    {:ok, view, _} = live(signed(platform_admin_fixture()), ~p"/platform/cells/alerts?state=open")
    render_async(view, 10_000)

    for state <- ~w(acknowledged resolved open),
        do: render_patch(view, "/platform/cells/alerts?state=" <> state <> "&severity=info")

    render_async(view, 10_000)
    assert asked_states([]) == ["open", "open"]
  end

  defp asked_states(all) do
    receive do
      {:asked, _, "alerts", body} -> asked_states([body["state"] | all])
    after
      0 -> Enum.reverse(all)
    end
  end

  defp flush do
    receive do
      {:asked, _, _, _} -> flush()
    after
      0 -> :ok
    end
  end

  test "long texts are cut where they are sent, so the others still fit", c do
    # One letter with very many accents.
    long = "a" <> String.duplicate(<<0x301::utf8>>, 100_000)

    for n <- 1..30 do
      {:ok, _} = Core.audit(@actor, "trunk.update", c.tenant, %{note: long, list: [long]})
      attrs = %{kind: "trunk_down", key: "k#{n}", tenant_id: c.tenant.id, title: "T"}
      {:ok, _} = Notify.raise_alert(Map.merge(attrs, %{message: long, data: %{}}))
    end

    for q <- ~w(alerts audit) do
      {:ok, %{rows: rows}} = CellHistory.answer(q, %{"limit" => 101})
      assert length(rows) == 30
      assert rows |> Jason.encode!() |> byte_size() < 400_000
    end

    assert [{"list", cut}, {"note", cut}] =
             QPBX.Web.AuditTable.shown_changes(%{note: long, list: [long]})

    assert length(String.codepoints(cut)) == 60
  end

  test "a cell answers what its pages show, never more", c do
    DirectoryNginx.join()
    here = Directory.membership().address
    Repo.update_all(Directory.Cell, set: [address: here])
    Repo.delete_all(AuditLog)
    user = user_fixture(c.tenant)

    changes = %{
      password: "s3cret",
      smtp_password: "s3cret",
      name: "New",
      trunk_id: "t-id",
      addresses: %{a: "map"},
      enabled: false
    }

    {:ok, _} = Core.audit(user, "trunk.update", c.tenant, changes)

    assert [{_, {:ok, rows}}] = Directory.ask_cells("audit", %{limit: 100})

    assert %{actor_label: label, tenant_label: "Ours", action: "trunk.update"} =
             row = Enum.find(rows, &(&1.action == "trunk.update"))

    assert label == user.email
    assert Enum.sort(row.changes) == [{"enabled", false}, {"name", "New"}]
    refute inspect(rows) =~ "s3cret" or inspect(rows) =~ "t-id"

    # Its words in every language, without the marks around the values.
    {title, message} = {{"%{name} is down", [name: "SIP"]}, {"It is %{name}.", [name: "SIP"]}}

    attrs =
      Notify.AlertText.put(
        %{kind: "trunk_down", key: "x", tenant_id: c.tenant.id},
        title,
        message
      )

    {:ok, _} = Notify.raise_alert(attrs)
    assert [{_, {:ok, [alert]}}] = Directory.ask_cells("alerts", %{limit: 100})
    assert alert.texts["en"] == {"SIP is down", "It is SIP."}
    assert %{"ar" => _} = alert.texts
    assert alert.company == "Ours"

    # Its own answer to one it does not know, and to what cannot be read.
    for bad <- [
          %{},
          %{"limit" => 1_000},
          %{"limit" => 5, "before" => "x"},
          %{"limit" => 5, "tenant" => %{}}
        ],
        do: assert(CellHistory.answer("alerts", bad) == :error)

    assert post(c.conn, "/cell/alerts", %{limit: 5}).status == 404
  end

  test "an installation in no directory, and a cell, keep their pages", c do
    DirectoryNginx.start(fn _, _ -> {200, "{}"} end)
    DirectoryNginx.cell()

    for {account, base} <- [{platform_admin_fixture(), "/platform"}, {c.admin, "/reseller"}] do
      {conn, _} = signed_in(build_conn(), account)
      {:ok, view, _} = live(conn, base)
      assert has_element?(view, "#nav-audit[href='#{base}/audit']")
      for page <- ~w(alerts audit), do: assert(get(conn, "#{base}/cells/#{page}").status == 404)
    end
  end
end
