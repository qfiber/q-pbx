defmodule QPBX.Directory.ResellerUseTest do
  @moduledoc "A reseller's limits over all cells (G-6): this installation is the directory, then a cell."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.{Reseller, Scope}
  alias QPBX.Directory.Membership

  defmodule BusyOnce do
    @moduledoc false
    import Plug.Conn
    def init(asked), do: asked

    def call(conn, asked) do
      :counters.add(asked, 1, 1)

      {status, body} =
        if :counters.get(asked, 1) == 1,
          do: {429, ~s({"error":"busy"})},
          else: {200, ~s({"time":"now"})}

      conn |> put_resp_content_type("application/json") |> send_resp(status, body)
    end
  end

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    plan = plan_fixture()
    %{plan: plan, r: reseller(plan)}
  end

  defp reseller(plan) do
    n = System.unique_integer([:positive])
    {:ok, r} = Core.create_reseller(%{name: "R #{n}", slug: "r#{n}", plan_ids: [plan.id]}, @actor)
    r
  end

  defp cell(name) do
    {:ok, cell, _} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.test"}, @actor)

    cell
    |> Ecto.Changeset.change(fingerprint: name, joined_at: DateTime.utc_now(:second))
    |> Repo.update!()
  end

  defp counts(id, t, e, n), do: %{"id" => id, "tenants" => t, "extensions" => e, "numbers" => n}
  defp use_of(r), do: Directory.reseller_use([r])[r.id]

  defp company(r, plan) do
    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    t
  end

  # A copy of the directory's elsewhere.
  defp copy(r, attrs) do
    r |> Ecto.Changeset.change(Map.put(attrs, :from_directory, true)) |> Repo.update!()
  end

  # A heartbeat to a directory that answers `resellers`; the reseller after it.
  defp told(r, resellers) do
    DirectoryNginx.cell_at(%{resellers: resellers}, fn _ -> %{} end)
    Membership.beat()
    assert Directory.membership().last_error == nil
    Repo.get!(Reseller, r.id)
  end

  describe "on the directory" do
    test "each cell is told what the others have, the directory's own too", %{r: r, plan: plan} do
      {a, b} = {cell("a"), cell("b")}
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      company(r, plan)

      assert {:ok, [first]} = Directory.reseller_counts(a, [counts(r.id, 2, 20, 3)])
      assert first == %{id: r.id, tenants: 1, extensions: 0, numbers: 0}
      assert {:ok, [second]} = Directory.reseller_counts(b, [counts(r.id, 5, 50, 0)])
      assert second == %{id: r.id, tenants: 3, extensions: 20, numbers: 3}
      assert use_of(r) == %{tenants: 8, extensions: 70, numbers: 3}

      # A cell that says nothing counts with its last numbers.
      assert {:ok, []} = Directory.reseller_counts(a, [])
      assert use_of(r).tenants == 8
    end

    test "a reseller that may not be in the cell is neither counted nor told", c do
      {a, b} = {cell("a"), cell("b")}
      other = reseller(c.plan)
      :ok = Directory.put_reseller_cells(c.r, ["a"], @actor)
      :ok = Directory.put_reseller_cells(other, ["b"], @actor)
      {:ok, _} = Directory.reseller_counts(b, [counts(other.id, 4, 4, 4)])

      ids = [other.id, c.r.id, Ecto.UUID.generate()]
      list = for id <- ids, do: counts(id, 9, 9, 9)
      assert {:ok, [%{id: id}]} = Directory.reseller_counts(a, list)
      assert id == c.r.id
      assert use_of(other) == %{tenants: 4, extensions: 4, numbers: 4}
    end

    test "gone with the cell, or the reseller's place in it; kept where it stays", %{r: r} do
      {a, b} = {cell("a"), cell("b")}
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      {:ok, _} = Directory.reseller_counts(a, [counts(r.id, 1, 1, 1)])
      {:ok, _} = Directory.reseller_counts(b, [counts(r.id, 2, 2, 2)])

      :ok = Directory.put_reseller_cells(r, ["b"], @actor)
      assert use_of(r).tenants == 2
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      assert use_of(r).tenants == 2

      {:ok, _} = Directory.remove_cell("b", @actor)
      assert use_of(r).tenants == 0
    end

    test "a removed cell counts nothing any more", %{r: r} do
      a = cell("a")
      {:ok, _} = Directory.remove_cell("a", @actor)
      assert Directory.reseller_counts(a, [counts(r.id, 1, 1, 1)]) == {:error, :unknown_cell}
    end

    test "a list of another shape is refused whole, by the heartbeat too", %{r: r} do
      a = cell("a")
      :ok = Directory.put_reseller_cells(r, ["a"], @actor)
      good = counts(r.id, 1, 1, 1)

      for bad <- [
            "x",
            %{},
            [good, "x"],
            [Map.delete(good, "numbers")],
            [%{good | "id" => "x"}],
            [%{good | "tenants" => -1}],
            [%{good | "tenants" => 1.0}],
            [%{good | "extensions" => 1_000_000_001}],
            [%{good | "numbers" => "1"}],
            List.duplicate(good, 501)
          ],
          do: assert(Directory.reseller_counts(a, bad) == {:error, :invalid_request})

      assert use_of(r).tenants == 0
      mine = DirectoryNginx.escaped(Directory.membership().certificate)

      beat = fn body ->
        build_conn()
        |> Plug.Test.put_peer_data(%{address: {127, 0, 0, 1}, port: 1, ssl_cert: nil})
        |> put_req_header("x-cell-certificate", mine)
        |> post("/directory/heartbeat", body)
      end

      assert beat.(%{resellers: [%{id: "x"}]}).status == 422
      # An older cell.
      assert %{"resellers" => []} = beat.(%{}) |> json_response(200)
    end

    test "sums stay within what a cell takes", %{r: r} do
      {a, b, c} = {cell("a"), cell("b"), cell("c")}
      :ok = Directory.put_reseller_cells(r, ["a", "b", "c"], @actor)
      most = 1_000_000_000
      for x <- [a, b], do: Directory.reseller_counts(x, [counts(r.id, most, most, most)])
      assert {:ok, [%{tenants: ^most}]} = Directory.reseller_counts(c, [counts(r.id, 0, 0, 0)])
    end
  end

  describe "in a cell" do
    test "its heartbeat counts its copies and keeps the others' totals", %{r: r, plan: plan} do
      t = company(r, plan)
      scope = %Scope{kind: :tenant, tenant_id: t.id}
      {:ok, _} = Core.create_extension(scope, %{number: "100", name: "A"}, @actor)
      own = reseller(plan)
      copy(r, %{})

      r = told(r, [counts(r.id, 3, 30, 4)])
      assert_received {:heartbeat, %{"resellers" => [sent]}}
      assert sent == counts(r.id, 1, 1, 0)
      assert {r.elsewhere_tenants, r.elsewhere_extensions, r.elsewhere_numbers} == {3, 30, 4}
      assert use_of(r) == %{tenants: 4, extensions: 31, numbers: 4}
      assert use_of(own) == %{tenants: 0, extensions: 0, numbers: 0}

      # Down: the last totals hold.
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      Membership.beat()
      assert Repo.get!(Reseller, r.id).elsewhere_tenants == 3
    end

    test "an older or a lying directory's answer changes nothing", %{r: r, plan: plan} do
      own = reseller(plan)
      r = copy(r, %{elsewhere_tenants: 3})

      for bad <- [
            nil,
            "x",
            [%{"id" => r.id}],
            [counts(r.id, -1, 0, 0)],
            [counts(r.id, 7, 7, 7), counts(own.id, 7, 7, 7)]
          ] do
        assert told(r, bad).elsewhere_tenants == 3
        assert Repo.get!(Reseller, own.id).elsewhere_tenants == 0
      end
    end

    test "one the directory does not name, or has no more, has nothing elsewhere", c do
      other = reseller(c.plan)
      content = DirectoryNginx.content()
      r = copy(c.r, %{elsewhere_tenants: 3, elsewhere_extensions: 3, elsewhere_numbers: 3})
      other = copy(other, %{elsewhere_tenants: 3})
      assert told(r, [counts(other.id, 5, 5, 5)]).elsewhere_tenants == 0
      assert Repo.get!(Reseller, other.id).elsewhere_tenants == 5
      assert told(r, []).elsewhere_numbers == 0
      assert Repo.get!(Reseller, other.id).elsewhere_tenants == 0

      # Kept for its company, deleted there.
      company(r, c.plan)
      r |> Ecto.Changeset.change(elsewhere_tenants: 3) |> Repo.update!()

      content =
        update_in(content["resellers"], fn rows -> Enum.reject(rows, &(&1["id"] == r.id)) end)

      assert %{settings_error: nil} = DirectoryNginx.copy(content)

      assert %{directory_removed_at: %DateTime{}, elsewhere_tenants: 0} =
               Repo.get!(Reseller, r.id)
    end

    test "the limits on companies, extensions and numbers count the others'", c do
      %{r: r, plan: plan} = c
      t = company(r, plan)
      copy(r, %{max_tenants: 5, max_extensions: 5, max_numbers: 5})
      scope = %Scope{kind: :tenant, tenant_id: t.id}
      trunk = %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]}
      {:ok, trunk} = Core.create_trunk(@platform, trunk, @actor)

      add = fn n ->
        tenant = %{
          name: "T#{n}",
          slug: "t-#{n}",
          plan_id: plan.id,
          reseller_id: r.id,
          timezone: "UTC"
        }

        did = %{number: "+972255500#{n}", trunk_id: trunk.id, reseller_id: r.id}

        [
          Core.create_tenant(tenant, @actor),
          Core.create_extension(scope, %{number: "#{n}", name: "A"}, @actor),
          Core.create_did(@platform, did, @actor)
        ]
      end

      # One company, no extension and no number here.
      told(r, [counts(r.id, 4, 5, 5)])
      assert [{:error, _}, {:error, _}, {:error, _}] = add.(101)
      told(r, [counts(r.id, 3, 4, 4)])
      assert [{:ok, _}, {:ok, _}, {:ok, _}] = add.(102)
      assert [{:error, _}, {:error, _}, {:error, _}] = add.(103)
    end

    test "leaving the directory drops the others' totals", %{r: r, plan: plan} do
      company(r, plan)
      content = DirectoryNginx.content()
      copy(r, %{})
      assert %{settings_error: nil} = DirectoryNginx.copy(content)
      assert told(r, [counts(r.id, 3, 30, 4)]).elsewhere_numbers == 4
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      ExUnit.CaptureIO.capture_io(fn -> QPBX.Release.directory_leave() end)
      r = Repo.get!(Reseller, r.id)
      refute r.from_directory
      assert {r.elsewhere_tenants, r.elsewhere_extensions, r.elsewhere_numbers} == {0, 0, 0}
    end

    test "its heartbeat goes again while the directory is busy with another request of this cell" do
      asked = :counters.new(1, [])
      address = DirectoryNginx.start({BusyOnce, asked})
      Repo.update_all(Membership, set: [address: address])
      DirectoryNginx.cell()
      Membership.beat()
      assert :counters.get(asked, 1) == 2
      assert %{last_error: nil, last_success_at: %DateTime{}} = Directory.membership()
    end

    test "501 copies go in two heartbeats", %{r: r} do
      now = DateTime.utc_now(:second)
      copy(r, %{})
      row = %{from_directory: true, inserted_at: now, updated_at: now}
      rows = for n <- 1..500, do: Map.merge(row, %{name: "C#{n}", slug: "c#{n}"})
      Repo.insert_all(Reseller, rows)
      told(r, [])
      assert_received {:heartbeat, %{"resellers" => first}}
      assert_received {:heartbeat, %{"resellers" => second, "sessions" => []}}
      assert {length(first), length(second)} == {500, 1}
    end
  end
end
