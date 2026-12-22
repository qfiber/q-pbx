defmodule QPBX.Core.AddressesTest do
  @moduledoc "Companies' and resellers' own domains: who may have one, whose address a host is, Kamailio's view of it, the links and certificates."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Passkeys

  @actor {:system, "test"}

  defp set(t, d), do: Core.update_tenant_domain(t, %{custom_domain: d}, @actor)

  test "a company's own domain: cleaned, one owner, never the platform's; audited and announced" do
    QPBX.Events.subscribe(QPBX.Events.TenantsChanged)
    t = tenant_fixture()
    {:ok, t} = set(t, " PBX.Dental.example. ")
    assert t.custom_domain == "pbx.dental.example"
    id = t.id
    assert_receive {:event, %QPBX.Events.TenantsChanged{tenant_id: ^id}}
    assert Enum.any?(Core.list_audit_logs(tenant_id: id), &(&1.action == "tenant.domain"))

    {r, _} = reseller_admin_fixture()
    other = tenant_fixture()

    assert {:error, cs} = Core.update_reseller_brand(r, %{portal_domain: t.custom_domain}, @actor)
    assert errors_on(cs).portal_domain == ["is in use"]
    {:ok, _} = Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, @actor)

    for {d, why} <- [
          {"pbx.dental.example", "is in use"},
          {"portal.acme.example", "is in use"},
          {URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host, "is in use"},
          {"x." <> Core.sip_base_domain(), "is under the platform's own domain"},
          {"not a domain", "is not a domain name"}
        ] do
      assert {:error, cs} = set(other, d)
      assert hd(errors_on(cs).custom_domain) =~ why
    end

    assert {:ok, %{custom_domain: nil}} = set(t, "")
    assert {:ok, _} = set(other, "pbx.dental.example")
  end

  test "whose address a host is, and what Kamailio reads" do
    {:ok, t} = set(tenant_fixture(), "pbx.dental.example")
    {r, _} = reseller_admin_fixture()

    for host <- [t.sip_domain, "PBX.dental.example"],
        do: assert(Core.address_owner(host).id == t.id)

    assert Core.address_owner(Core.reseller_default_address(r)).id == r.id
    assert Core.address_owner("elsewhere.example") == nil
    assert Core.tenant_id_for_domain("pbx.dental.example") == t.id
    assert Core.custom_domain?("pbx.dental.example") and not Core.custom_domain?(t.sip_domain)

    assert [t.sip_domain, "pbx.dental.example", Core.reseller_default_address(r)] --
             Core.certificate_domains() == []

    # A browser takes no passkey of the base domain on a domain outside it.
    assert Passkeys.origin_ok?("https://" <> Core.reseller_default_address(r), "q-pbx.org")
    refute Passkeys.origin_ok?("https://pbx.dental.example", "q-pbx.org")

    %{rows: rows} = Repo.query!("SELECT key_name, key_value FROM kamailio.domains")

    assert [
             [t.sip_domain, t.id],
             ["pbx.dental.example", t.id],
             ["alias:pbx.dental.example", t.sip_domain]
           ] -- rows == []
  end

  test "links use an own domain once it has its certificate: the company's, else its reseller's" do
    dir = Path.join(System.tmp_dir!(), "qpbx-addresses-" <> Ecto.UUID.generate())
    old = Application.get_env(:qpbx, QPBX.Web.Health)

    on_exit(fn ->
      Application.put_env(:qpbx, QPBX.Web.Health, old)
      File.rm_rf!(dir)
    end)

    config = Keyword.put(old || [], :certificate, tenants_dir: dir)
    Application.put_env(:qpbx, QPBX.Web.Health, config)

    issue = fn d ->
      File.mkdir_p!(Path.join(dir, d))
      File.write!(Path.join([dir, d, "fullchain.pem"]), "x")
    end

    platform = Application.fetch_env!(:qpbx, :portal_url)
    {r, admin} = reseller_admin_fixture()
    {:ok, r} = Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, @actor)
    t = tenant_fixture()
    {:ok, _} = Core.update_reseller(r, %{plan_ids: [t.plan_id]}, @actor)
    {:ok, t} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    {:ok, t} = set(t, "pbx.dental.example")
    user = user_fixture(t)

    assert Core.portal_url(user) == platform
    issue.("portal.acme.example")
    assert Core.portal_url(user) == "https://portal.acme.example"
    admin = Core.get_reseller_admin(admin.id)
    assert Core.portal_url(admin) == "https://portal.acme.example"
    issue.("pbx.dental.example")
    assert QPBX.Web.setup_url(user, "tok") == "https://pbx.dental.example/setup/tok"
    assert Core.portal_url(t.id) == "https://pbx.dental.example"
    assert Core.portal_url(nil) == platform
  end
end
