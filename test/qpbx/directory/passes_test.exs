defmodule QPBX.Directory.PassesTest do
  @moduledoc """
  A pass from the directory into a cell, and what becomes of its session. One installation plays both parts;
  `leaves/1` takes the directory's own account away, so that the pass can make the cell's copy.
  """
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.{AuditLog, Reseller, UserSession}
  alias QPBX.Directory.{Membership, Pass, Passes, X509}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    admin = platform_admin_fixture()
    {:ok, admin: admin, session: session(admin), here: cell("here")}
  end

  # A reseller that may be in the cell `here`, and its admin.
  defp reseller_here do
    {reseller, admin} = reseller_admin_fixture()
    :ok = Directory.put_reseller_cells(reseller, ["here"], @actor)
    {reseller, admin}
  end

  defp session(account), do: account |> Core.create_session(%{}) |> elem(1)
  defp cell(name), do: Enum.find(Directory.list_cells(), &(&1.name == name))

  defp other_cell do
    {:ok, _, token} =
      Directory.invite_cell(%{name: "other", address: "https://other.test"}, @actor)

    {:ok, certificate, _} = Directory.accept_cell(token, X509.request(X509.new_key()))
    {cell("other"), certificate}
  end

  defp pass(account, session, name \\ "here") do
    {:ok, _, token} = Directory.issue_pass(name, account, session)
    token
  end

  defp entered(account, session) do
    {:ok, person} = account |> pass(session) |> Directory.take_pass()
    Repo.delete!(account)
    {:ok, copy, token, _} = Directory.enter(person, %{ip: "192.0.2.1", user_agent: "t"})
    {copy, token}
  end

  defp live?(token), do: match?({:ok, _, _}, Core.fetch_session(token, touch: false))

  defp age(%{id: id}, seconds) do
    at = DateTime.add(DateTime.utc_now(), -seconds)
    Repo.update_all(where(UserSession, id: ^id), set: [last_seen_at: at])
  end

  test "is given for a joined cell, kept as a hash and audited with the cell's name", c do
    assert {:ok, "https://here.example.test", token} =
             Directory.issue_pass("here", c.admin, c.session)

    assert byte_size(token) == 43
    assert [%{used_at: nil} = pass] = Repo.all(Pass)
    assert pass.token_hash == :crypto.hash(:sha256, token)
    assert DateTime.diff(pass.expires_at, DateTime.utc_now()) in 28..30

    assert [%{target_label: "here"} = log] =
             Repo.all(where(AuditLog, action: "directory.pass_issued"))

    assert log.actor_id == c.admin.id
    refute inspect(log) =~ token

    {:ok, _, _} = Directory.invite_cell(%{name: "invited", address: "https://i.test"}, @actor)
    other_cell()
    {:ok, _} = Directory.remove_cell("other", @actor)

    for name <- ["invited", "other", "nobody"],
        do: assert(Directory.issue_pass(name, c.admin, c.session) == {:error, :not_found})

    assert Enum.map(Directory.joined_cells(), & &1.name) == ["here"]
  end

  test "says who they are, once, and never a secret", c do
    token = pass(c.admin, c.session)
    assert {:ok, person} = Directory.redeem_pass(c.here, token)

    assert person == %{
             pass: Repo.one!(Pass).id,
             kind: "platform_admin",
             id: c.admin.id,
             email: c.admin.email,
             name: c.admin.name,
             locale: c.admin.locale,
             reseller_id: nil,
             terms_version: Core.terms_version(),
             handed_up: false,
             page: nil
           }

    assert Directory.redeem_pass(c.here, token) == {:error, :invalid_pass}
    {reseller, admin} = reseller_here()
    assert {:ok, person} = Directory.redeem_pass(c.here, pass(admin, session(admin)))
    assert %{kind: "reseller_admin", reseller_id: id} = person
    assert id == reseller.id
  end

  test "is refused for a cell removed and back until the reseller is let into it again" do
    {reseller, admin} = reseller_here()
    session = session(admin)
    {:ok, _} = Directory.remove_cell("here", @actor)
    cell = %{name: "here", address: "https://here.example.test"}
    {:ok, _, token} = Directory.invite_cell(cell, @actor, true)
    request = Directory.X509.request(Directory.X509.new_key())
    {:ok, _, _} = Directory.accept_cell(token, request)
    assert Directory.issue_pass("here", admin, session) == {:error, :not_found}
    :ok = Directory.put_reseller_cells(reseller, ["here"], @actor)
    assert {:ok, _, _} = Directory.issue_pass("here", admin, session)
  end

  test "is refused to another cell, which does not use it up", c do
    {other, _} = other_cell()
    token = pass(c.admin, c.session)
    assert Directory.redeem_pass(other, token) == {:error, :invalid_pass}
    assert {:ok, _} = Directory.redeem_pass(c.here, token)
  end

  test "is refused after 30 seconds, after signing out, and once the reseller is suspended", c do
    late = pass(c.admin, c.session)
    Repo.update_all(Pass, set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])
    assert Directory.redeem_pass(c.here, late) == {:error, :invalid_pass}

    signed_out = pass(c.admin, c.session)
    Core.revoke_sessions(c.admin, @actor)
    assert Directory.redeem_pass(c.here, signed_out) == {:error, :invalid_pass}

    {reseller, admin} = reseller_here()
    suspended = pass(admin, session(admin))

    Repo.update_all(where(Reseller, id: ^reseller.id),
      set: [suspended_at: DateTime.utc_now(:second)]
    )

    assert Directory.redeem_pass(c.here, suspended) == {:error, :invalid_pass}

    for junk <- [nil, "", 7, %{}, "x"],
        do: assert(Directory.redeem_pass(c.here, junk) == {:error, :invalid_pass})
  end

  test "a reseller's admin only gets into the cells it may be in, also when that ends meanwhile",
       c do
    other_cell()
    {reseller, admin} = reseller_here()
    session = session(admin)
    assert Directory.issue_pass("other", admin, session) == {:error, :not_found}
    token = pass(admin, session)
    :ok = Directory.put_reseller_cells(reseller, ["other"], @actor)
    assert Directory.redeem_pass(c.here, token) == {:error, :invalid_pass}
    assert Directory.issue_pass("here", admin, session) == {:error, :not_found}
    assert {:ok, "https://other.test", _} = Directory.issue_pass("other", admin, session)
  end

  test "over HTTP: the cell's own certificate only, and every refusal the same", c do
    {_, der} = other_cell()
    certificate = DirectoryNginx.escaped(der)
    token = pass(c.admin, c.session)
    mine = DirectoryNginx.escaped(Directory.membership().certificate)

    ask = fn certificate, token ->
      build_conn()
      |> Plug.Test.put_peer_data(%{address: {127, 0, 0, 1}, port: 1, ssl_cert: nil})
      |> put_req_header("x-cell-certificate", certificate)
      |> post("/directory/pass", %{token: token})
    end

    assert ask.("junk", token) |> json_response(401) == %{"error" => "unknown_cell"}
    refused = ask.(certificate, token)
    assert json_response(refused, 422) == %{"error" => "invalid_pass"}
    assert ask.(mine, "x").resp_body == refused.resp_body
    assert %{"email" => email} = reply = ask.(mine, token) |> json_response(200)
    assert email == to_string(c.admin.email)

    assert reply |> Map.keys() |> Enum.sort() ==
             ~w(email handed_up id kind locale name page pass reseller_id terms_version)

    assert ask.(mine, token).resp_body == refused.resp_body

    Application.put_env(:qpbx, Directory, [])
    assert ask.(mine, token).status == 404
  end

  test "a cell tells a refused pass from a directory that does not answer", c do
    assert Directory.take_pass("x") == {:error, :invalid_pass}
    assert Directory.take_pass(nil) == {:error, :invalid_pass}
    assert Directory.take_pass(String.duplicate("a", 43)) == {:error, :invalid_pass}
    token = pass(c.admin, c.session)
    Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
    assert Directory.take_pass(token) == {:error, :unavailable}
    assert Repo.one!(Pass).used_at == nil
  end

  test "the heartbeat ends the session once the one on the directory is over", c do
    {admin, token} = entered(c.admin, c.session)
    own = platform_admin_fixture()
    {own_token, _} = Core.create_session(own, %{})
    Membership.beat()
    assert live?(token)

    Core.revoke_session(admin, c.session.id, @actor)
    Membership.beat()
    refute live?(token)
    assert live?(own_token)
  end

  test "and once a reseller is suspended there", c do
    {reseller, admin} = reseller_admin_fixture()
    pass_id = Ecto.UUID.generate()
    session = session(admin)
    used(c.here, pass_id, admin, session)
    ask = &Directory.ended_sessions(c.here, [%{"id" => &1, "used" => true}])
    assert ask.(pass_id) == {:ok, []}

    Repo.update_all(where(Reseller, id: ^reseller.id),
      set: [suspended_at: DateTime.utc_now(:second)]
    )

    assert ask.(pass_id) == {:ok, [pass_id]}
  end

  defp used(cell, id, account, session, kind \\ "reseller_admin") do
    now = DateTime.utc_now()

    Repo.insert!(%Pass{
      id: id,
      cell_id: cell.id,
      token_hash: :crypto.strong_rand_bytes(32),
      account_type: kind,
      account_id: account.id,
      session_id: session.id,
      expires_at: now,
      used_at: now
    })
  end

  test "use of the cell keeps the directory's session in use; an idle one does not", c do
    {_, token} = entered(c.admin, c.session)
    seen = fn -> Repo.get!(UserSession, c.session.id).last_seen_at end
    {:ok, _, here} = Core.fetch_session(token, touch: false)

    age(c.session, 300)
    age(here, 200)
    Membership.beat()
    assert DateTime.diff(DateTime.utc_now(), seen.()) >= 300

    age(here, 5)
    Membership.beat()
    assert DateTime.diff(DateTime.utc_now(), seen.()) < 5

    age(c.session, Core.session_idle_timeout() + 5)
    Membership.beat()
    refute live?(token)
  end

  test "a cell can neither ask about nor keep alive another cell's sessions", c do
    id = Ecto.UUID.generate()
    used(c.here, id, c.admin, c.session, "platform_admin")
    age(c.session, 300)
    {other, _} = other_cell()
    asked = [%{"id" => id, "used" => true}]
    assert Directory.ended_sessions(other, asked) == {:ok, [id]}

    assert DateTime.diff(DateTime.utc_now(), Repo.get!(UserSession, c.session.id).last_seen_at) >=
             300

    assert Directory.ended_sessions(c.here, asked) == {:ok, []}
  end

  test "a cell's list is bounded and whole", c do
    one = %{"id" => Ecto.UUID.generate(), "used" => false}
    assert {:ok, [_ | _]} = Directory.ended_sessions(c.here, List.duplicate(one, 500))

    for bad <- [
          List.duplicate(one, 501),
          [%{one | "id" => "x"}],
          [%{one | "used" => 1}],
          ["x"],
          %{}
        ],
        do: assert(Directory.ended_sessions(c.here, bad) == {:error, :invalid_request})
  end

  test "more sessions than one list holds are asked about in several", c do
    for _ <- 1..501, do: Core.create_session(c.admin, %{directory_pass: Ecto.UUID.generate()})
    [{first, []}, {second, []}] = Passes.asked()
    assert {length(first), length(second)} == {500, 1}
    Membership.beat()
    assert Core.pass_sessions() == []
    assert Directory.membership().last_error == nil
  end

  test "removed on the directory, the cell ends the sessions begun with its passes", c do
    {_, token} = entered(c.admin, c.session)

    copy =
      platform_admin_fixture() |> Ecto.Changeset.change(from_directory: true) |> Repo.update!()

    own = platform_admin_fixture()
    {:ok, _} = Directory.remove_cell("here", @actor)
    Membership.beat()
    refute live?(token)
    refute Core.get_platform_admin(copy.id)
    assert Core.get_platform_admin(own.id)
  end

  test "a directory that is down, or of an older release, ends nothing", c do
    {_, token} = entered(c.admin, c.session)
    Repo.delete_all(where(UserSession, id: ^c.session.id))
    address = Directory.membership().address
    Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
    Membership.beat()
    assert live?(token)

    DirectoryNginx.cell_at(nil, fn _ -> %{} end)
    Membership.beat()
    assert_received {:heartbeat, %{"sessions" => [%{"used" => true}]}}
    assert live?(token)
    refute Directory.membership().address == address
  end

  test "leaving takes the directory's people away; their audit entries and keys stay", c do
    {admin, token} = entered(c.admin, c.session)
    own = platform_admin_fixture()
    {reseller, _} = reseller_admin_fixture()

    {:ok, _, key} =
      Core.create_api_key(Core.scope_for(admin), %{name: "k", scopes: ["read"]}, admin)

    person = %{
      pass: Ecto.UUID.generate(),
      kind: "reseller_admin",
      id: Ecto.UUID.generate(),
      email: "r@example.com",
      name: "R",
      locale: "en",
      reseller_id: reseller.id
    }

    {:ok, _, reseller_token, _} = Directory.enter(person, %{})
    DirectoryNginx.cell()
    {:ok, _} = Directory.leave(@actor)

    refute live?(token) or live?(reseller_token)
    assert Core.get_platform_admin(admin.id) == nil
    assert Core.get_platform_admin(own.id)
    assert [%{from_directory: false}] = Core.list_reseller_admins(reseller)
    assert {:ok, _} = Core.authenticate_api_key(key)

    [entry] =
      Repo.all(from a in AuditLog, where: a.action == "account.login" and a.actor_id == ^admin.id)

    assert entry.actor_label =~ to_string(admin.email)
    assert Directory.enter(person, %{}) == {:error, :invalid_pass}
  end

  describe "the accounts a cell has from here" do
    defp asked(account, kind, attrs \\ %{}),
      do: Map.merge(%{"id" => account.id, "kind" => kind, "email" => account.email}, attrs)

    test "are gone once removed, under another email, or their reseller may not be there", c do
      {reseller, admin} = reseller_here()
      {other, _} = other_cell()
      gone = fn cell, a -> with {:ok, ids} <- Directory.gone_accounts(cell, [a]), do: ids end
      platform = asked(c.admin, "platform_admin")
      its = asked(admin, "reseller_admin")

      assert gone.(c.here, platform) == []
      assert gone.(other, platform) == []
      assert gone.(c.here, %{platform | "email" => String.upcase(c.admin.email)}) == []
      assert gone.(c.here, %{platform | "email" => "other@example.com"}) == [c.admin.id]
      assert gone.(c.here, %{platform | "kind" => "reseller_admin"}) == [c.admin.id]
      assert gone.(c.here, its) == []
      assert gone.(other, its) == [admin.id]
      :ok = Directory.put_reseller_cells(reseller, [], @actor)
      assert gone.(c.here, its) == [admin.id]
      Repo.delete!(c.admin)
      assert gone.(c.here, platform) == [c.admin.id]
    end

    test "are asked about in a list bounded and whole", c do
      one = asked(c.admin, "platform_admin")
      assert Directory.gone_accounts(c.here, List.duplicate(one, 500)) == {:ok, []}

      for bad <- [
            List.duplicate(one, 501),
            [one, %{one | "id" => "x"}],
            [%{one | "kind" => "user"}],
            [%{one | "email" => nil}],
            [%{one | "email" => String.duplicate("a", 1_001)}],
            [Map.delete(one, "email")],
            ["x"],
            %{}
          ],
          do: assert(Directory.gone_accounts(c.here, bad) == {:error, :invalid_request})
    end

    test "leave the cell with their sessions at the next heartbeat; the cell's own stay" do
      {reseller, admin} = reseller_here()
      {copy, token} = entered(admin, session(admin))
      own = own_admin(reseller)
      {own_token, _} = Core.create_session(own, %{})
      Membership.beat()
      assert Core.get_reseller_admin(copy.id)

      :ok = Directory.put_reseller_cells(reseller, [], @actor)
      QPBX.Events.subscribe(QPBX.Events.SessionsRevoked)
      Membership.beat()
      assert_receive {:event, %QPBX.Events.SessionsRevoked{}}
      refute Core.get_reseller_admin(copy.id)
      refute live?(token)
      assert live?(own_token)
      assert Enum.map(Core.list_reseller_admins(reseller), & &1.id) == [own.id]
      entry = Repo.one!(where(AuditLog, action: "directory.account_removed"))
      assert {entry.target_id, entry.target_label} == {copy.id, to_string(copy.email)}
      assert Directory.membership().last_error == nil
    end

    test "stay without a proper answer: an older directory, none, or one that names others", c do
      {copy, token} = entered(c.admin, c.session)
      own = platform_admin_fixture()
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      Membership.beat()

      for gone <- [nil, "x", %{}, [%{}], [copy.id, own.id], [copy.id, 7], %{copy.id => true}] do
        DirectoryNginx.cell_at(%{gone: gone}, fn _ -> %{} end)
        Membership.beat()
        id = copy.id
        assert_received {:heartbeat, %{"accounts" => [%{"id" => ^id} = sent]}}
        assert Enum.sort(Map.keys(sent)) == ~w(email id kind own)
        assert Core.get_platform_admin(id)
      end

      assert live?(token)
      DirectoryNginx.cell_at(%{gone: [copy.id]}, fn _ -> %{} end)
      Membership.beat()
      refute Core.get_platform_admin(copy.id)
      refute live?(token)
      assert Core.get_platform_admin(own.id)
    end

    test "stay when they entered while the directory was asked", c do
      {:ok, person} = c.admin |> pass(c.session) |> Directory.take_pass()
      Repo.delete!(c.admin)
      {:ok, _, _, _} = Directory.enter(person, %{})
      listed = Core.directory_accounts()
      {:ok, _, token, _} = Directory.enter(%{person | pass: Ecto.UUID.generate()}, %{})
      Core.remove_directory_accounts(listed)
      assert Core.get_platform_admin(c.admin.id)
      assert live?(token)
      Core.remove_directory_accounts(Core.directory_accounts())
      refute Core.get_platform_admin(c.admin.id)
    end

    defp own_admin(reseller) do
      attrs = %{name: "Own", email: "own@example.com"}
      {:ok, own} = Core.create_reseller_admin(reseller, attrs, @actor)
      own
    end
  end

  test "old passes go at night", c do
    pass(c.admin, c.session)
    Repo.update_all(Pass, set: [expires_at: DateTime.add(DateTime.utc_now(), -90_000)])
    pass(c.admin, c.session)
    assert :ok = perform_job()
    assert [_] = Repo.all(Pass)
  end

  defp perform_job, do: Passes.Prune.perform(%Oban.Job{})
end
