defmodule QPBX.Directory.ReservationsTest do
  @moduledoc "A cell's names in a real directory, over HTTPS: this installation plays both parts."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx}
  alias QPBX.Core.{Scope, User}
  alias QPBX.Directory.{Entry, Heartbeat, Membership, Refusals, Reservations}
  alias QPBX.Repo

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do: DirectoryNginx.setup_directory()

  defp join do
    {_, token} = invite("here")
    {:ok, _} = Directory.join(DirectoryNginx.start(), token, @actor)
    :ok
  end

  defp invite(name) do
    {:ok, cell, token} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.example.test"}, @actor)

    {cell, token}
  end

  # Another cell has a name.
  defp theirs(kind, value) do
    {cell, _} = invite("there")
    {:ok, %{taken: []}} = Directory.reserve_names(cell, [%{"kind" => kind, "value" => value}], 1)
    cell
  end

  defp cell_of(kind, value) do
    with %{name: name} <- Directory.lookup(kind, value), do: name
  end

  defp address(url), do: Repo.update_all(Membership, set: [address: url])

  # As if an hour, and the longest time a change is being written, had passed.
  defp later do
    Repo.update_all(Membership, set: [reconcile_after: nil])
    Repo.update_all(Entry, set: [ticket: 1])
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("did not happen")
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  test "a new name is reserved, one of another cell's refused, a deleted one released" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)
    scope = %Scope{kind: :tenant, tenant_id: tenant.id}
    join()
    theirs("user_email", "taken@example.com")

    {:ok, user} = Core.invite_user(scope, %{email: "Mine@example.com", name: "U"}, @actor)
    assert cell_of("user_email", "mine@example.com") == "here"
    assert Repo.get_by(Entry, value: "mine@example.com").organization_id == tenant.id

    assert {:error, cs} =
             Core.invite_user(scope, %{email: "Taken@example.com", name: "U"}, @actor)

    assert [email: {"has already been taken", _}] = cs.errors
    refute Repo.get_by(User, email: "taken@example.com")

    {:ok, _} = Core.delete_user(scope, user.id, @actor)
    eventually(fn -> cell_of("user_email", "mine@example.com") == nil end)
    assert cell_of("user_email", "taken@example.com") == "there"
  end

  test "a directory that is down, or never answers: refused soon, deletions and the rest go on" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)
    scope = %Scope{kind: :tenant, tenant_id: tenant.id}
    {_, token} = api_key_fixture(scope, ["read", "write", "admin"])
    old = user_fixture(tenant, "tenant_user")
    join()

    hangs = DirectoryNginx.start(fn _conn, _body -> receive(do: (:never -> {200, "{}"})) end)

    for url <- [DirectoryNginx.closed(), hangs] do
      address(url)

      {micros, result} =
        :timer.tc(fn -> Core.invite_user(scope, %{email: "n@example.com", name: "N"}, @actor) end)

      assert {:error, %Ecto.Changeset{errors: [email: {"cannot be saved now" <> _, _}]}} = result
      assert micros < 7_000_000
      refute Repo.get_by(User, email: "n@example.com")
    end

    address(DirectoryNginx.closed())

    # Through /v1: not kept for the same Idempotency-Key, so a retry can go through.
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("idempotency-key", "once")
      |> post("/v1/users", %{email: "n@example.com", name: "N"})

    assert %{"error" => %{"code" => "directory_unavailable", "details" => %{"email" => [_]}}} =
             json_response(conn, 503)

    address(hangs)
    {micros, {:ok, _}} = :timer.tc(fn -> Core.delete_user(scope, old.id, @actor) end)
    assert micros < 1_000_000
    assert {:ok, _} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
  end

  test "the portal says so on the form" do
    # Signed in as on a cell: a directory sends its users to theirs. `join/0` makes it one again.
    Application.put_env(:qpbx, Directory, [])
    %{conn: conn, scope: scope} = QPBX.Web.ConnCase.sign_in_tenant_admin(%{conn: build_conn()})
    join()
    address(DirectoryNginx.closed())
    {:ok, view, _} = live(conn, ~p"/app/users")
    user = %{name: "N", email: "n@example.com", role: "tenant_user"}
    html = view |> form("#invite-form", user: user) |> render_submit()
    assert html =~ "the central directory does not answer"
    refute Repo.get_by(User, email: "n@example.com")

    Repo.insert!(%Core.SsoSettings{
      tenant_id: scope.tenant_id,
      issuer: "https://i.example",
      client_id: "c",
      client_secret: "s",
      provider: %{},
      email_domains: ["example.com"]
    })

    {:ok, view, _} = live(conn, ~p"/app/single-sign-on")
    assert render_click(view, "new_token") =~ "the central directory does not answer"
  end

  test "SCIM is asked to try again later" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)

    Repo.insert!(%Core.SsoSettings{
      tenant_id: tenant.id,
      issuer: "https://i.example",
      client_id: "c",
      client_secret: "s",
      provider: %{},
      email_domains: ["example.com"],
      scim_token_hash: :crypto.hash(:sha256, "scim_x")
    })

    join()
    address(DirectoryNginx.closed())

    assert build_conn()
           |> put_req_header("authorization", "Bearer scim_x")
           |> post("/scim/v2/Users", %{
             userName: "n@example.com",
             emails: [%{value: "n@example.com"}]
           })
           |> Map.fetch!(:status) == 503
  end

  test "an answer that makes no sense is no reservation" do
    scope = %Scope{kind: :tenant, tenant_id: DirectoryNginx.older(fn -> tenant_fixture() end).id}
    join()

    for body <- [~s({}), ~s({"taken":[1]}), ~s({"taken":[{"kind":"slug","value":"x"}]})] do
      address(DirectoryNginx.start(fn _conn, _body -> {200, body} end))
      result = Core.invite_user(scope, %{email: "n@example.com", name: "N"}, @actor)
      assert {:error, %Ecto.Changeset{} = cs} = result
      assert Core.Reservations.refusal(cs) == :unavailable
    end
  end

  test "joining with names another cell has: kept, shown, and changed by nobody" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture(%{slug: "both"}) end)
    user = user_fixture(tenant)
    there = theirs("slug", "both")
    join()
    assert capture_io(&QPBX.Release.directory_status/0) =~ "names compared\tnever"

    assert Reservations.reconcile() == :ok
    assert cell_of("user_email", user.email) == "here"
    assert cell_of("domain", tenant.sip_domain) == "here"
    assert cell_of("slug", "both") == "there"
    assert %{conflict_count: 1, conflicts: [%{"kind" => "slug"}]} = Directory.membership()

    status = capture_io(&QPBX.Release.directory_status/0)
    assert status =~ "names another cell has\t1\n\tslug\tboth\n"
    refute status =~ "there"
    assert Core.get_tenant(tenant.id).slug == "both"

    # Not again within the hour; then the conflict is gone once the other cell gave the name up.
    {:ok, _} = Directory.remove_cell(there.name, @actor)
    {:ok, _} = Directory.release_cell(there.name, @actor)
    Reservations.reconcile()
    assert Directory.membership().conflict_count == 1
    later()
    Reservations.reconcile()
    assert Directory.membership().conflict_count == 0
    assert cell_of("slug", "both") == "here"
  end

  test "reconciliation removes what was never written or not released, nothing being written" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)
    scope = %Scope{kind: :tenant, tenant_id: tenant.id}
    join()
    theirs("slug", "theirs")

    # Reserved, then the write was cut off.
    write = fn answer ->
      cs = User.changeset(%User{tenant_id: tenant.id}, %{email: "x@example.com", name: "X"})
      Core.Reservations.write(cs, @actor, answer)
    end

    assert_raise RuntimeError, fn -> write.(fn -> raise "cut off" end) end

    assert cell_of("user_email", "x@example.com") == "here"
    # Just now: it may still be on its way into the database.
    Reservations.reconcile()
    assert cell_of("user_email", "x@example.com") == "here"

    {:ok, user} = Core.invite_user(scope, %{email: "y@example.com", name: "Y"}, @actor)
    url = Directory.membership().address
    address(DirectoryNginx.closed())
    {:ok, _} = Core.delete_user(scope, user.id, @actor)
    Process.sleep(200)
    address(url)
    assert cell_of("user_email", "y@example.com") == "here"

    later()
    Reservations.reconcile()
    assert cell_of("user_email", "x@example.com") == nil
    assert cell_of("user_email", "y@example.com") == nil
    assert cell_of("slug", tenant.slug) == "here"
    assert cell_of("slug", "theirs") == "there"

    # One that failed needs no reconciliation.
    assert {:error, :rolled_back} = write.(fn -> {:error, :rolled_back} end)
    eventually(fn -> cell_of("user_email", "x@example.com") == nil end)
  end

  test "at a limit of the directory the cell says so, and compares what it can" do
    scope = %Scope{kind: :tenant, tenant_id: DirectoryNginx.older(fn -> tenant_fixture() end).id}
    {_, token} = api_key_fixture(scope, ["read", "write", "admin"])
    join()
    {:ok, _} = Core.update_platform_limits(%{directory_names_per_cell: 1000}, @actor)
    here = Repo.one!(Directory.Cell)

    for range <- [1..500, 501..1000] do
      names = for n <- range, do: %{"kind" => "slug", "value" => "s#{n}"}
      {:ok, _} = Directory.reserve_names(here, names, System.os_time(:microsecond))
    end

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/v1/users", %{email: "n@example.com", name: "N"})

    assert %{"error" => %{"code" => "directory_limited"} = error} = json_response(conn, 503)
    assert ["cannot be saved: a limit" <> _] = error["details"]["email"]

    Reservations.reconcile()
    assert %{reconciled_at: %DateTime{}, last_error: error} = Directory.membership()
    assert error =~ "holds as many names"
  end

  test "a reconciliation cut off removes nothing and is tried again" do
    DirectoryNginx.older(fn -> tenant_fixture() end)
    join()
    m = Directory.membership()

    {:ok, %{taken: []}} =
      Directory.reserve_names(
        Repo.one!(from c in Directory.Cell, where: c.name == "here"),
        [%{"kind" => "slug", "value" => "left"}],
        1
      )

    address(DirectoryNginx.closed())
    Reservations.reconcile()
    assert %{reconciled_at: nil, last_error: "reconciliation: " <> _} = Directory.membership()
    assert cell_of("slug", "left") == "here"

    # Not at once, and later each time, up to the usual hour.
    wait = fn -> DateTime.diff(Directory.membership().reconcile_after, DateTime.utc_now()) end
    assert_in_delta wait.(), 300, 10
    address(m.address)
    Reservations.reconcile()
    assert cell_of("slug", "left") == "here"

    address(DirectoryNginx.closed())

    for seconds <- [600, 1200, 2400, 3600, 3600] do
      Repo.update_all(Membership, set: [reconcile_after: DateTime.utc_now(:second)])
      Reservations.reconcile()
      assert_in_delta wait.(), seconds, 10
    end

    address(m.address)
    Repo.update_all(Membership, set: [reconcile_after: nil])
    Reservations.reconcile()
    assert cell_of("slug", "left") == nil
    assert %{reconcile_tries: 0} = Directory.membership()
    assert_in_delta wait.(), 3600, 10
  end

  test "an organization that tries many names of other cells stops only itself, for an hour" do
    [one, two] =
      for _ <- 1..2 do
        user = user_fixture(DirectoryNginx.older(fn -> tenant_fixture() end))
        {%Scope{kind: :tenant, tenant_id: user.tenant_id}, user}
      end

    {_, token} = api_key_fixture(elem(one, 0), ["read", "write", "admin"])
    join()
    theirs("user_email", "taken@example.com")
    {:ok, _} = Core.update_platform_limits(%{directory_taken_per_organization: 10}, @actor)

    invite = fn {scope, _}, email, actor ->
      case Core.invite_user(scope, %{email: email, name: "U"}, actor) do
        {:ok, _} -> :ok
        {:error, cs} -> {Core.Reservations.refusal(cs), cs.errors[:email] |> elem(0)}
      end
    end

    admin = elem(one, 1)
    # The platform's own tries are nobody's.
    for _ <- 1..11, do: assert({:taken, _} = invite.(one, "taken@example.com", @actor))
    for _ <- 1..10, do: assert({:taken, _} = invite.(one, "taken@example.com", admin))

    assert {:limited, "cannot be saved: too many names" <> _} =
             invite.(one, "free@example.com", admin)

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/v1/users", %{email: "free@example.com", name: "N"})

    assert %{"error" => %{"code" => "directory_limited"}} = json_response(conn, 503)

    assert invite.(two, "two@example.com", elem(two, 1)) == :ok
    assert invite.(one, "platform@example.com", @actor) == :ok

    hour_ago = DateTime.add(DateTime.utc_now(:second), -3600)
    Repo.update_all(Refusals, set: [since: hour_ago])
    assert invite.(one, "free@example.com", admin) == :ok
    assert {:taken, _} = invite.(one, "taken@example.com", admin)
    assert %{count: 1} = Repo.one(Refusals)
  end

  test "the heartbeat starts the reconciliation" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)
    join()
    send(start_supervised!(Heartbeat), :beat)
    eventually(fn -> Directory.membership().reconciled_at != nil end)
    assert cell_of("slug", tenant.slug) == "here"
  end

  test "another database at the directory: the names are compared at once, also when it moved meanwhile" do
    tenant = DirectoryNginx.older(fn -> tenant_fixture() end)
    join()
    due? = fn -> Directory.membership().reconcile_after == nil end

    Reservations.reconcile()
    refute due?.()
    # Heard for the first time, as after an upgrade; then the same again.
    for _ <- 1..2 do
      Membership.beat()
      assert Directory.membership().database == Directory.database_history()
      refute due?.()
    end

    # The directory is back at a moment before the name was reserved.
    Repo.delete_all(from e in Entry, where: e.value == ^tenant.slug)
    Repo.update_all(Membership, set: [database: "0000000A"])
    before = Directory.membership()
    Membership.beat()
    assert due?.()
    Reservations.reconcile()
    assert cell_of("slug", tenant.slug) == "here"
    refute due?.()

    # A comparison that began before that.
    Membership.reconciled(before, {:ok, [], false})
    assert due?.()
  end

  test "a directory of an older release says nothing of its database" do
    DirectoryNginx.older(fn -> tenant_fixture() end)
    join()
    Reservations.reconcile()

    address(DirectoryNginx.start({DirectoryNginx.Elsewhere, {self(), nil, nil}}))

    Membership.beat()
    assert %{database: nil, last_success_at: %DateTime{}} = m = Directory.membership()
    assert m.reconcile_after != nil
  end

  test "a join makes a member of an installation already asked" do
    refute Reservations.member?()
    join()
    assert Reservations.member?()
  end
end
