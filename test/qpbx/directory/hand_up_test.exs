defmodule QPBX.Directory.HandUpTest do
  @moduledoc "An existing installation becomes the first cell of a new directory (G-8)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, FirstCell, Notify, Repo}
  alias QPBX.Billing.{Day, Handover}
  alias QPBX.Core.{AuditLog, Reseller, ResellerAdmin, Scope}
  alias QPBX.Directory.{Cell, Membership}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "light">>
  @dark <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "dark">>
  @password "s3cret-of-the-mail-server"
  # What the directory gives in its own way.
  @own_there ~w(id inserted_at)a

  setup do
    %{token: FirstCell.invited()}
  end

  # One of everything the platform decides, two resellers (one suspended and without a company), a direct company.
  defp installation do
    {:ok, _} =
      Core.put_number_rule(@platform, %{country_code: "44", special_numbers: ["1XX"]}, @actor)

    {:ok, _} =
      Core.put_special_numbers(@platform, %{country_code: "972", numbers: ["*42"]}, @actor)

    class("satellite", %{position: 9, risky: true})
    # Its admin took one out that every new installation has, the directory too.
    premium = Enum.find(Core.list_destination_classes(), &(&1.key == "premium"))
    {:ok, _} = Core.delete_destination_class(@platform, premium, @actor)
    prefix("+8816", "satellite")
    currency("EUR")
    {:ok, _} = Core.update_platform_settings(%{date_format: "mdy", clock: "12"}, @actor)
    {:ok, _} = Core.update_platform_limits(%{login_failures: 7, csv_rows: 77}, @actor)
    {:ok, _} = Notify.save_email_template("test", "ar", %{subject: "S", body: "B"}, @actor)
    basic = plan(%{name: "Basic", max_users: 5, allowed_destination_classes: ["satellite"]})
    price(basic, %{minute_prices: %{"satellite" => "0.35"}, monthly: "30"})
    free = plan(%{name: "Free"})
    {r, admin} = reseller_admin_fixture(%{name: "Acme", slug: "acme", plan_ids: [basic.id]})
    {:ok, r} = Core.update_reseller(r, %{max_tenants: 9, max_concurrent_calls: 4}, @actor)

    brand = %{
      product_name: "Acme Voice",
      support_email: "help@acme.example",
      portal_domain: "portal.acme.example",
      smtp_host: "mail.acme.example",
      smtp_port: 465,
      smtp_password: @password,
      mail_from: "pbx@acme.example"
    }

    {:ok, r} = Core.update_reseller_brand(r, brand, @actor)
    {:ok, r} = Core.finish_reseller_onboarding(r, @actor)
    {:ok, r} = Notify.put_brand_logo(r, "light", @png, @actor)
    {:ok, r} = Notify.put_brand_logo(r, "dark", @dark, @actor)
    {:ok, _} = Billing.put_discount(r, "12.5", @actor)
    choices = %{channels: %{"security" => ["email"]}, quiet_start: 22, quiet_end: 7}
    {:ok, _} = Notify.save_my_preference(admin, choices)
    {idle, _} = reseller_admin_fixture(%{name: "Idle", slug: "idle"})
    {:ok, idle} = Core.suspend(idle, @actor)
    {:ok, idle} = Core.update_reseller_brand(idle, %{portal_domain: "idle.example"}, @actor)
    sold = tenant_fixture(%{name: "Sold", plan_id: basic.id, reseller_id: r.id})
    direct = tenant_fixture(%{name: "Direct", plan_id: basic.id})
    {:ok, _} = Billing.put_discount(direct, "7.5", @actor)
    %{r: r, idle: idle, admin: admin, sold: sold, direct: direct, basic: basic, free: free}
  end

  defp hand_up(url, token, answer \\ :yes) do
    capture_io([input: token <> "\n"], fn -> QPBX.Release.directory_join(url, answer) end)
  end

  defp without(rows, fields), do: Enum.map(rows, &Map.drop(&1, fields))

  test "everything moves up, and the copy that comes back changes nothing", %{token: token} do
    i = installation()
    before = FirstCell.rows()
    allowed = Core.SharedCheck.today()
    {url, made} = FirstCell.start()
    out = hand_up(url, token)
    assert out =~ "Acme"
    assert out =~ "Idle"
    assert out =~ ~r/plans\s+2/
    assert out =~ "are the directory's copies now"
    refute out =~ @password

    # In the cell: field by field as before, but that the rows are copies.
    assert %{settings_error: nil, settings_version: "" <> _} = Directory.membership()
    now = FirstCell.rows()
    for {schema, rows} <- before, do: assert({schema, rows} == {schema, now[schema]})
    assert Core.SharedCheck.check(allowed) == :ok
    for p <- Core.list_plans(), do: assert(p.from_directory)
    for {r, _} <- Core.list_resellers(), do: assert(r.from_directory and r.moved)
    assert Core.update_plan(i.basic, %{max_users: 6}, @actor) == {:error, :directory}
    assert Core.update_reseller(i.r, %{name: "X"}, @actor) == {:error, :directory}
    assert {:ok, _, @png} = Notify.brand_logo(Core.get_reseller!(i.r.id), "light")

    # On the directory: the same as its own.
    there = Agent.get(made, & &1)

    for schema <- [
          Core.Plan,
          Billing.Price,
          Core.PlatformLimits,
          Notify.EmailTemplate,
          Core.NumberClass
        ],
        do:
          assert(
            Enum.sort(without(there.rows[schema], @own_there)) ==
              Enum.sort(without(before[schema], @own_there))
          )

    logos = ~w(logo_light logo_dark inserted_at)a
    assert without(there.rows[Reseller], logos) == without(before[Reseller], logos)
    assert there.parts[{i.r.id, "logo_dark"}].value == Base.encode64(@dark)
    assert [%{percent: percent, reseller_id: rid}] = there.rows[Billing.Discount]
    assert {Decimal.to_string(percent), rid} == {"12.5", i.r.id}
    assert there.rows[Core.Tenant] == []

    assert Enum.sort(there.cells) ==
             Enum.sort(
               for {r, companies} <- [{i.r, 1}, {i.idle, 0}],
                   do: {r.id, Repo.one!(Cell).id, companies}
             )

    assert there.state == "done"
    assert "directory.cell_handed_up" in there.audit
    entry = Repo.get_by!(AuditLog, action: "directory.handed_up")
    assert entry.changes["resellers"] == ["Acme", "Idle"]

    # Its people: who they are and how they are told, no way to sign in.
    admin = Enum.find(there.rows[ResellerAdmin], &(&1.id == i.admin.id))

    assert {admin.email, admin.name, admin.locale} ==
             {i.admin.email, i.admin.name, i.admin.locale}

    assert {admin.hashed_password, admin.totp_secret, admin.recovery_codes} == {nil, nil, []}

    assert [%{quiet_start: 22, channels: %{"security" => ["email"]}}] =
             there.rows[Notify.Alerts.Preference]

    # Once only.
    assert capture_io(fn -> QPBX.Release.directory_join(url) end) =~ "handed up before"
  end

  test "an installation with nothing of its own but a company on a plan moves too", %{
    token: token
  } do
    tenant_fixture()
    before = FirstCell.rows()
    {url, _} = FirstCell.start()
    assert hand_up(url, token) =~ "copies now"
    now = FirstCell.rows()
    for {schema, rows} <- before, do: assert({schema, rows} == {schema, now[schema]})
  end

  test "saved special numbers of a country whose format goes without them stay out of use", %{
    token: token
  } do
    {:ok, _} =
      Core.put_special_numbers(@platform, %{country_code: "44", numbers: ["1XX"]}, @actor)

    {:ok, _} = Core.put_number_rule(@platform, %{country_code: "44", special_numbers: []}, @actor)
    before = FirstCell.rows()
    {url, _} = FirstCell.start()
    assert hand_up(url, token) =~ "copies now"
    now = FirstCell.rows()
    for {schema, rows} <- before, do: assert({schema, rows} == {schema, now[schema]})
  end

  test "leaving gives everything back as the cell's own", %{token: token} do
    i = installation()
    before = FirstCell.rows()
    {url, _} = FirstCell.start()
    hand_up(url, token)
    capture_io(fn -> QPBX.Release.directory_leave() end)
    now = FirstCell.rows()
    for {schema, rows} <- before, do: assert({schema, rows} == {schema, now[schema]})
    for {r, _} <- Core.list_resellers(), do: refute(r.from_directory)
    assert {:ok, _} = Core.update_reseller(Core.get_reseller!(i.idle.id), %{name: "X"}, @actor)
    assert {:ok, _} = Core.update_plan(Core.get_plan!(i.basic.id), %{max_users: 6}, @actor)
    assert {:ok, _} = Core.authenticate_reseller_admin(i.admin.email, password())
  end

  describe "a reseller's admins" do
    setup %{token: token} do
      i = installation()
      # Somebody who is a user of a company here as well.
      user = user_fixture(i.sold, "tenant_admin", %{email: i.admin.email})
      {url, made} = FirstCell.start()
      hand_up(url, token)
      # As the directory has it, which plays in the same database.
      Repo.update_all(Cell, set: [hand_up: "done"])
      Map.merge(i, %{made: made, user: user})
    end

    test "go on in the cell, on their own addresses too, links on the platform's", i do
      assert {:ok, %{from_directory: false}} =
               Core.authenticate_reseller_admin(i.admin.email, password())

      for host <- ["portal.acme.example", Core.reseller_default_address(i.r)] do
        assert %Reseller{} = Core.address_owner(host)
        assert host in Core.certificate_domains()
        page = %{build_conn() | host: host} |> get("/reseller/login") |> html_response(200)
        # And the way to their account on the directory.
        assert page =~ Directory.membership().address <> "/reseller"
        assert page =~ "you sign in there only"
        assert page =~ "Acme Voice"
      end

      assert Core.portal_url(i.sold) == Core.portal_url(nil)
      assert Core.portal_url(Core.get_reseller_admin(i.admin.id)) == Core.portal_url(nil)
    end

    test "their domain goes once its certificate is on the directory", i do
      content = Agent.get(i.made, &Jason.decode!(&1.json))

      moved =
        Map.update!(content, "resellers", fn rows ->
          Enum.map(rows, &%{&1 | "domain_mark" => nil})
        end)

      assert %{settings_error: nil} = DirectoryNginx.copy(moved)
      assert Core.get_reseller!(i.r.id).portal_domain == nil
      assert Core.address_owner("portal.acme.example") == nil
      assert %Reseller{} = Core.address_owner(Core.reseller_default_address(i.r))
    end

    test "enter with a pass as the same account", i do
      person = %{
        pass: Ecto.UUID.generate(),
        kind: "reseller_admin",
        id: i.admin.id,
        email: i.admin.email,
        name: i.admin.name,
        locale: "en",
        reseller_id: i.r.id
      }

      assert {:ok, %{from_directory: false}, _, _} = Core.enter(person, %{})
      assert {:ok, _} = Core.authenticate_reseller_admin(i.admin.email, password())
      # Only of their own reseller.
      Repo.update_all(Reseller, set: [suspended_at: nil])
      assert Core.enter(%{person | reseller_id: i.idle.id}, %{}) == {:error, :own_account}
    end

    test "are asked about; one removed there goes here, none when the directory refuses the cell",
         i do
      listed = Core.directory_accounts()

      assert %{own: true, kind: "reseller_admin"} =
               mine = Enum.find(listed, &(&1.id == i.admin.id))

      asked = [%{"id" => mine.id, "kind" => mine.kind, "email" => mine.email}]
      cell = Repo.one!(Cell)

      assert FirstCell.on_directory(fn -> Directory.gone_accounts(cell, asked) end) ==
               {:ok, [i.admin.id]}

      # Under another email here than there it is the same one, which a copy is not.
      renamed = [%{hd(asked) | "email" => "new@acme.example"} |> Map.put("own", true)]

      gone = fn accounts -> there(i, %{}, fn _ -> Directory.gone_accounts(cell, accounts) end) end

      assert gone.(renamed) == {:ok, []}
      assert gone.([Map.delete(hd(renamed), "own")]) == {:ok, [i.admin.id]}

      address = Directory.membership().address
      refusing = DirectoryNginx.start(__MODULE__.Refusing)
      DirectoryNginx.cell()
      Repo.update_all(Membership, set: [address: refusing])
      Membership.beat()
      assert Directory.membership().last_error =~ "401"
      assert Core.get_reseller_admin(i.admin.id)
      Repo.update_all(Membership, set: [address: address])

      # Whatever changed here since they were listed.
      Repo.update_all(ResellerAdmin, set: [login_ips: ["192.0.2.1"]])
      Directory.Passes.removed(listed, [i.admin.id])
      refute Core.get_reseller_admin(i.admin.id)
      assert Repo.get_by(AuditLog, action: "directory.account_removed")
    end

    test "go when an admin takes their reseller out of the cell, not since it was removed and is back",
         i do
      asked = [
        %{"id" => i.admin.id, "kind" => "reseller_admin", "email" => i.admin.email, "own" => true}
      ]

      answers =
        there(i, %{hashed_password: "x", totp_secret: "x", handed_up: true}, fn admin ->
          DirectoryNginx.cell()
          cell = fn -> Repo.one!(Cell) end
          gone = fn asked -> Directory.gone_accounts(cell.(), asked) |> elem(1) end
          r = Repo.get!(Reseller, i.r.id)
          Repo.update_all(Cell, set: [joined_at: DateTime.utc_now(:second)])
          {:ok, _} = Directory.remove_cell("here", @actor)
          {:ok, _, token} = Directory.invite_cell(FirstCell.cell(), @actor, true)
          request = Directory.X509.request(Directory.X509.new_key())
          {:ok, _, _} = Directory.accept_cell(token, request)
          back = {gone.(asked), gone.([Map.delete(hd(asked), "own")]), finished(cell.(), admin)}

          {_, session} = Core.create_session(admin, %{})
          :ok = Directory.put_reseller_cells(r, ["here"], @actor)
          {:ok, _, pass} = Directory.issue_pass("here", admin, session, nil)
          {:ok, person} = Directory.redeem_pass(cell.(), pass)
          let_in = gone.(asked)
          :ok = Directory.put_reseller_cells(r, [], @actor)
          out = gone.(asked)
          :ok = Directory.put_reseller_cells(r, ["here"], @actor)
          again = gone.(asked)
          Repo.delete!(admin)

          %{
            back: back,
            handed_up: person.handed_up,
            gone: {let_in, out, again, gone.(asked)}
          }
        end)

      id = i.admin.id
      assert answers.back == {[], [id], {:ok, []}}
      assert answers.handed_up
      assert answers.gone == {[], [id], [], [id]}
    end

    test "made again by a pass are still those from before, others are not", i do
      Repo.delete!(i.admin)
      person = Map.put(person(i), :handed_up, true)
      assert {:ok, %{handed_up: true, from_directory: true}, _, _} = Core.enter(person, %{})
      # A pass that does not say so takes nothing away.
      assert {:ok, %{handed_up: true}, _, _} = Core.enter(person(i), %{})
      other = %{person(i) | id: Ecto.UUID.generate(), email: "o@acme.example"}
      assert {:ok, %{handed_up: false}, _, _} = Core.enter(other, %{})

      # In a cell that never had the reseller it means nothing.
      Repo.update_all(Reseller, set: [moved: false])
      person = %{person | id: Ecto.UUID.generate(), email: "p@acme.example"}
      assert {:ok, %{handed_up: false}, _, _} = Core.enter(person, %{})
    end

    test "are finished there with a password and a second factor, in the cells of their reseller",
         i do
      cell = Repo.one!(Cell)

      finished = fn attrs, before ->
        there(i, attrs, fn a -> before.(a) && finished(cell, a) end)
      end

      yes = fn _ -> true end
      email = to_string(i.admin.email)

      assert finished.(%{}, yes) == {:ok, []}
      assert finished.(%{hashed_password: "x"}, yes) == {:ok, []}
      assert finished.(%{totp_secret: "x"}, yes) == {:ok, []}
      full = %{hashed_password: "x", totp_secret: "x"}
      assert {:ok, [%{id: id, email: there}]} = finished.(full, yes)
      assert {id, to_string(there)} == {i.admin.id, email}
      assert {:ok, [_]} = finished.(%{hashed_password: "x"}, &passkey/1)
      assert finished.(full, fn _ -> Repo.delete_all(Directory.ResellerCell) end) == {:ok, []}

      # A copy that was never the cell's own needs nothing.
      copy = %{"id" => id, "kind" => "reseller_admin", "email" => email, "own" => false}
      assert there(i, full, fn _ -> Directory.finished_accounts(cell, [copy]) end) == {:ok, []}

      assert Directory.finished_accounts(cell, [%{copy | "id" => "x"}]) ==
               {:error, :invalid_request}
    end

    test "are copies once finished there: nothing of the old sign-in is left, and none comes back",
         i do
      {admin, _} = totp_enabled(i.admin)
      passkey(admin)
      {:ok, link} = Core.issue_setup_link(admin, @actor)
      {old, _} = Core.create_session(admin, %{})
      {:ok, _, entered, _} = Core.enter(person(i), %{})
      {_, key} = api_key_fixture(Core.scope_for(admin))
      other = platform_admin_fixture()
      answer = [%{id: admin.id, email: "New@acme.example"}, %{id: other.id, email: "x@x.example"}]

      # An older directory, or none that is asked properly.
      for bad <- [nil, "x", [%{}], [7]],
          do: assert(:ok = Directory.Passes.settled(Core.directory_accounts(), bad))

      assert {:ok, _, _} = Core.fetch_session(old)

      QPBX.Events.subscribe(QPBX.Events.SessionsRevoked)
      DirectoryNginx.cell_at(%{finished: answer}, fn _ -> %{} end)
      Membership.beat()
      assert_receive {:event, %QPBX.Events.SessionsRevoked{session_ids: [_]}}

      copy = Core.get_reseller_admin(admin.id)
      assert %{from_directory: true, hashed_password: nil, totp_secret: nil} = copy
      assert {copy.recovery_codes, to_string(copy.email)} == {[], "New@acme.example"}
      refute Core.two_factor?(copy)
      assert Core.fetch_session(old) == :error
      assert {:ok, _, _} = Core.fetch_session(entered)
      assert Core.account_from_setup_token(link) == :error
      assert Core.authenticate_reseller_admin(copy.email, password()) == :error
      assert Core.issue_setup_link(copy, @actor) == {:error, :directory_account}
      assert {:ok, _} = Core.authenticate_api_key(key)
      assert Core.get_platform_admin(other.id).email == other.email
      assert [_] = Repo.all(where(AuditLog, action: "directory.account_finished"))

      # A password on its way meanwhile signs nobody in.
      hash = i.admin.hashed_password
      Repo.update_all(where(ResellerAdmin, id: ^admin.id), set: [hashed_password: hash])
      assert Core.authenticate_reseller_admin(copy.email, password()) == :error

      # From here on only the email is taken over; entering is the same account.
      DirectoryNginx.cell_at(%{finished: [%{id: admin.id, email: "b@acme.example"}]}, fn _ ->
        %{}
      end)

      Membership.beat()
      assert to_string(Core.get_reseller_admin(admin.id).email) == "b@acme.example"
      assert [_] = Repo.all(where(AuditLog, action: "directory.account_finished"))
      assert {:ok, %{id: id, handed_up: true}, _, _} = Core.enter(person(i), %{})
      assert id == admin.id

      # Entered since it was listed: a copy like any other.
      listed = Core.directory_accounts()
      {:ok, _, _, _} = Core.enter(person(i), %{ip: "192.0.2.7"})
      Directory.Passes.removed(listed, [admin.id])
      assert Core.get_reseller_admin(admin.id)
    end

    test "stay when the cell leaves, without a password; people it never had go", i do
      {:ok, _, _, _} =
        Core.enter(%{person(i) | id: Ecto.UUID.generate(), email: "c@acme.example"}, %{})

      Directory.Passes.settled(Core.directory_accounts(), [
        %{"id" => i.admin.id, "email" => "now@acme.example"}
      ])

      # Refused by the directory, which a lost one is not, they stay as well.
      refusing = DirectoryNginx.start(__MODULE__.Refusing)
      DirectoryNginx.cell()
      Repo.update_all(Membership, set: [address: refusing])
      Membership.beat()
      assert capture_io(fn -> QPBX.Release.directory_leave() end) =~ "need a setup link"

      assert [%{from_directory: false, hashed_password: nil} = admin] =
               Core.list_reseller_admins(i.r)

      assert {admin.id, to_string(admin.email)} == {i.admin.id, "now@acme.example"}

      conn = signed_in_conn(build_conn(), platform_admin_fixture())
      {:ok, view, _} = live(conn, "/platform/resellers/#{i.r.id}")
      assert has_element?(view, "#without-password", "First remove whoever should not come back")
      assert view |> element("#send-setup-links") |> render_click() =~ "One setup link"
      assert %{args: %{"kind" => "setup_link"}} = setup_job()
      {:ok, token} = Core.issue_setup_link(admin, @actor)
      assert {:ok, _} = Core.account_from_setup_token(token)
    end

    test "one whose email another of the cell's own has by then goes when it leaves", i do
      Directory.Passes.settled(Core.directory_accounts(), [
        %{"id" => i.admin.id, "email" => "now@acme.example"}
      ])

      Repo.insert!(%ResellerAdmin{reseller_id: i.idle.id, email: "now@acme.example", name: "N"})
      capture_io(fn -> QPBX.Release.directory_leave() end)
      refute Core.get_reseller_admin(i.admin.id)
    end

    test "one added while the cell was out stays its own on the way back, and is named", i do
      m = Directory.membership()
      capture_io(fn -> QPBX.Release.directory_leave() end)

      {:ok, new} =
        Core.create_reseller_admin(
          Core.get_reseller!(i.r.id),
          %{name: "New", email: "new@acme.example"},
          @actor
        )

      new =
        %{password: password(), password_confirmation: password()}
        |> then(&Core.complete_setup(new, &1))
        |> elem(1)

      Repo.insert!(%{Map.put(m, :__meta__, %Membership{}.__meta__) | settings_version: nil})
      DirectoryNginx.cell()
      Membership.beat()
      assert Core.get_reseller!(i.r.id).from_directory
      asked = Enum.map(Core.directory_accounts(), & &1.id)
      assert i.admin.id in asked and new.id not in asked
      assert {:ok, _} = Core.authenticate_reseller_admin(new.email, password())

      assert capture_io(fn -> QPBX.Release.directory_status() end) =~
               "admins the directory does not have\t1\n\tnew@acme.example"

      conn = signed_in_conn(build_conn(), platform_admin_fixture())
      {:ok, view, _} = live(conn, "/platform/resellers/#{i.r.id}")
      assert has_element?(view, "#reseller-admins tr", ~r/New\s+This cell's own/)
      refute has_element?(view, "#reseller-admins tr", ~r/#{i.admin.name}\s+This cell's own/)
      assert {:ok, _} = Core.delete_reseller_admin(new, @actor)
    end

    test "none goes, nor anything else, when the directory was restored to before the hand-up",
         i do
      Repo.update_all(Cell, set: [hand_up: "awaited"])
      before = FirstCell.rows()
      cell = Repo.one!(Cell)
      asked = Core.directory_accounts() |> Enum.map(&Map.take(&1, ~w(id kind email own)a))
      body = %{accounts: asked, resellers: List.flatten(Directory.ResellerUse.lists())}

      answer =
        FirstCell.on_directory(fn ->
          assert Directory.gone_accounts(
                   cell,
                   body.accounts |> Jason.encode!() |> Jason.decode!()
                 ) ==
                   {:ok, []}

          asked = Jason.decode!(Jason.encode!(body))
          {:ok, uses} = Directory.ResellerUse.counted(cell, asked["resellers"])
          %{gone: [], finished: [], resellers: uses, settings: Directory.settings_version(cell)}
        end)

      assert answer.settings == nil
      DirectoryNginx.cell_at(answer, fn _ -> %{} end)
      Membership.beat()
      assert FirstCell.rows() == before
      assert Core.get_reseller!(i.r.id).from_directory
      assert {:ok, _} = Core.authenticate_reseller_admin(i.admin.email, password())

      # Left, the cell has all of it to hand up again.
      capture_io(fn -> QPBX.Release.directory_leave() end)
      ids = Enum.map(Core.HandedUp.give(), & &1.id)
      assert Enum.sort(ids) == Enum.sort([i.r.id, i.idle.id])
    end

    test "their email is a company user's here too, and in no other cell", i do
      names = Enum.map(Core.Reservations.all(), &{&1.kind, &1.value})
      email = String.downcase(i.admin.email)
      assert {"user_email", email} in names
      refute {"reseller_admin_email", email} in names
      refute {"slug", "acme"} in names
      refute {"domain", "portal.acme.example"} in names

      entry = [%{"kind" => "user_email", "value" => email, "organization" => nil}]
      Repo.update_all(Reseller, set: [from_directory: false, moved: false])
      # As the directory, which has the admins.
      :persistent_term.put({Directory.Reservations, :member}, false)
      cell = Repo.one!(Cell)
      Repo.update_all(Cell, set: [hand_up: nil])
      assert {:ok, %{taken: [_]}} = Directory.reserve_names(cell, entry, 1)
      Repo.update_all(Cell, set: [hand_up: "done"])
      assert {:ok, %{taken: [], new: [_]}} = Directory.reserve_names(cell, entry, 2)
      # Not of an admin the directory made itself.
      Repo.delete_all(QPBX.Directory.Entry)
      Repo.update_all(ResellerAdmin, set: [handed_up: false])
      assert {:ok, %{taken: [_]}} = Directory.reserve_names(cell, entry, 3)
    end
  end

  # Runs `fun` on a directory that has the reseller, let into the cell, and its admin with `attrs`.
  defp there(i, attrs, fun) do
    cell = Repo.one!(Cell)

    FirstCell.on_directory(fn ->
      i.r
      |> Map.take([:id, :name, :slug, :plan_ids])
      |> then(&struct(Reseller, &1))
      |> Repo.insert!()

      Repo.insert!(%Directory.ResellerCell{reseller_id: i.r.id, cell_id: cell.id})

      %ResellerAdmin{id: i.admin.id, reseller_id: i.r.id, email: i.admin.email, name: "A"}
      |> struct!(attrs)
      |> Repo.insert!()
      |> fun.()
    end)
  end

  defp finished(cell, admin) do
    asked = %{"id" => admin.id, "kind" => "reseller_admin", "email" => "old@acme.example"}
    Directory.finished_accounts(cell, [Map.put(asked, "own", true)])
  end

  defp passkey(admin) do
    Repo.insert!(%Core.Passkey{
      reseller_admin_id: admin.id,
      credential_id: "c",
      public_key: "k",
      name: "K"
    })
  end

  defp person(i) do
    %{
      pass: Ecto.UUID.generate(),
      kind: "reseller_admin",
      id: i.admin.id,
      email: "b@acme.example",
      name: i.admin.name,
      locale: "en",
      reseller_id: i.r.id
    }
  end

  defp setup_job, do: Repo.one!(from j in Oban.Job, where: like(j.worker, "%SetupLink%"))

  defmodule Refusing do
    @moduledoc false
    @behaviour Plug
    @impl true
    def init(opts), do: opts
    @impl true
    def call(conn, _), do: Plug.Conn.send_resp(conn, 401, "{}")
  end

  test "an installation of an older release is told to upgrade first" do
    json = Jason.encode!(%{first_cell: [%{id: Ecto.UUID.generate(), admins: []}]})
    hash = :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
    said = %{"part" => 0, "parts" => 1, "hash" => hash, "data" => Base.encode64(json)}
    cell = Repo.one!(Cell)

    assert {:ok, %{state: "awaited", refused: text}} =
             FirstCell.on_directory(fn -> Directory.take_hand_up(cell, said) end)

    assert text =~ "older release than the directory: upgrade it first"
  end

  describe "cut off" do
    test "no yes: nothing happens, and the token is still good", %{token: token} do
      installation()
      {url, _} = FirstCell.start()
      assert hand_up(url, token <> "\nno", nil) =~ "nothing was handed up"
      assert Directory.membership() == nil
      assert hand_up(url, token <> "\nyes", nil) =~ "handed up. The settings"
    end

    test "before the directory has it: nothing moved, and the command goes on without a token",
         c do
      i = installation()
      {:ok, flag} = Agent.start_link(fn -> true end)

      lose = fn
        "/directory/hand_up", %{"part" => _} -> Agent.get(flag, & &1) && :request
        _, _ -> false
      end

      {url, made} = FirstCell.start(lose)
      assert hand_up(url, c.token) =~ "error:"
      assert Agent.get(made, & &1) == nil
      # Its heartbeats bring nothing meanwhile.
      Membership.beat()
      assert %{settings_version: nil} = Directory.membership()
      refute Core.get_plan!(i.basic.id).from_directory
      assert {:ok, "awaited"} = FirstCell.state()
      Agent.update(flag, fn _ -> false end)
      assert capture_io("yes\n", fn -> QPBX.Release.directory_join(url) end) =~ "copies now"
      assert Core.get_plan!(i.basic.id).from_directory
    end

    test "the answer lost after it: the command, or the next heartbeat, brings the copy", c do
      i = installation()
      lose = fn path, body -> path == "/directory/hand_up" and body != %{} and :answer end
      {url, made} = FirstCell.start(lose)
      assert hand_up(url, c.token) =~ "error:"
      assert Agent.get(made, & &1.state) == "done"
      refute Core.get_plan!(i.basic.id).from_directory
      assert capture_io(fn -> QPBX.Release.directory_join(url) end) =~ "copies now"
      assert Core.get_plan!(i.basic.id).from_directory
      assert Repo.aggregate(where(AuditLog, action: "directory.handed_up"), :count) == 1
    end
  end

  describe "refused by the directory, with nothing written" do
    setup %{token: token} do
      i = installation()
      test = self()

      {url, _} =
        FirstCell.start(fn _, body ->
          if data = body["data"], do: send(test, {:sent, data})
          false
        end)

      hand_up(url, token)
      assert_received {:sent, data}
      Map.merge(i, %{sent: data |> Base.decode64!() |> Jason.decode!(), cell: Repo.one!(Cell)})
    end

    test "taken as sent, but not a wrong hash, a part out of turn or too much", c do
      take = fn said -> FirstCell.on_directory(fn -> Directory.take_hand_up(c.cell, said) end) end
      said = said(c.sent)
      assert {:ok, %{state: "done"}} = take.(said)
      assert {:error, :invalid_request} = take.(%{said | "hash" => "x"})
      assert {:error, :invalid_request} = take.(%{said | "part" => 1, "parts" => 2})
      assert {:error, :invalid_request} = take.(%{said | "parts" => 51})
      assert {:error, :invalid_request} = take.(%{said | "data" => "?"})
      assert {:error, :invalid_request} = take.(%{"part" => 0})
    end

    test "what is wrong in it is named", c do
      first = fn change -> Map.update!(c.sent, "first_cell", fn [a, b] -> [change.(a), b] end) end

      for {content, why} <- [
            {Map.delete(c.sent, "plans"), "plan"},
            {Map.put(c.sent, "first_cell", []), "resellers"},
            {Map.put(c.sent, "first_cell", "x"), "resellers"},
            {Map.put(c.sent, "later", []), "same release"},
            {first.(&%{&1 | "portal_domain" => "not a domain"}), "portal_domain"},
            {first.(&%{&1 | "smtp_password" => "?"}), "smtp_password"},
            {first.(&%{&1 | "discount" => "300"}), "discount"},
            {first.(&%{&1 | "logo_light" => Base.encode64("<svg/>")}), "logo"},
            {first.(&%{&1 | "admins" => [%{"id" => "x"}]}), "id"},
            {first.(&%{&1 | "id" => Ecto.UUID.generate()}), "resellers"}
          ] do
        {:ok, answer} =
          FirstCell.on_directory(fn -> Directory.take_hand_up(c.cell, said(content)) end)

        assert %{state: "awaited", refused: text} = answer
        assert text =~ why
      end
    end

    test "one that is not new any more says what is there", c do
      answer =
        FirstCell.on_directory(fn ->
          plan(%{name: "Mine"})
          Directory.take_hand_up(c.cell, said(c.sent))
        end)

      assert {:ok,
              %{state: "awaited", refused: "the directory is not new any more (plans: 1)" <> _}} =
               answer
    end
  end

  test "the month of the move is billed here, whole, the next ones there; those before stay", c do
    i = installation()

    record = fn from, to ->
      for day <- Date.range(from, to), do: :ok = Day.record(DateTime.new!(day, ~T[12:00:00]))
    end

    totals = fn statements ->
      Map.new(
        statements,
        &{&1.customer_name, &1.total |> Decimal.normalize() |> Decimal.to_string()}
      )
    end

    bill = %{"Direct" => "27.75", "Acme" => "26.25"}
    record.(~D[2026-03-01], ~D[2026-04-09])
    assert {:ok, march} = Billing.draft_statements(~D[2026-03-01], @actor)
    assert totals.(march) == bill
    {[approved], [draft]} = Enum.split_with(march, & &1.reseller_id)
    {:ok, approved} = Billing.approve_statement(approved, @actor)

    test = self()

    {url, _} =
      FirstCell.start(fn _, body ->
        if data = body["data"], do: send(test, {:sent, data})
        false
      end)

    hand_up(url, c.token)
    assert_received {:sent, data}
    Repo.update_all(Handover, set: [since: ~D[2026-04-01]])
    record.(~D[2026-04-10], ~D[2026-05-31])

    # March: as if nothing had happened.
    assert Repo.reload!(approved) == approved
    assert {:ok, _} = Billing.approve_statement(Repo.reload!(draft), @actor)
    # April: here, and named to the directory, which gets no day of it.
    assert {:ok, april} = Billing.draft_statements(~D[2026-04-01], @actor)
    assert totals.(april) == bill
    later = ~D[2026-06-02]
    both = Enum.sort([i.direct.id, i.sold.id])
    answer = Handover.answer(~D[2026-04-01], ~D[2026-04-30], later)
    assert {Enum.sort(answer.own), answer.days} == {both, []}
    # May: there, once.
    assert Billing.draft_statements(~D[2026-05-01], @actor) == {:error, :directory}

    weeks =
      for from <- [1, 8, 15, 22, 29] do
        from = Date.new!(2026, 5, from)
        answer = Handover.answer(from, ~D[2026-05-31], later)

        assert {answer.own, answer.approved |> Enum.filter(&(&1.month == ~D[2026-05-01]))} ==
                 {[], []}

        {from, answer}
      end

    cell = Repo.one!(Cell)

    may =
      FirstCell.on_directory(fn ->
        {:ok, %{state: "done"}} =
          Directory.take_hand_up(cell, data |> Base.decode64!() |> Jason.decode!() |> said())

        :ok = Billing.open_cell_months(cell, ~D[2026-05-01], later)

        for {from, answer} <- weeks do
          discounts = for d <- answer.discounts, do: %{d | percent: Decimal.new(d.percent)}
          :ok = Billing.cell_discounts(cell.id, discounts)
          days = for d <- answer.days, do: Map.put(d, :reseller_name, d.reseller_id && "Acme")
          given = %{days: days, own: [], refused: nil, whole?: true, moved: [], yielding: []}
          :ok = Billing.take_days(cell.id, ~D[2026-05-01], {from, answer.through}, given)
        end

        Billing.draft_statements(~D[2026-05-01], @actor)
      end)

    assert {:ok, may} = may
    assert totals.(may) == bill
  end

  defp said(content) do
    json = Jason.encode!(content)
    hash = :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
    %{"part" => 0, "parts" => 1, "hash" => hash, "data" => Base.encode64(json)}
  end
end
