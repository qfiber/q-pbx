defmodule QPBX.Directory.ReadOnlyTest do
  @moduledoc "In a cell, what its directory decides is only read: in Core, Billing and Notify, the API and the portal."
  use QPBX.Web.ConnCase, async: false
  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Core.{NumberRule, Scope}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}
  @refused {:error, :directory}

  setup %{conn: conn} do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    {:ok, plan} = Core.create_plan(%{name: "Basic"}, @actor)
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "ILS"}, @actor)
    prices = %{monthly: "10", included_extensions: 0, extension_price: "1", included_minutes: 0}
    {:ok, _} = Billing.put_prices(plan, prices, @actor)
    {:ok, prefix} = Core.create_number_class(@platform, %{prefix: "+44", class: "local"}, @actor)

    {:ok, special} =
      Core.put_special_numbers(@platform, %{country_code: "49", numbers: ["11X"]}, @actor)

    {conn, admin} = signed_in(conn, platform_admin_fixture())
    token = api_token_fixture(@platform, ~w(read write admin))

    %{conn: conn, admin: admin, token: token, plan: plan, prefix: prefix, special: special}
  end

  defp cell do
    DirectoryNginx.cell()
    Repo.update_all(Directory.Membership, set: [settings_version: "1"])
    assert "https://" <> _ = address = Directory.managed_by()
    address
  end

  defp api(token, method, path, body \\ %{}) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> dispatch(QPBX.Web.Endpoint, method, "/v1" <> path, Jason.encode!(body))

    {conn.status, if(conn.resp_body != "", do: Jason.decode!(conn.resp_body))}
  end

  test "the directory itself, also when it is a cell of its own, changes them as ever", %{
    plan: plan
  } do
    assert Directory.managed_by() == nil
    assert {:ok, _} = Core.update_plan(plan, %{name: "More"}, @actor)
  end

  test "every function that changes them", %{plan: plan, prefix: prefix, special: special} do
    before = DirectoryNginx.content()
    class = hd(Core.list_destination_classes())
    cell()

    for change <- [
          fn -> Core.create_plan(%{name: "New"}, @actor) end,
          fn -> Core.update_plan(plan, %{name: "New"}, @actor) end,
          fn -> Core.put_number_rule(@platform, %{country_code: "1"}, @actor) end,
          fn -> Core.create_number_class(@platform, %{prefix: "+1", class: "local"}, @actor) end,
          fn -> Core.delete_number_class(@platform, prefix.id, @actor) end,
          fn ->
            Core.put_special_numbers(@platform, %{country_code: "1", numbers: ["911"]}, @actor)
          end,
          fn -> Core.delete_special_numbers(@platform, special.id, @actor) end,
          fn -> Core.create_destination_class(@platform, %{key: "sat", name: "Sat"}, @actor) end,
          fn -> Core.update_destination_class(@platform, class, %{name: "X"}, @actor) end,
          fn -> Core.delete_destination_class(@platform, class, @actor) end,
          fn -> Core.update_platform_limits(%{session_hours: 3}, @actor) end,
          fn -> Core.update_platform_settings(%{clock: "12"}, @actor) end,
          fn -> Billing.put_prices(plan, %{monthly: "1"}, @actor) end,
          fn -> Billing.delete_prices(plan, @actor) end,
          fn -> Notify.save_email_template("test", "en", %{subject: "S", body: "B"}, @actor) end,
          fn -> Notify.reset_email_template("test", "en", @actor) end
        ],
        do: assert(change.() == @refused)

    assert DirectoryNginx.content() == before
    Repo.delete_all(NumberRule)
    out = capture_io(fn -> QPBX.Release.first_settings("GB", "Europe/London") end)
    assert out =~ "the directory of the cells sets it"
  end

  test "a company's number format and the cell's other settings stay its own", %{plan: plan} do
    tenant = tenant_fixture(%{plan_id: plan.id})
    own = %Scope{kind: :tenant, tenant_id: tenant.id}
    cell()
    assert {:ok, _} = Core.put_number_rule(own, %{area_code: "4"}, @actor)

    assert {:ok, _} =
             Core.put_tenant_number_rule(@platform, tenant.id, %{country_code: "44"}, @actor)

    assert {:ok, _} = Core.reset_tenant_number_rule(@platform, tenant.id, @actor)
    clock = Core.platform_settings().clock

    assert {:ok, _} =
             Core.update_platform_settings(%{timezone: "Europe/London", clock: clock}, @actor)

    assert {:ok, _} = Billing.put_discount(tenant, "5", @actor)
  end

  test "the API answers 409 and names the directory", c do
    %{token: token, plan: plan, prefix: prefix, special: special} = c
    class = hd(Core.list_destination_classes())
    address = cell()

    for {method, path, body} <- [
          {:post, "/plans", %{name: "New"}},
          {:patch, "/plans/#{plan.id}", %{name: "New"}},
          {:put, "/billing/prices/#{plan.id}", %{monthly: "1"}},
          {:delete, "/billing/prices/#{plan.id}", %{}},
          {:post, "/destination-classes", %{key: "sat", name: "Sat"}},
          {:patch, "/destination-classes/#{class.id}", %{name: "X"}},
          {:delete, "/destination-classes/#{class.id}", %{}},
          {:post, "/number-classes", %{prefix: "+1", class: "local"}},
          {:delete, "/number-classes/#{prefix.id}", %{}},
          {:put, "/special-numbers", %{country_code: "1", numbers: ["911"]}},
          {:delete, "/special-numbers/#{special.id}", %{}},
          {:patch, "/platform-settings", %{date_format: "ymd"}},
          {:patch, "/platform-limits", %{session_hours: 3}},
          {:put, "/email-templates/test/en", %{subject: "S", body: "B"}},
          {:delete, "/email-templates/test/en", %{}}
        ] do
      assert {409, %{"error" => %{"code" => "set_by_directory", "message" => message}}} =
               api(token, method, path, body)

      assert message =~ address
    end

    assert {200, %{"data" => [plan]}} = api(token, :get, "/plans")
    refute is_map_key(plan, "from_directory")
    assert {200, %{"data" => limits}} = api(token, :get, "/platform-limits")
    assert is_map_key(limits, "directory_taken_per_organization")
    refute is_map_key(limits, "directory_names_per_cell")
  end

  @pages [
    {"/platform/plans", ["#new-plan"]},
    {"/platform/numbering",
     ["#rule-form button", "#class-form", "#kind-form", "#special-form", "#edit-kind-local"]},
    {"/platform/limits", ["#limits-form button"]},
    {"/platform/billing", ["#currency-form button"]},
    {"/platform/emails?kind=test&locale=en", ["#template-form button"]}
  ]

  test "the pages stay to be read, say where, and have nothing to save", %{conn: conn, plan: plan} do
    pages = [
      {"/platform/plans/#{plan.id}", ["#plan-form button"]},
      {"/platform/billing/plans/#{plan.id}", ["#price-form button", "#remove-prices"]} | @pages
    ]

    for {path, saves} <- pages do
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#set-by-directory")
      for save <- saves, do: assert({save, has_element?(view, save)} == {save, true})
    end

    address = cell()

    for {path, saves} <- pages do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, ~s|#set-by-directory a[href="#{address}/platform"]|)
      for save <- saves, do: refute(has_element?(view, save))
    end

    {:ok, view, _} = live(conn, "/platform/plans")
    assert render(view) =~ "This cell"
    {:ok, view, _} = live(conn, "/platform/settings")
    assert has_element?(view, "#clock-by-directory a")
    assert has_element?(view, "[name='defaults[clock]'][disabled]")
  end

  @logo <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "rest">>

  # The directory's, with an admin, and the cell's own.
  defp resellers do
    {r, admin} = reseller_admin_fixture(%{name: "Acme", slug: "acme"})
    {:ok, own} = Core.create_reseller(%{name: "Mine", slug: "mine"}, @actor)
    Repo.update!(Ecto.Changeset.change(r, from_directory: true))
    {Core.get_reseller!(r.id), admin, own}
  end

  test "a directory's reseller in the API; the cell's own stays changeable", %{token: token} do
    {r, admin, own} = resellers()
    copy = its_copy(r)
    cell()

    for {method, path, body} <- [
          {:post, "/resellers", %{name: "New", slug: "new"}},
          {:patch, "/resellers/#{r.id}", %{name: "X"}},
          {:post, "/resellers/#{r.id}/suspend", %{}},
          {:post, "/resellers/#{r.id}/resume", %{}},
          {:patch, "/resellers/#{r.id}/brand", %{product_name: "X"}},
          {:delete, "/resellers/#{r.id}/logos/light", %{}},
          {:post, "/resellers/#{r.id}/admins", %{name: "B", email: "b@example.com"}},
          {:delete, "/resellers/#{r.id}", %{}}
        ] do
      assert {409, %{"error" => %{"code" => "set_by_directory"}}} =
               api(token, method, path, body)
    end

    logo =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "image/png")
      |> put("/v1/resellers/#{r.id}/logos/light", @logo)

    assert json_response(logo, 409)["error"]["code"] == "set_by_directory"

    assert {200, %{"data" => shown}} = api(token, :get, "/resellers/#{r.id}")
    assert Enum.filter(Map.keys(shown), &(&1 =~ "directory")) == []
    assert {200, _} = api(token, :patch, "/resellers/#{own.id}", %{max_tenants: 3})
    assert {200, _} = api(token, :post, "/resellers/#{own.id}/suspend")
    assert {204, _} = api(token, :delete, "/resellers/#{r.id}/admins/#{admin.id}")

    assert {422, %{"error" => %{"code" => "directory_account"}}} =
             api(token, :delete, "/resellers/#{r.id}/admins/#{copy.id}")
  end

  test "a directory's API chooses the cells of a reseller; a cell has no such thing", c do
    {r, _, _} = resellers()
    path = "/resellers/#{r.id}/cells"
    assert {200, %{"data" => %{"cells" => []}}} = api(c.token, :get, path)

    assert {200, %{"data" => %{"cells" => ["here"]}}} =
             api(c.token, :put, path, %{cells: ["here", "nobody"]})

    assert {200, %{"data" => %{"cells" => ["here"]}}} = api(c.token, :get, path)

    for bad <- [%{}, %{cells: "here"}, %{cells: [1]}],
        do: assert({400, _} = api(c.token, :put, path, bad))

    read = api_token_fixture(@platform, ~w(read))
    assert {403, _} = api(read, :put, path, %{cells: []})
    assert [%{name: "here"}] = Directory.reseller_cells(r.id)
    cell()
    assert {404, _} = api(c.token, :put, path, %{cells: []})
  end

  defp its_copy(r) do
    Repo.insert!(%Core.ResellerAdmin{
      reseller_id: r.id,
      email: "copy@example.com",
      name: "C",
      locale: "en",
      from_directory: true
    })
  end

  test "an admin the cell itself has of a directory's reseller can be removed on both pages", c do
    {r, admin, _} = resellers()
    copy = its_copy(r)
    {theirs, _} = signed_in(build_conn(), admin)
    [second, third] = for n <- ["b", "c"], do: own_admin(r, "#{n}@example.com")
    cell()

    for {conn, path, gone} <- [
          {c.conn, "/platform/resellers/#{r.id}", second},
          {theirs, "/reseller/admins", third}
        ] do
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#remove-admin-#{copy.id}")
      refute has_element?(view, "#admin-form")
      view |> element("#remove-admin-#{gone.id}") |> render_click()
      refute has_element?(view, "#remove-admin-#{gone.id}")
      refute Core.get_reseller_admin(gone.id)
      render_click(view, "remove_admin", %{"id" => copy.id})
      assert Core.get_reseller_admin(copy.id)
      new = %{"admin" => %{"name" => "N", "email" => "n@example.com"}}
      assert render_click(view, "invite_admin", new) =~ "on their directory"
    end
  end

  defp own_admin(r, email),
    do:
      Repo.insert!(%Core.ResellerAdmin{reseller_id: r.id, email: email, name: "O", locale: "en"})

  test "a directory's reseller on the platform's pages, also ones opened before", %{conn: conn} do
    {r, _, own} = resellers()
    saves = ["#save-reseller", "#suspend-reseller", "#delete-reseller", "#admin-form"]
    {:ok, before, _} = live(conn, "/platform/resellers/#{r.id}")
    for save <- saves, do: assert({save, has_element?(before, save)} == {save, true})
    address = cell()

    {:ok, view, html} = live(conn, "/platform/resellers")
    assert html =~ "This cell"
    refute has_element?(view, "#new-reseller")
    {:ok, view, _} = live(conn, "/platform/resellers/#{r.id}")
    assert has_element?(view, ~s|#set-by-directory a[href="#{address}/platform"]|)
    for save <- saves, do: refute(has_element?(view, save))

    for {event, params} <- [
          {"save", %{"reseller" => %{"name" => "X"}}},
          {"suspend", %{}},
          {"invite_admin", %{"admin" => %{"name" => "B", "email" => "b@example.com"}}},
          {"delete", %{}}
        ],
        do: assert(render_click(before, event, params) =~ "on their directory")

    assert %{name: "Acme", suspended_at: nil} = Core.get_reseller!(r.id)

    {:ok, view, _} = live(conn, "/platform/resellers/#{own.id}")
    refute has_element?(view, "#set-by-directory")
    assert view |> element("#suspend-reseller") |> render_click()
    assert Core.get_reseller!(own.id).suspended_at

    Repo.update!(Ecto.Changeset.change(r, directory_removed_at: DateTime.utc_now(:second)))
    assert conn |> live("/platform/resellers") |> elem(2) =~ "Removed on the directory"
    {:ok, view, _} = live(conn, "/platform/resellers/#{r.id}")
    assert has_element?(view, "#removed-there")
  end

  test "a directory's reseller on its own pages" do
    {r, admin, _} = resellers()
    address = cell()
    # A directory asks for the email only.
    {conn, _} = signed_in(build_conn(), admin)

    # Its setup is on the directory.
    assert {:ok, _, _} = live(conn, "/reseller")
    {:ok, view, _} = live(conn, "/reseller/admins")
    assert has_element?(view, ~s|#set-by-directory a[href="#{address}/reseller"]|)
    refute has_element?(view, "#admin-form")

    for step <- ~w(name logo address email) do
      {:ok, view, _} = live(conn, "/reseller/welcome?step=#{step}")
      assert has_element?(view, "#set-by-directory")
      assert has_element?(view, "fieldset[disabled]")
      refute has_element?(view, "#use-platform")
      refute has_element?(view, "#welcome-finish")
      refute has_element?(view, "#welcome-skip")

      for {event, params} <- [
            {"save", %{"brand" => %{"product_name" => "X"}}},
            {"finish", %{}},
            {"use_platform", %{}}
          ],
          do: assert(render_click(view, event, params) =~ "on their directory")
    end

    assert Core.get_reseller!(r.id) == r
  end

  test "while a copy is refused the pages say why and save, here and in the API", c do
    cell()
    refused = [settings_refused: true, settings_error: "prefixes: +44"]
    Repo.update_all(Directory.Membership, set: refused)

    for {path, saves} <- [{"/platform/settings", ["#save-defaults"]} | @pages] do
      {:ok, view, _} = live(c.conn, path)
      refute has_element?(view, "#set-by-directory")
      assert has_element?(view, "#directory-refused", "prefixes: +44")
      for save <- saves, do: assert(has_element?(view, save))
    end

    {:ok, view, _} = live(c.conn, "/platform/limits")
    view |> form("#limits-form", platform_limits: %{session_hours: "3"}) |> render_submit()
    assert Core.platform_limits().session_hours == 3
    assert {200, _} = api(c.token, :patch, "/plans/#{c.plan.id}", %{name: "New"})

    Repo.update_all(Directory.Membership, set: [settings_refused: false])
    {:ok, view, _} = live(c.conn, "/platform/limits")
    refute has_element?(view, "#directory-refused")
  end

  test "a page opened before the cell joined saves nothing", %{conn: conn, plan: plan} do
    {:ok, limits, _} = live(conn, "/platform/limits")
    {:ok, settings, _} = live(conn, "/platform/settings")
    {:ok, prices, _} = live(conn, "/platform/billing/plans/#{plan.id}")
    before = DirectoryNginx.content()
    cell()
    refused = "set for all cells on their directory"

    assert limits
           |> form("#limits-form", platform_limits: %{session_hours: "3"})
           |> render_submit() =~ refused

    assert settings |> form("#defaults-form", defaults: %{clock: "12"}) |> render_submit() =~
             refused

    assert prices |> form("#price-form", price: %{monthly: "3"}) |> render_submit() =~ refused
    assert DirectoryNginx.content() == before
  end
end
