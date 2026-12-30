defmodule QPBX.Web.CellsPagesTest do
  @moduledoc "The directory's pages over all cells (G-6), the cells made up: honest, broken, silent and lying ones."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.Scope

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    {reseller, admin} = reseller_admin_fixture()
    {:ok, reseller} = Core.finish_reseller_onboarding(reseller, admin)
    %{reseller: reseller, admin: admin}
  end

  defmodule Answering do
    @moduledoc false
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, {test, answers}) do
      ["cells", name, "cell", question] = conn.path_info
      {:ok, body, conn} = read_body(conn)
      body = Jason.decode!(body)
      send(test, {:asked, name, question, body})
      conn = put_resp_content_type(conn, "application/json")

      case answers[name].(question, body) do
        {status, text} -> send_resp(conn, status, text)
        answer -> send_resp(conn, 200, Jason.encode!(answer))
      end
    end
  end

  # Cells by name with what each answers to a question and its body, all on one server.
  defp cells(answers) do
    url = DirectoryNginx.start({Answering, {self(), answers}})
    for {name, _} <- answers, do: cell(name, url <> "/cells/" <> name)
  end

  defp cell(name, address) do
    {:ok, cell, _} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.test"}, @actor)

    cell
    |> Ecto.Changeset.change(
      fingerprint: name,
      joined_at: DateTime.utc_now(:second),
      address: address
    )
    |> Repo.update!()
  end

  defp company(name, attrs \\ %{}) do
    Map.merge(
      %{
        id: Ecto.UUID.generate(),
        name: name,
        sip_domain: "#{name}.example.test",
        reseller_id: nil,
        plan: "Basic",
        suspended: false,
        extensions: 3,
        numbers: 1
      },
      attrs
    )
  end

  defp call(company, attrs \\ %{}) do
    Map.merge(
      %{
        call_id: "c",
        company: company,
        from: "100",
        to: "101",
        direction: "internal",
        answered: true,
        started_at: DateTime.utc_now(),
        emergency: false,
        recording: false
      },
      attrs
    )
  end

  # Honest: only those of the reseller asked for, as a cell does.
  defp holds(companies, calls \\ []) do
    fn
      "companies", %{"reseller" => id} ->
        %{companies: Enum.filter(companies, &(&1.reseller_id == id))}

      "companies", _ ->
        %{companies: companies}

      "calls", _ ->
        %{calls: calls}

      "health", _ ->
        %{status: "ok", failing: [], release: "1.2.3", calls: length(calls)}
    end
  end

  # Of an account, or of its connection once signed in.
  defp page(%Plug.Conn{} = conn, path) do
    {:ok, view, html} = live(conn, path)
    refute html =~ "Nothing here yet"
    render_async(view, 10_000)
    view
  end

  defp page(account, path), do: page(signed(account), path)

  defp signed(account), do: build_conn() |> signed_in(account) |> elem(0)

  test "a platform admin sees every cell's companies; a row opens its page there", c do
    mine = company("dental", %{reseller_id: c.reseller.id, suspended: true})
    own = company("law", %{reseller_id: Ecto.UUID.generate()})
    cells(%{"a" => holds([mine]), "b" => holds([own, company("bakery")])})
    view = page(platform_admin_fixture(), ~p"/platform/cells/companies")
    # By name, not cell by cell.
    assert render(view) =~ ~r/company-b-.*company-a-.*company-b-/s

    assert has_element?(view, "#company-a-#{mine.id}", c.reseller.name)
    assert has_element?(view, "#company-a-#{mine.id}", "Suspended")
    assert has_element?(view, "#company-b-#{own.id}", "This cell's own")
    refute has_element?(view, "#silent-cells")
    refute has_element?(view, "#own-companies")

    link = "#open-a-#{mine.id}[data-method=post]"

    assert has_element?(
             view,
             link <> "[href='/platform/cells/a/open?id=#{mine.id}&page=company']"
           )

    view |> element("#companies-search") |> render_change(%{q: "bakery"})
    assert has_element?(view, "#companies", "bakery")
    refute has_element?(view, "#company-a-#{mine.id}")
  end

  test "silent and broken cells are named, the others shown", c do
    dental = company("dental")
    bad = [dental, %{dental | extensions: -1}]
    path = [%{dental | id: "../../x"}]
    late = [call("x", %{started_at: "9999-12-31T00:00:00Z"})]

    broken = %{
      "status" => fn _, _ -> {500, "no"} end,
      "text" => fn _, _ -> {200, "<html>"} end,
      "list" => fn _, _ -> [] end,
      "empty" => fn _, _ -> %{} end,
      "nonsense" => fn _, _ -> %{companies: "all", calls: %{}} end,
      "one-off" => fn _, _ -> %{companies: bad, calls: [call("x"), 1]} end,
      "path" => fn _, _ -> %{companies: path, calls: late} end,
      "way" => fn _, _ -> %{companies: 1, calls: [call("x", %{direction: "up"})]} end
    }

    cells(Map.put(broken, "good", holds([dental], [call("dental")])))
    cell("closed", DirectoryNginx.closed())

    for {path, rows} <- [
          {~p"/platform/cells/companies", "#companies"},
          {~p"/platform/cells/calls", "#cell-calls"}
        ] do
      view = page(platform_admin_fixture(), path)
      assert has_element?(view, rows, "dental")
      for {name, _} <- broken, do: assert(has_element?(view, "#silent-#{name}"), name)
      assert has_element?(view, "#silent-closed")
      refute has_element?(view, "#silent-good")
    end

    # A reseller sees which, not why, and not that it has nothing.
    :ok = Directory.put_reseller_cells(c.reseller, ["good", "status"], @actor)
    view = page(c.admin, ~p"/reseller/cells/companies")
    assert view |> element("#silent-status") |> render() =~ "status"
    refute render(view) =~ "answered with"
    refute has_element?(view, "#silent-text")
    assert render(view) =~ "Nothing in the cells that answered."
  end

  test "an answer of too many rows, bytes or terms is that cell's alone" do
    long = %{name: String.duplicate("n", 200), sip_domain: String.duplicate("d", 60)}
    rows = fn n -> for _ <- 1..n, do: company("x", long) end
    # Small on the wire, large once read.
    bomb = "{\"companies\":[" <> String.duplicate("{\"\":[0]},", 490_000) <> "0]}"

    cells(%{
      "bomb" => fn _, _ -> {200, bomb} end,
      "full" => holds(rows.(10_000)),
      "large" => fn _, _ -> {200, String.duplicate(" ", 5_000_001)} end,
      "many" => holds(rows.(10_001)),
      "talks" => fn _, _ -> {200, String.duplicate(" ", 64_001)} end
    })

    assert %{answered: ["full"], silent: silent, rows: [_ | _]} =
             Directory.all_companies(@platform)

    silent = Map.new(silent)
    assert silent["bomb"] =~ "too much memory"
    assert silent["large"] =~ "larger than 5 MB"
    assert silent["many"] =~ "unexpected"
    assert %{"talks" => {:error, "the answer is larger than 64 KB"}} = Directory.cells_health()

    # The browser gets a page of them.
    html = render(page(platform_admin_fixture(), ~p"/platform/cells/companies"))
    assert html |> String.split("id=\"company-full-") |> length() == 26
  end

  test "pages that ask the same share one answer, no reseller another's", c do
    {other, _} = reseller_admin_fixture()
    scopes = for r <- [c.reseller, other], do: %Scope{kind: :reseller, reseller_id: r.id}
    held = for r <- [c.reseller, other], do: company("of-#{r.id}", %{reseller_id: r.id})
    slow = fn question, body -> Process.sleep(200) && holds(held).(question, body) end
    cells(%{"a" => slow, "b" => holds([])})
    for r <- [c.reseller, other], do: :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)

    answers =
      for(
        _ <- 1..5,
        scope <- scopes,
        do: Task.async(fn -> {scope, Directory.all_companies(scope)} end)
      )
      |> Task.await_many()

    for {scope, %{rows: rows}} <- answers,
        do: assert(Enum.map(rows, & &1.reseller_id) == [scope.reseller_id])

    # And within the seconds after it.
    [scope, _] = scopes
    Directory.all_companies(scope)
    for r <- [c.reseller.id, other.id], do: assert_received({:asked, "a", _, %{"reseller" => ^r}})
    refute_received {:asked, "a", _, _}

    # Taken out of the cell, nothing of it comes from what was shared.
    :ok = Directory.put_reseller_cells(c.reseller, ["b"], @actor)
    assert %{rows: [], answered: ["b"], silent: []} = Directory.all_companies(scope)
  end

  test "a cell that never answers is waited for 5 seconds only" do
    slow = fn _, _ -> Process.sleep(8_000) && %{} end
    cells(%{"slow" => slow, "good" => holds([company("dental")])})
    view = page(platform_admin_fixture(), ~p"/platform/cells/companies")
    assert has_element?(view, "#companies", "dental")
    assert has_element?(view, "#silent-slow")
  end

  test "a cell's texts are shown as text, one line, cut" do
    # Turns the text around; an accent on the letter before it.
    {turn, accent} = {<<0x202E::utf8>>, <<0x0301::utf8>>}
    name = "<script>x</script>" <> turn <> "\n" <> String.duplicate("a", 400)
    domain = "e" <> String.duplicate(accent, 9_000)
    cells(%{"a" => holds([company("n", %{name: name, plan: 7, sip_domain: domain})])})
    assert %{rows: [row]} = Directory.all_companies(@platform)
    assert row.plan == nil
    assert String.length(row.name) <= 255 and row.name =~ "</script> aaa"
    assert byte_size(row.sip_domain) < 1_000
    html = render(page(platform_admin_fixture(), ~p"/platform/cells/companies"))
    refute html =~ "<script>x"
    assert html =~ "&lt;script&gt;x"
  end

  test "a reseller sees its own companies in its own cells, whatever a cell answers", c do
    id = c.reseller.id
    mine = company("mine", %{reseller_id: id})
    theirs = company("theirs", %{reseller_id: Ecto.UUID.generate()})
    fake = company("fake", %{reseller_id: id})

    cells(%{
      "honest" => holds([mine, theirs], [call("mine")]),
      "liar" => fn _, _ -> %{companies: [fake, theirs], calls: []} end,
      "elsewhere" => holds([company("away", %{reseller_id: id})], [call("away")])
    })

    :ok = Directory.put_reseller_cells(c.reseller, ["honest", "liar"], @actor)
    conn = signed(c.admin)
    view = page(conn, ~p"/reseller/cells/companies")
    html = render(view)
    assert html =~ "mine.example.test"
    for text <- ["theirs", "away.example", "fake", "elsewhere"], do: refute(html =~ text, text)
    assert has_element?(view, "#silent-liar")
    assert has_element?(view, "#open-honest-#{mine.id}[href^='/reseller/cells/honest/open?']")

    calls = render(page(conn, ~p"/reseller/cells/calls"))
    assert calls =~ "mine"
    refute calls =~ "away"

    assert_received {:asked, "honest", "companies", %{"reseller" => ^id}}
    assert_received {:asked, "honest", "calls", %{"reseller" => ^id}}
    refute_received {:asked, "elsewhere", _, _}

    assert {:error, _} = live(conn, ~p"/platform/cells/companies")

    # One in no cell is told so.
    :ok = Directory.put_reseller_cells(c.reseller, [], @actor)
    assert has_element?(page(conn, ~p"/reseller/cells/companies"), "#no-cells")
  end

  test "no other scope gets anybody's" do
    for scope <- [%Scope{kind: :reseller}, %Scope{kind: :tenant, tenant_id: Ecto.UUID.generate()}],
        do: assert_raise(FunctionClauseError, fn -> Directory.all_companies(scope) end)
  end

  test "a new company starts with the cell, the platform's with most room first", c do
    cells(%{"full" => holds([company("x", %{extensions: 90})]), "less" => holds([company("y")])})
    {conn, _} = signed_in(build_conn(), platform_admin_fixture())

    assert {:error, {:live_redirect, %{to: "/platform/cells/companies/new"}}} =
             live(conn, ~p"/platform/tenants/new")

    view = page(platform_admin_fixture(), ~p"/platform/cells/companies/new")
    assert has_element?(view, "#choose-less", "Most room")
    refute has_element?(view, "#choose-full", "Most room")
    assert render(view) =~ ~r/id="choose-less".*id="choose-full"/s
    assert has_element?(view, "#new-in-full[href='/platform/cells/full/open?page=new_company']")

    :ok = Directory.put_reseller_cells(c.reseller, ["full", "less"], @actor)
    view = page(c.admin, ~p"/reseller/cells/companies/new")
    assert has_element?(view, "#new-in-less")
    refute render(view) =~ "Most room"
  end

  test "numbers are not added on a directory, but in a cell or without one", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/numbers")
    refute has_element?(view, "#did-form, #csv-import")
    DirectoryNginx.cell()
    {:ok, view, _} = live(conn, ~p"/platform/numbers")
    assert has_element?(view, "#did-form")
  end

  test "calls are asked again after each answer" do
    cells(%{"a" => holds([], [call("dental", %{answered: false})])})
    view = page(platform_admin_fixture(), ~p"/platform/cells/calls")
    assert has_element?(view, "#cell-calls", "Ringing")
    assert_received {:asked, "a", "calls", _}
    assert_receive {:asked, "a", "calls", _}, 5_000
  end

  test "each cell's health beside it" do
    sick = %{status: "degraded", failing: ["freeswitch", "brand_new"], release: "9.9", calls: 2}

    cells(%{
      "good" => holds([]),
      "sick" => fn _, _ -> sick end,
      "odd" => fn _, _ -> %{sick | failing: List.duplicate("x", 51)} end
    })

    cell("closed", DirectoryNginx.closed())
    view = page(platform_admin_fixture(), ~p"/platform/cells")
    assert has_element?(view, "#health-good", "Healthy")
    assert has_element?(view, "#health-sick", "Degraded")
    assert has_element?(view, "#health-sick", "FreeSWITCH")
    assert has_element?(view, "#health-sick", "brand_new")
    assert has_element?(view, "#health-sick", "2 calls now")
    for name <- ~w(odd closed), do: assert(has_element?(view, "#health-#{name}", "No answer"))
    assert has_element?(view, "#open-health-sick[href='/platform/cells/sick/open?page=health']")
  end

  test "a reseller's use over the cells, on its home page and the platform's list", c do
    [a, b] = cells(%{"a" => holds([]), "b" => holds([])})
    :ok = Directory.put_reseller_cells(c.reseller, ["a", "b"], @actor)

    for {cell, n} <- [{a, 2}, {b, 5}] do
      counts = %{"id" => c.reseller.id, "tenants" => n, "extensions" => n * 10, "numbers" => n}
      {:ok, _} = Directory.reseller_counts(cell, [counts])
    end

    {:ok, _} = Core.update_reseller(c.reseller, %{max_extensions: 100}, @actor)
    {conn, _} = signed_in(build_conn(), c.admin)
    {:ok, view, _} = live(conn, ~p"/reseller")
    assert render(view) =~ ~r/70\D+100/
    assert has_element?(view, "#nav-tenants[href='/reseller/cells/companies']")
    refute has_element?(view, "#nav-dids")

    {conn, _} = signed_in(build_conn(), platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/resellers")
    assert view |> element("#resellers") |> render() =~ "7 / "
  end

  test "an installation in no directory, and a cell, keep their pages", c do
    DirectoryNginx.start(fn _, _ -> {200, "{}"} end)
    DirectoryNginx.cell()
    {conn, _} = signed_in(build_conn(), platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/tenants/new")
    assert has_element?(view, "#nav-tenants[href='/platform/tenants']")
    assert has_element?(view, "#nav-calls[href='/platform/calls']")
    {theirs, _} = signed_in(build_conn(), c.admin)
    {:ok, view, html} = live(theirs, ~p"/reseller")
    assert has_element?(view, "#nav-tenants[href='/reseller/tenants']")
    assert has_element?(view, "#nav-dids")
    assert has_element?(view, "#nav-calls[href='/reseller/calls']")
    assert html =~ "Your organizations and what is left of your limits."

    for path <- ~w(companies companies/new calls) do
      assert get(conn, "/platform/cells/" <> path).status == 404
      assert get(theirs, "/reseller/cells/" <> path).status == 404
    end
  end
end
