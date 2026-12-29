defmodule QPBX.Directory.QuestionsTest do
  @moduledoc "The directory asks its cells over HTTPS: this installation is both."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Directory.{Authority, Cell, Membership, X509}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    here = Directory.membership().address
    Repo.update_all(Cell, set: [address: here])
    %{here: here}
  end

  test "its companies with what they use, all or one reseller's" do
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "rs"}, @actor)
    mine = tenant_fixture()
    other = tenant_fixture()
    mine |> Ecto.Changeset.change(reseller_id: r.id) |> Repo.update!()

    assert [{%{name: "here"}, {:ok, %{"companies" => all}}}] = Directory.ask_cells("companies")
    assert Enum.sort(Enum.map(all, & &1["id"])) == Enum.sort([mine.id, other.id])

    assert [{_, {:ok, %{"companies" => [one]}}}] =
             Directory.ask_cells("companies", %{reseller: r.id})

    assert %{"extensions" => 0, "numbers" => 0, "suspended" => false} = one
    assert {one["id"], one["reseller_id"]} == {mine.id, r.id}
  end

  test "its health names only what is not in order" do
    kept = QPBX.Web.Health.current()
    on_exit(fn -> QPBX.Web.Health.put(kept) end)
    components = %{postgres: :ok, nginx: :not_configured, disk: :warning, kamailio: :error}

    components =
      Map.new(components, fn {name, status} -> {name, %{status: status, detail: ""}} end)

    QPBX.Web.Health.put(%{status: "down", components: components, checked_at: nil})

    assert [{_, {:ok, %{"status" => "down", "failing" => failing}}}] =
             Directory.ask_cells("health")

    assert Enum.sort(failing) == ["disk", "kamailio"]
  end

  test "a reseller that cannot be read is nobody, not everyone" do
    tenant_fixture()

    for id <- [nil, "nope", %{a: 1}],
        do: assert([{_, {:error, _}}] = Directory.ask_cells("companies", %{reseller: id}))
  end

  test "calls and health" do
    assert [{_, {:ok, %{"calls" => []}}}] = Directory.ask_cells("calls")

    assert [{_, {:ok, %{"status" => _, "failing" => _, "calls" => 0}}}] =
             Directory.ask_cells("health")
  end

  test "a cell that does not answer is named, the others answer", %{here: here} do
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
