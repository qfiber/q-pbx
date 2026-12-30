defmodule QPBX.Web.CellPassTest do
  @moduledoc """
  Opening a cell on the directory and coming into it with the pass. One installation plays both parts;
  `known_elsewhere/2` takes the directory's own account away, so that the pass can make the cell's copy.
  """
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.{AuditLog, Reseller}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
  end

  defp open(conn, path) do
    conn = post(conn, path)
    html = html_response(conn, 200)

    [url] =
      html |> LazyHTML.from_document() |> LazyHTML.query("#to-cell") |> LazyHTML.attribute("href")

    uri = URI.parse(url)
    {conn, uri, URI.decode_query(uri.fragment)["pass"]}
  end

  # Past the welcome page, of a reseller that may be in the cell.
  defp reseller_admin do
    {reseller, admin} = reseller_admin_fixture()
    :ok = Directory.put_reseller_cells(reseller, ["here"], @actor)
    {:ok, _} = Core.finish_reseller_onboarding(reseller, admin)
    admin
  end

  # This installation as a cell only, and a new admin of a directory elsewhere who comes with the pass `token/0`.
  defp known_elsewhere(admin, path) do
    {conn, admin} = signed_in(build_conn(), admin)
    {_, _, token} = open(conn, path)
    here = Enum.find(Directory.list_cells(), &(&1.name == "here"))
    {:ok, person} = Directory.redeem_pass(here, token)
    Repo.delete!(admin)
    DirectoryNginx.cell_at(nil, fn _ -> person end)
    admin
  end

  defp token, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  defp enter(token, conn \\ build_conn()), do: post(conn, ~p"/enter", token: token)

  describe "on the directory" do
    test "a platform admin sees the cells and opens one: a page, the pass only in the fragment" do
      {conn, admin} = signed_in(build_conn(), platform_admin_fixture())
      {:ok, _, _} = Directory.invite_cell(%{name: "new", address: "https://new.test"}, @actor)
      cell = Enum.find(Directory.list_cells(), &(&1.name == "here"))
      Directory.settings_refused(cell, "a plan in use here")
      {:ok, view, html} = live(conn, ~p"/platform/cells")
      assert has_element?(view, "#cell-here", "https://here.example.test")
      assert has_element?(view, "#cell-here", "a plan in use here")
      refute has_element?(view, "#cell-new")
      assert has_element?(view, "#open-here[data-method=post]")
      assert html =~ "nav-cells"

      {conn, uri, token} = open(conn, "/platform/cells/here/open")
      assert {uri.host, uri.path, uri.query} == {"here.example.test", "/enter", nil}
      assert byte_size(token) == 43
      assert conn.resp_body |> String.split(token) |> length() == 2
      refute inspect(conn.resp_headers) =~ token
      assert get_resp_header(conn, "location") == []

      [entry] = Repo.all(where(AuditLog, action: "directory.pass_issued"))
      assert {entry.actor_id, entry.target_label} == {admin.id, "here"}

      gone = conn |> recycle() |> post("/platform/cells/new/open")
      assert redirected_to(gone) == ~p"/platform"
      assert Phoenix.Flash.get(gone.assigns.flash, :error) =~ "cannot be opened"
    end

    test "a reseller's admin opens one from their home page" do
      {conn, _} = signed_in(build_conn(), reseller_admin())
      {:ok, view, _} = live(conn, ~p"/reseller")
      assert has_element?(view, "#cells #open-here[data-method=post]")

      assert {_, %{path: "/enter"}, <<_::binary-size(43)>>} =
               open(conn, "/reseller/cells/here/open")

      # Not by the platform's way in.
      assert conn |> post("/platform/cells/here/open") |> response(302)
    end

    test "a platform admin chooses the cells of a reseller, whose admins see no other" do
      {reseller, admin} = reseller_admin_fixture()
      {:ok, _} = Core.finish_reseller_onboarding(reseller, admin)
      {theirs, _} = signed_in(build_conn(), admin)
      refute theirs |> get(~p"/reseller") |> html_response(200) =~ "open-here"
      assert theirs |> post("/reseller/cells/here/open") |> redirected_to() == ~p"/reseller"

      {conn, platform} = signed_in(build_conn(), platform_admin_fixture())
      {:ok, view, _} = live(conn, ~p"/platform/resellers/#{reseller.id}")
      refute has_element?(view, "#in-here[checked]")
      view |> form("#reseller-cells", cells: ["here"]) |> render_submit()
      assert has_element?(view, "#in-here[checked]")
      assert [%{name: "here"}] = Directory.reseller_cells(reseller.id)
      entry = Repo.get_by!(AuditLog, action: "reseller.update", target_id: reseller.id)
      assert {entry.actor_id, entry.changes} == {platform.id, %{"cells" => ["here"]}}

      # Saved as it was: no second entry.
      view |> form("#reseller-cells", cells: ["here"]) |> render_submit()
      assert Repo.aggregate(where(AuditLog, action: "reseller.update"), :count) == 1
      assert theirs |> get(~p"/reseller") |> html_response(200) =~ "open-here"

      render_submit(view, "save_cells", %{"cells" => [""]})
      refute has_element?(view, "#in-here[checked]")
      assert Directory.reseller_cells(reseller.id) == []

      {:ok, view, _} = live(conn, ~p"/platform/resellers/new")
      refute has_element?(view, "#reseller-cells")
      DirectoryNginx.cell()
      {:ok, view, _} = live(conn, ~p"/platform/resellers/#{reseller.id}")
      refute has_element?(view, "#reseller-cells")
    end

    test "a pass opens a page of the fixed list, its path made here" do
      {conn, _} = signed_in(build_conn(), platform_admin_fixture())
      {theirs, _} = signed_in(build_conn(), reseller_admin())
      id = Ecto.UUID.generate()

      for {conn, kind, query, page} <- [
            {conn, "platform", "page=company&id=#{id}", "/platform/tenants/#{id}"},
            {conn, "platform", "page=new_company", "/platform/tenants/new"},
            {conn, "platform", "page=calls", "/platform/calls"},
            {conn, "platform", "page=health", "/platform/health"},
            {theirs, "reseller", "page=company&id=#{id}", "/reseller/tenants/#{id}"},
            {theirs, "reseller", "page=new_company", "/reseller/tenants/new"},
            {theirs, "reseller", "page=calls", "/reseller/calls"},
            {theirs, "reseller", "", nil}
          ] do
        {_, uri, token} = open(conn, "/#{kind}/cells/here/open?#{query}")
        assert uri.path == "/enter"
        here = Enum.find(Directory.list_cells(), &(&1.name == "here"))
        assert {:ok, %{page: ^page}} = Directory.redeem_pass(here, token)
      end

      entries = Repo.all(where(AuditLog, action: "directory.pass_issued"))
      assert Enum.any?(entries, &(&1.changes["page"] == "/platform/health"))
      before = Repo.aggregate(Directory.Pass, :count)

      for {conn, kind, query} <- [
            {conn, "platform", "page=/platform/admins"},
            {conn, "platform", "page=admins"},
            {conn, "platform", "page=company"},
            {conn, "platform", "page=company&id=../admins"},
            {conn, "platform", "page[]=calls"},
            {theirs, "reseller", "page=health"}
          ] do
        refused = post(conn, "/#{kind}/cells/here/open?#{query}")
        assert redirected_to(refused) == "/#{kind}"
      end

      assert Repo.aggregate(Directory.Pass, :count) == before
    end

    test "nobody else can, nor from an address the platform's pages are closed to" do
      for path <- ["/platform/cells/here/open", "/reseller/cells/here/open"],
          do: assert(build_conn() |> post(path) |> redirected_to() =~ "/login")

      {conn, _} = signed_in(build_conn(), platform_admin_fixture())
      entry = %{level: "platform", kind: "allow", scope: "admin", cidr: "192.0.2.7", reason: "t"}
      {:ok, _} = QPBX.Firewall.create_entry(entry, @actor)
      assert conn |> post("/platform/cells/here/open") |> response(404)
      assert Repo.aggregate(Directory.Pass, :count) == 0
    end

    test "an installation that is no directory has none of it" do
      {conn, _} = signed_in(build_conn(), platform_admin_fixture())
      {reseller, _} = signed_in(build_conn(), reseller_admin())
      DirectoryNginx.cell()
      refute conn |> get(~p"/platform/admins") |> html_response(200) =~ "nav-cells"
      refute reseller |> get(~p"/reseller") |> html_response(200) =~ "open-here"
      assert get(conn, ~p"/platform/cells").status == 404
      assert post(conn, "/platform/cells/here/open").status == 404
      assert post(reseller, "/reseller/cells/here/open").status == 404
    end
  end

  describe "in the cell" do
    test "the page signs nobody in by itself: one button, its form for the pass" do
      html = build_conn() |> get(~p"/enter") |> html_response(200)

      form =
        html |> LazyHTML.from_document() |> LazyHTML.query("form#enter-form[action='/enter']")

      assert form |> LazyHTML.query("input[name=token][value='']") |> Enum.count() == 1
      assert form |> LazyHTML.query("input[name=_csrf_token]") |> Enum.count() == 1
      assert form |> LazyHTML.query("button") |> Enum.count() == 1
    end

    test "a pass signs a platform admin in without a second factor, once" do
      admin = known_elsewhere(platform_admin_fixture(), "/platform/cells/here/open")
      conn = enter(token())
      assert redirected_to(conn) == ~p"/platform"
      copy = Core.get_platform_admin(admin.id)
      assert %{from_directory: true, hashed_password: nil, totp_secret: nil} = copy

      assert [%{directory_pass_id: id}] =
               Core.list_sessions(copy) |> Enum.filter(& &1.directory_pass_id)

      assert id == Repo.one!(Directory.Pass).id

      {:ok, copy} = Core.accept_terms(copy)

      assert conn |> recycle() |> get(~p"/platform/tenants") |> html_response(200) =~
               to_string(copy.name)
    end

    test "the page is one of those the cell knows, else the first" do
      id = Ecto.UUID.generate()

      person = %{
        kind: "platform_admin",
        id: Ecto.UUID.generate(),
        email: "elsewhere@example.com",
        name: "A",
        locale: "en",
        reseller_id: nil
      }

      for {page, to} <- [
            {"/platform/tenants/#{id}", "/platform/tenants/#{id}"},
            {"/platform/calls", "/platform/calls"},
            {"/reseller/calls", "/platform"},
            {"/platform/admins", "/platform"},
            {"/platform/tenants/#{id}/..", "/platform"},
            {"//evil.test/platform/tenants/#{id}", "/platform"},
            {"https://evil.test", "/platform"},
            {"/platform/tenants/\r\nx", "/platform"},
            {["/platform/calls"], "/platform"},
            {nil, "/platform"}
          ] do
        answer = Map.merge(person, %{pass: Ecto.UUID.generate(), page: page})
        DirectoryNginx.cell_at(nil, fn _ -> answer end)
        assert redirected_to(enter(token())) == to
      end
    end

    test "a pass the directory refuses signs nobody in" do
      conn = enter(token())
      assert html_response(conn, 200) =~ "was used or has expired"
      refute get_session(conn, :session_token)
    end

    test "a reseller's admin, whose reseller must be here and not suspended" do
      {reseller, admin} = reseller_admin_fixture()
      :ok = Directory.put_reseller_cells(reseller, ["here"], @actor)
      admin = known_elsewhere(admin, "/reseller/cells/here/open")
      conn = enter(token())
      assert redirected_to(conn) == ~p"/reseller"
      assert [%{from_directory: true, id: id}] = Core.list_reseller_admins(reseller)
      assert id == admin.id

      person = %{
        pass: Ecto.UUID.generate(),
        kind: "reseller_admin",
        id: admin.id,
        email: admin.email,
        name: "R",
        locale: "en",
        reseller_id: reseller.id
      }

      Repo.update_all(where(Reseller, id: ^reseller.id),
        set: [suspended_at: DateTime.utc_now(:second)]
      )

      assert elsewhere(person) =~ "This reseller is suspended"
      assert elsewhere(%{person | reseller_id: Ecto.UUID.generate()}) =~ "not in this cell yet"
    end

    test "an account of the cell itself, a broken answer and a directory that is down" do
      own = platform_admin_fixture()

      person = %{
        pass: Ecto.UUID.generate(),
        kind: "platform_admin",
        id: own.id,
        email: "x@example.com",
        name: "X",
        locale: "en"
      }

      assert elsewhere(person) =~ "belongs to this cell itself"
      assert Core.get_platform_admin(own.id).name == own.name

      for broken <- [%{}, %{person | kind: "user"}, %{person | id: "x"}, %{person | email: nil}],
          do: assert(elsewhere(broken) =~ "directory does not answer")

      Repo.update_all(Directory.Membership, set: [address: DirectoryNginx.closed()])
      for _ <- 1..7, do: assert(html_response(enter(token()), 200) =~ "directory does not answer")
      # The cell is not to blame, nor the person.
      assert Repo.all(QPBX.Core.LoginGuard.Failure) == []
    end

    # What the page says when a directory elsewhere answers this.
    defp elsewhere(person) do
      DirectoryNginx.cell_at(nil, fn _ -> person end)
      conn = enter(token())
      refute get_session(conn, :session_token)
      html_response(conn, 200)
    end

    test "wrong passes count as failed sign-ins" do
      from = %{build_conn() | remote_ip: {198, 51, 100, 77}}
      for _ <- 1..Core.platform_limits().login_failures, do: enter("junk", from)
      assert get(from, ~p"/enter").status == 429
      assert enter("junk", from).status == 429
    end

    test "a good pass forgets the wrong ones before it" do
      known_elsewhere(platform_admin_fixture(), "/platform/cells/here/open")
      from = %{build_conn() | remote_ip: {198, 51, 100, 78}}
      almost = Core.platform_limits().login_failures - 1
      for _ <- 1..almost, do: enter("junk", from)
      assert redirected_to(enter(token(), from)) == ~p"/platform"
      for _ <- 1..almost, do: enter("junk", from)
      assert get(from, ~p"/enter").status == 200
    end

    test "the cell's own rule of addresses for platform admins holds, before anything is made" do
      admin = known_elsewhere(platform_admin_fixture(), "/platform/cells/here/open")
      entry = %{level: "platform", kind: "allow", scope: "admin", cidr: "192.0.2.7", reason: "t"}
      {:ok, _} = QPBX.Firewall.create_entry(entry, @actor)
      conn = enter(token())
      assert html_response(conn, 200) =~ "from your address"
      refute get_session(conn, :session_token)
      assert Core.get_platform_admin(admin.id) == nil
    end

    test "only in a cell of a directory, on its shared address" do
      {reseller, _} = reseller_admin_fixture()
      own = QPBX.Core.Brand.default_address(reseller)

      for method <- [:get, :post] do
        assert dispatch(%{build_conn() | host: own}, @endpoint, method, "/enter").status == 404
      end

      :persistent_term.put({Directory.Reservations, :member}, false)
      assert get(build_conn(), ~p"/enter").status == 404
      assert enter("x").status == 404
    end

    test "terms accepted on the directory are accepted here, older ones are not" do
      here = Enum.find(Directory.list_cells(), &(&1.name == "here"))
      {conn, admin} = signed_in(build_conn(), platform_admin_fixture())
      {:ok, _} = Core.accept_terms(admin)
      {_, _, token} = open(conn, "/platform/cells/here/open")
      {:ok, %{terms_version: version} = person} = Directory.redeem_pass(here, token)
      assert version == Core.terms_version()
      Repo.delete!(admin)

      for {told, accepted?} <- [
            {version - 1, false},
            {nil, false},
            {"1", false},
            {version, true},
            {nil, true}
          ] do
        DirectoryNginx.cell_at(nil, fn _ ->
          %{person | terms_version: told, pass: Ecto.UUID.generate()}
        end)

        entered = token() |> enter() |> recycle()
        assert admin.id |> Core.get_platform_admin() |> Core.terms_accepted?() == accepted?
        page = get(entered, ~p"/platform/tenants")

        if accepted?,
          do: html_response(page, 200),
          else: assert(redirected_to(page) == ~p"/platform/welcome")
      end
    end

    test "My account says where it is managed and offers no change; signing out devices works" do
      admin = known_elsewhere(platform_admin_fixture(), "/platform/cells/here/open")
      conn = token() |> enter() |> recycle()
      {:ok, _} = admin.id |> Core.get_platform_admin() |> Core.accept_terms()
      {:ok, view, _} = live(conn, ~p"/platform/account")
      assert has_element?(view, "#on-directory", Directory.membership().address)
      refute has_element?(view, "input[type=password]")
      refute has_element?(view, "form[phx-submit]")
      render_hook(view, "profile", %{"profile" => %{"name" => "Else"}})
      assert Core.get_platform_admin(admin.id).name == admin.name

      # A key needs the password this cell does not know.
      {:ok, view, _} = live(conn, ~p"/platform/api-keys")

      html =
        render_submit(view, "save", %{
          "api_key" => %{"name" => "k", "scopes" => ["read"], "expires_in" => "30"}
        })

      assert html =~ "needs an account of this cell"
    end

    test "the platform's list and its API send them no setup link" do
      {:ok, copy, _, _} =
        Core.enter(
          %{
            pass: Ecto.UUID.generate(),
            kind: "platform_admin",
            id: Ecto.UUID.generate(),
            email: "ann@example.com",
            name: "Ann",
            locale: "en",
            reseller_id: nil
          },
          %{}
        )

      {conn, admin} = signed_in(build_conn(), platform_admin_fixture())
      {:ok, view, _} = live(conn, ~p"/platform/admins")
      assert has_element?(view, "#admin-#{copy.id}", "Signs in on the directory")
      refute has_element?(view, "#admin-#{copy.id} [phx-click=setup_link]")
      assert has_element?(view, "#admin-#{admin.id} [phx-click=setup_link]")
      render_hook(view, "setup_link", %{"id" => copy.id})
      render_hook(view, "reset_2fa", %{"id" => copy.id})
      refute has_element?(view, "#setup-link")

      key = api_token_fixture(Core.scope_for(admin), ["admin", "read", "write"])

      reply =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> key)
        |> post("/v1/platform-admins/#{copy.id}/setup-link")

      assert reply.status == 422

      refute Repo.exists?(
               where(AuditLog, action: "account.setup_link_issued", target_id: ^copy.id)
             )
    end
  end
end
