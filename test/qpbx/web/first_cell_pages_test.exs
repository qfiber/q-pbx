defmodule QPBX.Web.FirstCellPagesTest do
  @moduledoc "Inviting cells on the directory's page, the first one too, and setup links for a reseller's admins (G-8)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.ResellerAdmin
  alias QPBX.Directory.Cell

  @moduletag :capture_log
  @actor {:system, "t"}
  @first %{name: "one", address: "https://one.example.test"}

  setup %{conn: conn} do
    DirectoryNginx.setup_directory()
    %{conn: signed_in_conn(conn, platform_admin_fixture())}
  end

  defp invite(view, attrs), do: view |> form("#invite-cell", invitation: attrs) |> render_submit()

  test "the first cell can be chosen while the directory is new", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/cells")
    invite(view, %{name: "X Y", address: "http://x", first: "true"})
    refute has_element?(view, "#token")
    refute Repo.exists?(Cell)
    invite(view, Map.put(@first, :first, "true"))
    assert has_element?(view, "#token code", ".first.")
    assert has_element?(view, "#token", "QPBX.Release.directory_join")
    cell = Repo.one!(Cell)
    assert cell.hand_up == "awaited"
    assert Directory.settings_version(cell) == nil

    # Not joined yet, or its token lost: invited so again; nobody else is.
    {:ok, %{id: id}, _} = Directory.invite_cell(@first, @actor, :first_cell)
    assert id == cell.id

    # Joined with the answer lost, its token used up: again.
    {:ok, _, token} = Directory.invite_cell(@first, @actor, :first_cell)
    request = Directory.X509.request(Directory.X509.new_key())
    {:ok, _, _} = Directory.accept_cell(token, request)
    {:ok, %{id: ^id}, token} = Directory.invite_cell(@first, @actor, :first_cell)
    assert {:ok, _, _} = Directory.accept_cell(token, request)
    other = %{name: "two", address: "https://two.example.test"}

    assert Directory.invite_cell(other, @actor, :first_cell) ==
             {:error, {:not_new, [{"cells", 1}]}}

    # The page offers it for as long as that one has not handed up.
    {:ok, view, _} = live(conn, ~p"/platform/cells")
    assert has_element?(view, "#first-cell")
    invite(view, Map.put(@first, :first, "true"))
    assert has_element?(view, "#token code", ".first.")
    assert Repo.one!(Cell).id == id

    # An ordinary one has no choice any more.
    invite(view, other)
    assert has_element?(view, "#token", "two")
    assert %{hand_up: nil} = Repo.get_by!(Cell, name: "two")
    {:ok, view, _} = live(conn, ~p"/platform/cells")
    refute has_element?(view, "#first-cell")
  end

  test "over HTTP only with the cell's certificate; no settings for it meanwhile" do
    {:ok, _, token} = Directory.invite_cell(@first, @actor, :first_cell)
    key = Directory.X509.new_key()
    {:ok, certificate, _} = Directory.accept_cell(token, Directory.X509.request(key))

    ask = fn path, body ->
      build_conn()
      |> put_req_header("x-cell-certificate", DirectoryNginx.escaped(certificate))
      |> post(path, body)
    end

    assert build_conn() |> post("/directory/hand_up", %{}) |> json_response(401)
    assert %{"state" => "awaited"} = "/directory/hand_up" |> ask.(%{}) |> json_response(200)
    assert "/directory/hand_up" |> ask.(%{part: 0, parts: 99}) |> json_response(422)
    assert %{"settings" => nil} = "/directory/heartbeat" |> ask.(%{}) |> json_response(200)
    Repo.update_all(Cell, set: [hand_up: "done"])
    assert %{"state" => "done"} = "/directory/hand_up" |> ask.(%{part: 0}) |> json_response(200)
    assert %{"settings" => "" <> _} = "/directory/heartbeat" |> ask.(%{}) |> json_response(200)
    DirectoryNginx.cell()
    assert ask.("/directory/hand_up", %{}).status == 404
  end

  test "only while nothing of an admin's making is there; it says what is", %{conn: conn} do
    assert Directory.there() == []
    {:ok, view, _} = live(conn, ~p"/platform/cells?locale=ar")
    plan(%{name: "Mine"})
    prefix("+8816", "premium")
    class("satellite", %{position: 9})
    {:ok, _} = Core.create_reseller(%{name: "R", slug: "r"}, @actor)

    assert Directory.there() ==
             [{"plans", 1}, {"resellers", 1}, {"prefixes", 1}, {"destination classes", 1}]

    assert invite(view, Map.put(@first, :first, "true")) =~ ": 1"
    refute has_element?(view, "#first-cell")
    refute Repo.exists?(Cell)
  end

  test "a changed kind of number counts, what the installation came with does not" do
    [class | _] = Core.list_destination_classes()
    at = DateTime.add(class.inserted_at, 60)
    class |> Ecto.Changeset.change(name: "Near", updated_at: at) |> Repo.update!()
    assert Directory.there() == [{"destination classes", 1}]
  end

  test "an installation with organizations is never made the directory" do
    assert Directory.not_the_directory() == nil
    DirectoryNginx.older(fn -> tenant_fixture() end)
    assert Directory.not_the_directory() =~ "its first cell"
    DirectoryNginx.cell()
    assert Directory.not_the_directory() == "this installation is not the directory"
  end

  test "every admin of a reseller without a password gets a setup link, on one click", %{
    conn: conn
  } do
    {r, _done} = reseller_admin_fixture()

    for n <- 1..2 do
      {:ok, _} =
        Core.create_reseller_admin(r, %{name: "N#{n}", email: "n#{n}@acme.example"}, @actor)
    end

    {:ok, view, _} = live(conn, ~p"/platform/resellers/#{r.id}")

    assert view |> element("#send-setup-links") |> render_click() =~
             "2 setup links are on their way"

    jobs = Repo.all(from j in Oban.Job, where: like(j.worker, "%SetupLink%"), select: j.args)
    assert length(jobs) == 2

    for a <- Repo.all(ResellerAdmin), a.hashed_password == nil do
      {:ok, _} =
        Core.complete_setup(a, %{password: password(), password_confirmation: password()})
    end

    {:ok, view, _} = live(conn, ~p"/platform/resellers/#{r.id}")
    refute has_element?(view, "#send-setup-links")
  end

  test "whoever came with the hand-up is told that this sign-in replaces the old one", %{
    conn: conn
  } do
    {r, moved} = reseller_admin_fixture()
    none = [hashed_password: nil, handed_up: true]
    Repo.update_all(from(a in ResellerAdmin, where: a.id == ^moved.id), set: none)

    {:ok, new} =
      Core.create_reseller_admin(r, %{name: "N", email: "n@acme.example"}, @actor)

    {:ok, view, _} = live(conn, ~p"/platform/resellers/#{r.id}")
    view |> element("#send-setup-links") |> render_click()
    jobs = Repo.all(from j in Oban.Job, where: like(j.worker, "%SetupLink%"))
    kinds = Map.new(jobs, &{&1.args["email"], &1.args["kind"]})

    assert kinds == %{
             to_string(moved.email) => "setup_link_moved",
             to_string(new.email) => "setup_link"
           }

    for job <- jobs, do: assert(:ok = QPBX.Notify.SetupLinkEmail.perform(job))
    assert_received {:email, %{text_body: text, to: [{_, to}]}} when text != nil
    assert_received {:email, %{text_body: other}}
    [old, _] = if to == to_string(moved.email), do: [text, other], else: [other, text]
    assert old =~ "This sign-in replaces the one you have now"
    assert old =~ "/setup/"
  end

  test "a heartbeat's answer names the accounts finished here" do
    {r, admin} = reseller_admin_fixture()
    totp_enabled(admin)
    {:ok, _, token} = Directory.invite_cell(@first, @actor)
    key = Directory.X509.new_key()
    {:ok, certificate, _} = Directory.accept_cell(token, Directory.X509.request(key))
    :ok = Directory.put_reseller_cells(r, ["one"], @actor)
    account = %{id: admin.id, kind: "reseller_admin", email: "old@acme.example", own: true}

    assert %{"gone" => [], "finished" => [%{"id" => id}]} =
             build_conn()
             |> put_req_header("x-cell-certificate", DirectoryNginx.escaped(certificate))
             |> post("/directory/heartbeat", %{accounts: [account]})
             |> json_response(200)

    assert id == admin.id
  end
end
