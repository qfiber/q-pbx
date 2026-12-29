defmodule QPBX.Directory.QuestionsTest do
  @moduledoc "The directory asks its cells over HTTPS: this installation is both."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Directory.{Authority, Cell, Membership, X509}
  alias QPBX.Web.Health

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    here = Directory.membership().address
    Repo.update_all(Cell, set: [address: here])
    %{here: here}
  end

  # What was answered is shared for a few seconds.
  defp fresh do
    pid = Process.whereis(Directory.Answers)
    for {key, _} <- :sys.get_state(pid).answers, do: send(pid, {:forget, key})
  end

  test "its companies with what they use, all or one reseller's" do
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "rs"}, @actor)
    mine = tenant_fixture()
    other = tenant_fixture()
    mine |> Ecto.Changeset.change(reseller_id: r.id) |> Repo.update!()

    # Asked for a reseller only where it may be.
    assert Directory.ask_cells("companies", %{reseller: r.id}) == []
    :ok = Directory.put_reseller_cells(r, ["here"], @actor)

    assert [{%{name: "here"}, {:ok, all}}] = Directory.ask_cells("companies")
    assert Enum.sort(Enum.map(all, & &1.id)) == Enum.sort([mine.id, other.id])

    assert [{_, {:ok, [one]}}] =
             Directory.ask_cells("companies", %{reseller: r.id})

    assert %{extensions: 0, numbers: 0, suspended: false} = one
    assert {one.id, one.reseller_id} == {mine.id, r.id}
  end

  test "a call has its company's name, only of the reseller asked for" do
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "rs"}, @actor)
    :ok = Directory.put_reseller_cells(r, ["here"], @actor)
    mine = tenant_fixture()
    other = tenant_fixture()
    mine |> Ecto.Changeset.change(reseller_id: r.id) |> Repo.update!()
    for t <- [mine, other], do: live_call_fixture(t.id, "100", "101")

    assert [{_, {:ok, [_, _]}}] = Directory.ask_cells("calls")
    assert [{_, {:ok, [call]}}] = Directory.ask_cells("calls", %{reseller: r.id})
    assert {call.company, call.direction, call.from} == {mine.name, "inbound", "100"}
  end

  test "however often it is asked, one connection pool for a cell" do
    ask = fn ->
      for question <- ~w(companies calls health), do: Directory.ask_cells(question)
      fresh()
      DynamicSupervisor.count_children(Req.FinchSupervisor).active
    end

    pools = ask.()
    for _ <- 1..4, do: assert(ask.() == pools)
  end

  test "its health names only what is not in order" do
    kept = Health.current()
    on_exit(fn -> Health.put(kept) end)
    components = %{postgres: :ok, nginx: :not_configured, disk: :warning, kamailio: :error}

    components =
      Map.new(components, fn {name, status} -> {name, %{status: status, detail: ""}} end)

    Health.put(%{status: "down", components: components, checked_at: nil})

    assert [{_, {:ok, %{status: "down", failing: failing}}}] = Directory.ask_cells("health")

    assert Enum.sort(failing) == ["disk", "kamailio"]
  end

  test "a reseller that cannot be read is nobody, not everyone", ctx do
    tenant_fixture()
    key = X509.public(X509.new_key())
    asking = X509.issue("Q-PBX directory questions", key, Authority.get().private_key)

    for id <- ["", "nope", %{a: 1}], question <- ~w(companies calls) do
      conn = put_req_header(ctx.conn, "x-cell-certificate", DirectoryNginx.escaped(asking))
      assert conn |> post("/cell/#{question}", reseller: id) |> json_response(422)
    end
  end

  test "calls and health" do
    assert [{_, {:ok, []}}] = Directory.ask_cells("calls")

    assert [{_, {:ok, %{status: _, failing: _, calls: 0}}}] =
             Directory.ask_cells("health")
  end

  test "a cell that does not answer is named, the others answer", %{here: here} do
    fresh()

    {:ok, away, _} =
      Directory.invite_cell(%{name: "away", address: "https://away.example.test"}, @actor)

    assert [{%{name: "here"}, {:ok, _}}] = Directory.ask_cells("calls")

    away
    |> Ecto.Changeset.change(fingerprint: "x", address: DirectoryNginx.closed())
    |> Repo.update!()

    assert [{%{name: "away"}, {:error, text}}, {%{name: "here", address: ^here}, {:ok, _}}] =
             Directory.ask_cells("calls")

    assert is_binary(text)
    assert [_, {_, {:error, _}}] = Directory.ask_cells("no-such-question")
  end

  test "nobody else is answered: no certificate, a cell's, the front's, another directory's",
       ctx do
    escaped = &DirectoryNginx.escaped/1
    authority = Authority.get()
    name = "Q-PBX directory questions"
    issue = fn name, key -> X509.issue(name, X509.public(X509.new_key()), key) end

    ask = fn certificate ->
      ctx.conn
      |> put_req_header("x-cell-certificate", certificate)
      |> post("/cell/companies")
      |> Map.fetch!(:status)
    end

    assert post(ctx.conn, "/cell/companies").status == 404
    assert ask.(escaped.(Directory.membership().certificate)) == 404
    assert ask.(escaped.(issue.("Q-PBX directory front", authority.private_key))) == 404
    assert ask.(escaped.(issue.(name, X509.new_key()))) == 404
    assert ask.("nonsense") == 404
    asking = escaped.(issue.(name, authority.private_key))
    assert ask.(asking) == 200

    Repo.delete_all(Membership)
    assert ask.(asking) == 404
  end
end
