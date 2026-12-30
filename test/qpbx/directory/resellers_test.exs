defmodule QPBX.Directory.ResellersTest do
  @moduledoc "A directory's resellers copied to a cell: this installation is the one, then the other."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import ExUnit.CaptureLog
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Events, Notify, Repo}
  alias QPBX.Core.{AuditLog, Did, Reseller, ResellerAdmin, Scope, SharedResellers, SharedSettings}
  alias QPBX.Directory.{Membership, X509}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}
  @password "s3cret-of-the-mail-server"
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "light">>
  @dark <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "dark">>

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    plan = plan_fixture()

    {:ok, r} =
      Core.create_reseller(
        %{name: "Acme", slug: "acme", plan_ids: [plan.id], max_concurrent_calls: 9},
        @actor
      )

    %{plan: plan, r: r}
  end

  defp brand(r, attrs \\ %{}) do
    all = %{
      product_name: "Acme Voice",
      support_email: "help@acme.example",
      support_url: "https://acme.example",
      portal_domain: "portal.acme.example",
      smtp_host: "mail.acme.example",
      smtp_port: 465,
      smtp_username: "acme",
      smtp_password: @password,
      mail_from: "pbx@acme.example"
    }

    {:ok, r} = Core.update_reseller_brand(r, Map.merge(all, attrs), @actor)
    r
  end

  # What the directory says, and this installation without it, as a cell before its first copy.
  defp taken_off(r) do
    content = DirectoryNginx.content()
    Repo.delete!(r)
    content
  end

  defp row(content, id), do: Enum.find(content["resellers"], &(&1["id"] == id))

  defp put_row(content, id, attrs) do
    update_in(content, ["resellers"], fn rows ->
      Enum.map(rows, &if(&1["id"] == id, do: Map.merge(&1, attrs), else: &1))
    end)
  end

  defp company(r, plan) do
    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    t
  end

  defp number(attrs) do
    trunk = %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]}
    {:ok, trunk} = Core.create_trunk(@platform, trunk, @actor)
    Core.create_did(@platform, Map.put(attrs, :trunk_id, trunk.id), @actor)
  end

  defp copied(r) do
    content = taken_off(r)
    assert %{settings_error: nil} = DirectoryNginx.copy(content)
    {content, Core.get_reseller!(r.id)}
  end

  defp parts(content, id, values) do
    mark = row(content, id)["directory_mark"]

    DirectoryNginx.reseller_parts(fn ^id, part ->
      case values[part] do
        status when is_integer(status) -> status
        nil -> %{mark: mark, value: nil}
        value -> %{mark: mark, value: Base.encode64(value)}
      end
    end)
  end

  describe "the copy" do
    test "holds what the reseller is, of its domain a hash, no password or logo", %{
      r: r,
      plan: plan
    } do
      r = brand(r)
      {:ok, r} = Notify.put_brand_logo(r, "light", @png, @actor)
      content = DirectoryNginx.content()
      json = Jason.encode!(content)

      for secret <- [@password, Base.encode64(@password), r.logo_light, "portal.acme.example"],
          do: refute(json =~ secret)

      for hash <- [:sha256, :sha, :md5, :sha512],
          do: refute(json =~ Base.encode16(:crypto.hash(hash, @password), case: :lower))

      {^content, copy} = copied(r)
      # The copy has none.
      unmarked =
        &Map.update!(&1, "resellers", fn rows ->
          Enum.map(rows, fn r -> Map.delete(r, "domain_mark") end)
        end)

      assert unmarked.(DirectoryNginx.content()) == unmarked.(content)

      assert %{
               name: "Acme",
               slug: "acme",
               from_directory: true,
               max_concurrent_calls: 9,
               product_name: "Acme Voice",
               support_url: "https://acme.example",
               smtp_host: "mail.acme.example",
               smtp_port: 465,
               smtp_username: "acme",
               mail_from: "pbx@acme.example",
               smtp_password: nil,
               logo_light: nil,
               portal_domain: nil
             } = copy

      assert copy.plan_ids == [plan.id]
      refute_received {:asked_reseller, _, _}
    end

    test "its mark is another with every password and logo, and nil without", %{r: r} do
      assert SharedResellers.mark(r) == nil
      with_password = brand(r)
      {:ok, light} = Notify.put_brand_logo(with_password, "light", @png, @actor)
      {:ok, dark} = Notify.put_brand_logo(light, "dark", @dark, @actor)
      other = brand(dark, %{smtp_password: "another"})
      marks = Enum.map([with_password, light, dark, other], &SharedResellers.mark/1)
      assert length(Enum.uniq(marks)) == 4
      renamed = brand(other, %{product_name: "New", smtp_password: ""})
      assert SharedResellers.mark(renamed) == SharedResellers.mark(other)
    end

    test "checked as a change typed there; what is not valid refuses the whole", %{r: r} do
      content = taken_off(r)

      for {field, value} <- [
            {"slug", "Not a slug"},
            {"max_tenants", -1},
            {"support_url", "javascript:x"},
            {"plan_ids", [Ecto.UUID.generate()]},
            {"id", "x"}
          ] do
        bad = put_row(content, r.id, %{field => value})
        assert "resellers: " <> _ = DirectoryNginx.copy(bad).settings_error
        refute Core.get_reseller(r.id)
      end
    end

    test "two that change names with each other", %{r: a} do
      {:ok, b} = Core.create_reseller(%{name: "Bell", slug: "bell"}, @actor)
      content = DirectoryNginx.content()
      Repo.delete_all(Reseller)
      DirectoryNginx.copy(content)

      swapped =
        content |> put_row(a.id, %{"name" => "Bell"}) |> put_row(b.id, %{"name" => "Acme"})

      assert %{settings_error: nil} = DirectoryNginx.copy(swapped)
      assert Core.get_reseller!(a.id).name == "Bell"
      assert Core.get_reseller!(b.id).name == "Acme"
    end

    test "a name or short name in use here refuses it, saying what to rename", %{r: r} do
      content = taken_off(r)
      {:ok, own} = Core.create_reseller(%{name: "Acme", slug: "other"}, @actor)
      m = DirectoryNginx.copy(content)
      assert m.settings_error =~ "with the name of another on the directory: Acme: rename them"
      assert m.settings_refused
      {:ok, _} = Core.update_reseller(own, %{name: "Mine"}, @actor)
      assert %{settings_error: nil} = DirectoryNginx.copy(content)

      Repo.delete_all(Reseller)
      own = Repo.insert!(%Reseller{name: "Mine", slug: "acme"})
      content = put_row(content, r.id, %{"max_tenants" => 5})
      assert DirectoryNginx.copy(content).settings_error =~ "short names of resellers"
      Repo.delete!(own)

      tenant = tenant_fixture()
      Repo.update_all(from(t in Core.Tenant, where: t.id == ^tenant.id), set: [slug: "acme"])
      assert DirectoryNginx.copy(content).settings_error =~ "others have here: acme:"
      refute Core.get_reseller(r.id)
    end

    test "a plan taken from it: its company runs on, no other gets it", %{r: r, plan: plan} do
      {content, r} = copied(r)
      t = company(r, plan)

      without =
        content
        |> put_row(r.id, %{"plan_ids" => []})
        |> Map.update!("plans", fn plans -> Enum.reject(plans, &(&1["id"] == plan.id)) end)

      assert %{settings_error: nil} = DirectoryNginx.copy(without)
      assert Core.get_tenant!(t.id).plan.id == plan.id
      other = tenant_fixture(%{plan_id: plan.id})
      assert {:error, cs} = Core.update_tenant(other, %{reseller_id: r.id}, @actor)
      assert %{plan_id: ["is not one of the reseller's plans"]} = QPBX.DataCase.errors_on(cs)
    end

    test "a plan gone with the last reseller that could use it goes in the same copy", %{r: r} do
      extra = plan(%{name: "Extra"})
      {:ok, r} = Core.update_reseller(r, %{plan_ids: [extra.id | r.plan_ids]}, @actor)
      {content, _} = copied(r)

      without =
        content
        |> put_row(r.id, %{"plan_ids" => r.plan_ids -- [extra.id]})
        |> Map.update!("plans", fn plans -> Enum.reject(plans, &(&1["id"] == extra.id)) end)

      assert %{settings_error: nil} = DirectoryNginx.copy(without)
      refute Repo.get(Core.Plan, extra.id)
    end
  end

  test "a suspension copied acts as one here, and so does its end", %{r: r, plan: plan} do
    {content, r} = copied(r)
    t = company(r, plan)
    user = user_fixture(t)
    {token, _} = Core.create_session(user)

    {:ok, _, key} =
      Core.create_api_key(
        %Scope{kind: :tenant, tenant_id: t.id},
        %{name: "k", scopes: ["read"]},
        @actor
      )

    Events.subscribe(Events.TenantsChanged)
    id = t.id

    at = DateTime.to_iso8601(DateTime.utc_now(:second))
    DirectoryNginx.copy(put_row(content, r.id, %{"suspended_at" => at}))
    assert_receive {:event, %{tenant_id: ^id}}
    assert Core.fetch_session(token) == :error
    assert Core.authenticate_user(user.email, password()) == {:error, :suspended}
    assert Core.authenticate_api_key(key) == {:error, :suspended}
    assert Core.telephony_tenant(id).suspended

    # Cut off after the commit, before anyone was told: the next start does it.
    Repo.update_all(Reseller, set: [suspended_at: nil])
    {token, _} = Core.create_session(user)
    Repo.update_all(Reseller, set: [suspended_at: DateTime.utc_now(:second)])
    SharedSettings.announce(:all)
    Repo.update_all(Reseller, set: [suspended_at: nil])
    assert Core.fetch_session(token) == :error

    DirectoryNginx.copy(put_row(content, r.id, %{"max_concurrent_calls" => 2}))
    assert_receive {:event, %{tenant_id: ^id}}
    refute Core.telephony_tenant(id).suspended
    assert Core.telephony_tenant(id).reseller.max_calls == 2
  end

  describe "the password and the logos" do
    test "asked for once it has a company here, stored encrypted, told to nobody", c do
      r = brand(c.r)
      {:ok, r} = Notify.put_brand_logo(r, "light", @png, @actor)
      {:ok, r} = Notify.put_brand_logo(r, "dark", @dark, @actor)
      Repo.delete_all(AuditLog)

      log =
        capture_log([level: :debug], fn ->
          {content, r} = copied(r)
          values = %{"password" => @password, "logo_light" => @png, "logo_dark" => @dark}
          parts(content, r.id, values)
          Membership.beat()
          refute_received {:asked_reseller, _, _}
          company(r, c.plan)
          Membership.beat()
          for part <- Map.keys(values), do: assert_received({:asked_reseller, _, ^part})
        end)

      copy = Core.get_reseller!(r.id)
      assert copy.smtp_password == @password
      assert Notify.brand_logo(copy, "light") == {:ok, "image/png", @png}
      assert Notify.brand_logo(copy, "dark") == {:ok, "image/png", @dark}
      Membership.beat()
      refute_received {:asked_reseller, _, _}

      %{rows: [[kept]]} =
        Repo.query!("select smtp_password from resellers where slug = 'acme'")

      audited = Repo.all(AuditLog) |> inspect(limit: :infinity, printable_limit: :infinity)
      hash = :sha256 |> :crypto.hash(@password) |> Base.encode16(case: :lower)

      for text <- [log, audited, kept],
          secret <- [@password, Base.encode64(@password), hash],
          do: assert(:binary.match(text, secret) == :nomatch)
    end

    test "what failed is asked for again; what came stays", %{r: r, plan: plan} do
      r = brand(r)
      {:ok, r} = Notify.put_brand_logo(r, "light", @png, @actor)
      {content, r} = copied(r)
      company(r, plan)
      parts(content, r.id, %{"password" => 500, "logo_light" => @png})
      Membership.beat()
      assert %{smtp_password: nil, logo_light: nil} = Core.get_reseller!(r.id)

      parts(content, r.id, %{"password" => @password, "logo_light" => 500})
      Membership.beat()
      assert %{smtp_password: @password, logo_light: nil} = Core.get_reseller!(r.id)

      # Not a picture, though the directory says so.
      parts(content, r.id, %{"password" => @password, "logo_light" => "<svg/>"})
      Membership.beat()
      assert Core.get_reseller!(r.id).logo_light == nil

      # Changed there since the copy: the next one names the new mark.
      DirectoryNginx.reseller_parts(fn _, _ -> %{mark: "newer", value: Base.encode64("x")} end)
      Membership.beat()
      assert Core.get_reseller!(r.id).smtp_password == @password

      parts(content, r.id, %{"password" => @password, "logo_light" => @png})
      Membership.beat()
      assert "" <> _ = Core.get_reseller!(r.id).logo_light

      # Taken off there.
      none = put_row(content, r.id, %{"directory_mark" => nil})
      parts(none, r.id, %{})
      DirectoryNginx.copy(none)
      assert %{smtp_password: nil, logo_light: nil} = Core.get_reseller!(r.id)
    end

    test "the directory answers a joined cell only, a part at a time under 1 MB", %{r: r} do
      {:ok, r} =
        Notify.put_brand_logo(
          brand(r),
          "light",
          @png <> :binary.copy("x", 512 * 1024 - 13),
          @actor
        )

      :ok = Directory.put_reseller_cells(r, ["here"], @actor)
      certificate = DirectoryNginx.escaped(Directory.membership().certificate)

      ask = &asked/3
      mark = SharedResellers.mark(r)
      password = Base.encode64(@password)

      assert %{"mark" => ^mark, "value" => ^password} =
               ask.(certificate, %{id: r.id, part: "password"}, 200)

      assert %{"value" => nil} = ask.(certificate, %{id: r.id, part: "logo_dark"}, 200)
      light = ask.(certificate, %{id: r.id, part: "logo_light"}, 200)
      assert byte_size(Base.decode64!(light["value"])) == 512 * 1024
      assert byte_size(Jason.encode!(light)) < 1_000_000

      for body <- [
            %{},
            %{id: r.id},
            %{id: r.id, part: "slug"},
            %{id: Ecto.UUID.generate(), part: "password"},
            %{id: %{}, part: []}
          ],
          do: assert(ask.(certificate, body, 422) == %{"error" => "invalid_request"})

      # A file that cannot be read is no answer that there is none.
      Repo.update_all(Reseller, set: [logo_dark: "brand/not-there"])
      ask.(certificate, %{id: r.id, part: "logo_dark"}, 422)

      {:ok, _} = Directory.remove_cell("here", @actor)
      assert ask.(certificate, %{id: r.id, part: "password"}, 401) == %{"error" => "unknown_cell"}
    end

    defp asked(certificate, body, status) do
      build_conn()
      |> Plug.Test.put_peer_data(%{address: {127, 0, 0, 1}, port: 1, ssl_cert: nil})
      |> put_req_header("x-cell-certificate", certificate)
      |> put_req_header("content-type", "application/json")
      |> post("/directory/reseller", Jason.encode!(body))
      |> json_response(status)
    end

    test "only a cell the reseller may be in gets any; a password given is audited", %{r: r} do
      r = brand(r)
      here = DirectoryNginx.escaped(Directory.membership().certificate)

      {:ok, _, token} =
        Directory.invite_cell(%{name: "other", address: "https://other.test"}, @actor)

      {:ok, der, _} = Directory.accept_cell(token, X509.request(X509.new_key()))
      other = DirectoryNginx.escaped(der)
      body = %{id: r.id, part: "password"}
      unknown = asked(here, %{body | id: Ecto.UUID.generate()}, 422)

      # None until one is chosen.
      assert asked(here, body, 422) == unknown
      :ok = Directory.put_reseller_cells(r, ["here", "nobody"], @actor)
      for part <- ~w(password logo_light), do: asked(here, %{body | part: part}, 200)

      for part <- ~w(password logo_light),
          do: assert(asked(other, %{body | part: part}, 422) == unknown)

      assert [%{target_id: id, changes: %{"cell" => "here"}} = entry] =
               Repo.all(from a in AuditLog, where: a.action == "directory.reseller_password")

      assert id == r.id
      refute inspect(entry) =~ @password
      refute Jason.encode!(DirectoryNginx.content()) =~ "\"here\""

      # Removed and invited again, it starts with none.
      {:ok, _} = Directory.remove_cell("here", @actor)
      assert Directory.reseller_cells(r.id) == []
      attrs = %{name: "here", address: "https://here.example.test"}
      {:ok, _, token} = Directory.invite_cell(attrs, @actor, true)
      {:ok, der, _} = Directory.accept_cell(token, X509.request(X509.new_key()))
      assert Directory.reseller_cells(r.id) == []
      assert asked(DirectoryNginx.escaped(der), body, 422) == unknown
    end

    test "a cell refused them keeps what it has, and its heartbeat goes on", %{r: r, plan: plan} do
      {content, r} = copied(brand(r))
      company(r, plan)
      parts(content, r.id, %{"password" => @password})
      Membership.beat()
      newer = put_row(content, r.id, %{"directory_mark" => "newer"})
      DirectoryNginx.reseller_parts(fn _, _ -> 422 end)
      assert %{last_error: nil, settings_error: nil} = DirectoryNginx.copy(newer)
      assert_received {:asked_reseller, _, "password"}
      assert Core.get_reseller!(r.id).smtp_password == @password
    end
  end

  describe "in a cell" do
    test "Core refuses to make one or change a copy; the cell's own stays its own", %{
      r: r,
      plan: plan
    } do
      {:ok, own} =
        Core.create_reseller(%{name: "Mine", slug: "mine", plan_ids: [plan.id]}, @actor)

      content =
        DirectoryNginx.content()
        |> Map.update!("resellers", fn rows -> Enum.reject(rows, &(&1["id"] == own.id)) end)

      stale = r
      Repo.delete!(r)
      DirectoryNginx.copy(content)
      r = Core.get_reseller!(r.id)

      {:ok, admin} =
        Repo.insert(%ResellerAdmin{
          reseller_id: r.id,
          email: "a@acme.example",
          name: "A",
          locale: "en",
          from_directory: true
        })

      refused = {:error, :directory}
      assert Core.create_reseller(%{name: "New", slug: "new"}, @actor) == refused

      changes = fn r ->
        [
          Core.update_reseller(r, %{name: "X"}, @actor),
          Core.suspend(r, @actor),
          Core.resume(r, @actor),
          Core.update_reseller_brand(r, %{product_name: "X"}, @actor),
          Core.finish_reseller_onboarding(r, @actor),
          Notify.put_brand_logo(r, "light", @png, @actor),
          Notify.put_brand_logo(r, "light", nil, @actor),
          Core.create_reseller_admin(r, %{name: "B", email: "b#{unique()}@acme.example"}, @actor)
        ]
      end

      # Also with the record of a page opened before.
      for r <- [r, stale], answer <- changes.(r), do: assert(answer == refused)
      assert Core.delete_reseller_admin(admin, @actor) == {:error, :directory_account}
      here = %ResellerAdmin{reseller_id: r.id, email: "own@acme.example", name: "O", locale: "en"}
      assert {:ok, _} = here |> Repo.insert!() |> Core.delete_reseller_admin(@actor)
      assert [%{from_directory: true}] = Core.list_reseller_admins(r)
      assert Notify.delete_reseller(r, @actor) == refused
      assert Core.get_reseller!(r.id) == r

      for {:error, e} <- changes.(own), do: assert(match?(%Ecto.Changeset{}, e))
      assert Core.get_reseller!(own.id).name == "X"
      assert Core.get_reseller!(own.id).onboarded_at
    end

    test "companies, numbers and API keys under a copy stay possible", %{r: r, plan: plan} do
      {_, r} = copied(r)
      t = company(r, plan)

      {:ok, did} =
        number(%{number: "+442079460777", reseller_id: r.id})

      assert did.reseller_id == r.id
      assert Core.get_tenant!(t.id).reseller_id == r.id
      scope = %Scope{kind: :reseller, reseller_id: r.id}
      {:ok, _} = Core.assign_reseller_did(scope, did.id, t.id, @actor)
    end

    test "one removed on the directory goes once nothing hangs on it", %{r: r, plan: plan} do
      {content, r} = copied(r)
      t = company(r, plan)
      without = %{content | "resellers" => []}
      {:ok, did} = number(%{number: "+442079460778", tenant_id: t.id})
      assert %{settings_error: nil} = DirectoryNginx.copy(without)
      assert %{from_directory: true, directory_removed_at: %DateTime{}} = Core.get_reseller!(r.id)
      assert Core.update_reseller(r, %{name: "X"}, @actor) == {:error, :directory}

      # Back there.
      assert %{settings_error: nil} = DirectoryNginx.copy(content)
      assert Core.get_reseller!(r.id).directory_removed_at == nil
      DirectoryNginx.copy(without)

      Repo.update_all(Membership, set: [settings_refused: true])
      currency("ILS")
      price(plan)
      Repo.update_all(Membership, set: [settings_refused: false])
      :ok = Billing.Day.record()
      {:ok, _} = Core.update_tenant(Core.get_tenant!(t.id), %{reseller_id: nil}, @actor)
      Repo.update_all(from(d in Did, where: d.id == ^did.id), set: [reseller_id: r.id])
      Membership.beat()
      assert Core.get_reseller(r.id)
      Repo.update_all(Did, set: [reseller_id: nil])
      Membership.beat()
      # This month is not billed yet.
      assert Core.get_reseller(r.id)
      Repo.delete_all(Billing.Day)
      Membership.beat()
      refute Core.get_reseller(r.id)
      assert Repo.get_by!(AuditLog, action: "reseller.delete").target_id == r.id
    end

    test "one made anew there under the same names takes the place of an unused one", %{r: r} do
      {content, r} = copied(r)
      new = Ecto.UUID.generate()
      assert %{settings_error: nil} = DirectoryNginx.copy(put_row(content, r.id, %{"id" => new}))
      refute Core.get_reseller(r.id)
      assert %{name: "Acme", slug: "acme"} = Core.get_reseller!(new)
    end

    test "its addresses lead to the directory: links, brand and certificates here do not", %{
      r: r,
      plan: plan
    } do
      {_, r} = copied(r)
      t = company(r, plan)
      address = Core.reseller_default_address(r)
      assert Core.address_owner(address) == nil
      refute address in Core.certificate_domains()
      assert t.sip_domain in Core.certificate_domains()
      assert Core.portal_url(t) == Core.portal_url(nil)
      Repo.update_all(Reseller, set: [portal_domain: "portal.acme.example"])
      refute "portal.acme.example" in Core.certificate_domains()
      assert Core.address_owner("portal.acme.example") == nil
      # Its brand still shows on the company's own address.
      Repo.update_all(Reseller, set: [product_name: "Acme Voice"])
      assert Core.brand_of_host(t.sip_domain).name == "Acme Voice"
    end

    test "its names, and its admins', are not the cell's to list or reserve", %{r: r} do
      {_, r} = copied(r)

      {:ok, _} =
        Repo.insert(%ResellerAdmin{
          reseller_id: r.id,
          email: "a@acme.example",
          name: "A",
          locale: "en",
          from_directory: true
        })

      refute Enum.any?(Core.Reservations.all(), &(&1.organization == r.id))
    end
  end

  describe "leaving" do
    test "copies become the cell's own with password and logos; one without a company goes", c do
      {:ok, idle} = Core.create_reseller(%{name: "Idle", slug: "idle"}, @actor)
      {:ok, r} = Notify.put_brand_logo(brand(c.r), "light", @png, @actor)
      content = DirectoryNginx.content()
      Repo.delete_all(Reseller)
      parts(content, r.id, %{"password" => @password, "logo_light" => @png})
      DirectoryNginx.copy(content)
      r = Core.get_reseller!(r.id)
      company(r, c.plan)
      Membership.beat()
      idle_logo = Core.get_reseller!(r.id).logo_light
      {:ok, _} = Directory.leave(@actor)

      refute Core.get_reseller(idle.id)
      own = Core.get_reseller!(r.id)
      assert %{from_directory: false, directory_mark: nil, smtp_password: @password} = own
      assert own.logo_light == idle_logo
      assert {:ok, _} = Core.update_reseller(own, %{name: "Mine now"}, @actor)
      assert Core.address_owner(Core.reseller_default_address(own)).id == own.id
    end

    test "one without a company but with days to be billed stays, and its discount", c do
      {_, r} = copied(c.r)
      t = company(r, c.plan)
      Repo.update_all(Membership, set: [settings_refused: true])
      currency("ILS")
      price(c.plan)
      Repo.update_all(Membership, set: [settings_refused: false])
      # Off what this cell bills itself.
      {:ok, _} = Billing.put_discount(r, "5", @actor)
      :ok = Billing.Day.record()
      {:ok, _} = Core.update_tenant(Core.get_tenant!(t.id), %{reseller_id: nil}, @actor)
      assert Billing.billed_resellers() == [r.id]
      [discount] = Billing.list_discounts()
      {:ok, _} = Directory.leave(@actor)
      own = Core.get_reseller!(r.id)
      refute own.from_directory
      assert Billing.list_discounts() == [discount]
    end

    test "joining again: one let go here since is refused until alike, then followed", %{
      r: r,
      plan: plan
    } do
      {:ok, _} = Core.suspend(r, @actor)
      r = brand(Core.get_reseller!(r.id))
      {content, r} = copied(r)
      company(r, plan)
      membership = Directory.membership()
      {:ok, _} = Directory.leave(@actor)

      {:ok, own} =
        Core.update_reseller(Core.get_reseller!(r.id), %{max_concurrent_calls: 1}, @actor)

      {:ok, _} = Core.update_reseller_brand(own, %{smtp_password: "since"}, @actor)

      Repo.insert!(%{membership | settings_version: nil} |> Ecto.put_meta(state: :built))
      Directory.Reservations.joined_here()
      parts(content, r.id, %{"password" => @password})
      m = DirectoryNginx.copy(content)
      assert m.settings_error =~ "limited or suspended other than on the directory: Acme"

      {:ok, _} =
        Core.update_reseller(Core.get_reseller!(r.id), %{max_concurrent_calls: 9}, @actor)

      assert %{settings_error: nil} = DirectoryNginx.copy(content)
      assert %{from_directory: true, smtp_password: @password} = Core.get_reseller!(r.id)
    end
  end
end
