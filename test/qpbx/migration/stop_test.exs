defmodule QPBX.Migration.StopTest do
  @moduledoc "Imports in a directory's cell when the directory goes away halfway, and run again after."
  use QPBX.Web.ConnCase, async: false
  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Migration}
  alias QPBX.Core.Reservations

  @actor {:system, "test"}
  @exports "test/fixtures/migration"

  defmodule Fake do
    @moduledoc false
    @behaviour QPBX.Core.Reservations
    def member?, do: true
    def directory?, do: false
    def beside_cells(_names, write), do: write.()
    def managed?, do: false
    def tells_alerts?, do: false
    def settings_changing, do: :ok
    def release(_, _), do: :ok

    # Answers `left` more times, then no more.
    def reserve(entries, _ticket, _organization) do
      send(Agent.get(__MODULE__, & &1.pid), :asked)

      if Agent.get_and_update(__MODULE__, &{&1.left > 0, %{&1 | left: &1.left - 1}}),
        do: {:ok, Enum.map(entries, &{&1.kind, &1.value})},
        else: :unavailable
    end
  end

  setup do
    tenant = tenant_fixture()
    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
    old = Application.fetch_env!(:qpbx, Reservations)
    on_exit(fn -> Application.put_env(:qpbx, Reservations, old) end)
    {:ok, tenant: tenant, scope: scope}
  end

  defp answers(left) do
    pid = self()
    start_supervised!({Agent, fn -> %{left: left, pid: pid} end} |> named(), restart: :temporary)
    Application.put_env(:qpbx, Reservations, Fake)
  end

  defp named({Agent, fun}),
    do: %{id: Fake, start: {Agent, :start_link, [fun, [name: Fake]]}}

  defp back, do: Agent.update(Fake, &%{&1 | left: 1_000_000})

  defp asked(n \\ 0), do: receive(do: (:asked -> asked(n + 1)), after: (0 -> n))

  defp extensions(scope) do
    for e <- Core.list_extensions(scope), into: %{}, do: {e.number, length(e.devices)}
  end

  @csv """
  number,name,mac
  201,Ann,001122334401
  202,Bob,001122334402
  203,Cat,001122334403
  204,Dan,001122334404
  """

  test "extensions from CSV: the phone's extension goes too, and the next run adds both",
       %{scope: scope} do
    answers(1)
    {:ok, report} = Migration.csv_import(:extensions, scope, @csv, @actor)
    assert %{stopped: true, items: [%{status: :new}, %{status: :skipped, notes: [why]}]} = report
    assert why =~ "the central directory does not answer"
    assert asked() == 2
    assert extensions(scope) == %{"201" => 1}

    back()
    {:ok, report} = Migration.csv_import(:extensions, scope, @csv, @actor)
    assert %{stopped: false, items: items} = report
    assert Enum.map(items, & &1.status) == [:exists, :new, :new, :new]
    assert extensions(scope) == %{"201" => 1, "202" => 1, "203" => 1, "204" => 1}
  end

  test "a phone another cell has stops nothing", %{scope: scope} do
    csv = "number,name,mac\n201,Ann,001122334401\n202,Bob,001122334401\n203,Cat,001122334403\n"
    answers(10)
    {:ok, report} = Migration.csv_import(:extensions, scope, csv, @actor)
    assert %{stopped: false, items: [_, %{status: :partial}, _]} = report
    assert extensions(scope) == %{"201" => 1, "202" => 0, "203" => 1}
  end

  test "numbers from CSV", %{tenant: tenant} do
    platform = %Core.Scope{kind: :platform}
    trunk = %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]}
    {:ok, _} = Core.create_trunk(platform, trunk, @actor)
    rows = for n <- 1..3, do: "+44207946012#{n},T,#{tenant.slug},hangup\n"
    csv = "number,trunk,company,destination_type\n#{rows}"

    answers(1)
    {:ok, report} = Migration.csv_import(:numbers, platform, csv, @actor)
    assert %{stopped: true, items: [%{status: :new}, %{status: :skipped}]} = report
    assert [%{number: "+442079460121"}] = Core.list_dids(platform)

    back()
    {:ok, %{stopped: false}} = Migration.csv_import(:numbers, platform, csv, @actor)
    dids = Core.list_dids(platform)
    assert length(dids) == 3 and Enum.all?(dids, &(&1.destination_type == "hangup"))
  end

  test "an export of another PBX, by the command", %{tenant: tenant, scope: scope} do
    path = Path.join(@exports, "fusionpbx-dental.tar.gz")
    run = fn -> QPBX.Release.fusionpbx_import(tenant.slug, path, true) end

    answers(2)

    assert capture_io(:stderr, fn ->
             assert capture_io(fn -> assert run.() == {:error, :stopped} end) =~
                      "the import stopped here"
           end) =~ "run it again later"

    assert asked() == 3
    stopped = extensions(scope)
    assert Enum.all?(stopped, fn {_, devices} -> devices > 0 end)

    back()
    assert capture_io(fn -> assert run.() == :ok end) =~ "exists  extension"
    again = extensions(scope)
    assert map_size(again) > map_size(stopped)

    whole = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    Application.put_env(:qpbx, Reservations, QPBX.Directory.Reservations)
    on_exit(fn -> :persistent_term.erase({QPBX.Directory.Reservations, :member}) end)
    {:ok, dry} = Migration.fusionpbx_dry_run(whole, path)
    assert map_size(again) == Enum.count(dry.items, &(&1.kind == :extension))
  end

  test "the page and /v1 say so", %{tenant: tenant, scope: scope} do
    conn = signed_in_conn(build_conn(), user_fixture(tenant, "tenant_admin"))
    {_, token} = api_key_fixture(scope, ["read", "write", "admin"])
    answers(0)

    {:ok, view, _} = live(conn, ~p"/app/extensions/import")
    file = %{name: "e.csv", content: @csv, type: "text/csv"}
    view |> file_input("#upload-form", :csv, [file]) |> render_upload("e.csv")
    view |> form("#upload-form") |> render_submit()
    html = view |> element("#do-import") |> render_click()
    assert html =~ "The import stopped"
    refute html =~ "Imported. Check"

    reply =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "text/csv")
      |> post("/v1/extensions/import?apply=true", @csv)
      |> json_response(200)

    assert %{"data" => %{"stopped" => true, "items" => [%{"status" => "skipped"}]}} = reply
    assert extensions(scope) == %{}
  end
end
