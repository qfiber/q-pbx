defmodule QPBX.Core.BrandTest do
  @moduledoc "A reseller's brand (the onboarding wizard): checks, the platform's when empty, logos, addresses, the mail its companies' emails use."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AuditLog
  alias QPBX.Notify
  alias QPBX.Notify.{Mail, SetupLinkEmail}

  @actor {:system, "test"}
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "rest">>

  test "the authenticator app, a passkey and a test notification name the brand" do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    {:ok, r} = Core.update_reseller_brand(r, %{product_name: "Acme: Voice"}, @actor)

    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    user = user_fixture(t)

    for account <- [user, Repo.reload!(admin)] do
      assert %{host: "totp", path: "/Acme%20%20Voice:" <> _, query: q} =
               URI.parse(Core.totp_uri(account, "secret"))

      assert URI.decode_query(q)["issuer"] == "Acme  Voice"
      assert {_, %{rp: %{name: "Acme: Voice"}}} = Core.passkey_registration(account)
    end

    {:ok, _} = Notify.send_test_notification(Core.scope_for(user), "operations", user)
    assert [%{alert: %{message: message}}] = Notify.list_notifications(user)
    assert message =~ "from Acme: Voice,"

    assert Core.totp_uri(platform_admin_fixture(), "secret") =~ "issuer=Q-PBX"
  end

  test "brand fields: checked, audited without the password, emptied back to the platform's" do
    {r, _} = reseller_admin_fixture(%{slug: "acme-tel"})
    base = Core.sip_base_domain()

    assert {:error, cs} =
             Core.update_reseller_brand(
               r,
               %{
                 support_url: "http://x.example",
                 portal_domain: "pbx.#{base}",
                 smtp_host: "mail.example.com"
               },
               @actor
             )

    assert errors_on(cs).support_url == ["must start with https://"]
    assert [_] = errors_on(cs).portal_domain
    assert errors_on(cs).mail_from == ["can't be blank"]
    assert {:error, cs} = Core.update_reseller_brand(r, %{portal_domain: "not a domain"}, @actor)
    assert errors_on(cs).portal_domain == ["is not a domain name"]

    {:ok, r} =
      Core.update_reseller_brand(
        r,
        %{
          product_name: "Acme Voice",
          portal_domain: "Portal.Acme.Example.",
          smtp_host: "mail.acme.example",
          smtp_password: "s3cret",
          mail_from: "noreply@acme.example"
        },
        @actor
      )

    assert r.portal_domain == "portal.acme.example"
    assert Core.brand(r).name == "Acme Voice"
    audit = Repo.get_by!(AuditLog, action: "reseller.brand")
    refute Map.has_key?(audit.changes, "smtp_password")
    assert "acme-tel.#{base}" in Core.certificate_domains()
    assert "portal.acme.example" in Core.certificate_domains()

    other = reseller_admin_fixture() |> elem(0)

    assert {:error, cs} =
             Core.update_reseller_brand(other, %{portal_domain: "portal.acme.example"}, @actor)

    assert errors_on(cs).portal_domain == ["is in use"]

    # An empty password keeps the saved one.
    {:ok, r} = Core.update_reseller_brand(r, %{"smtp_password" => ""}, @actor)
    assert r.smtp_password == "s3cret"

    {:ok, r} = Core.update_reseller_brand(r, %{product_name: nil, portal_domain: nil}, @actor)
    assert Core.brand(r).name == "Q-PBX"
    refute "portal.acme.example" in Core.certificate_domains()
  end

  test "logos: PNG or WebP up to 512 KB, never SVG" do
    assert Core.check_logo(@png) == {:ok, "image/png"}
    assert Core.check_logo("RIFF" <> <<0, 0, 0, 0>> <> "WEBPVP8 ") == {:ok, "image/webp"}
    assert Core.check_logo("<svg onload=alert(1)>") == {:error, :not_an_image}
    assert Core.check_logo(@png <> :binary.copy("x", 512 * 1024)) == {:error, :too_large}
  end

  test "a reseller's company: its emails through the reseller's server, or the platform's with its name" do
    plan = plan_fixture()
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    t = tenant_fixture(%{plan_id: plan.id})
    {:ok, _} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    {:ok, r} = Core.update_reseller_brand(r, %{product_name: "Acme Voice"}, @actor)

    assert Core.reseller_mail(t.id) == nil
    assert {"Acme Voice", _} = Mail.sender(t.id)

    {:ok, _} =
      Core.update_reseller_brand(
        r,
        %{smtp_host: "mail.acme.example", mail_from: "noreply@acme.example"},
        @actor
      )

    assert %{smtp_host: "mail.acme.example"} = Core.reseller_mail(t.id)
    assert Mail.sender(t.id) == {"Acme Voice", "noreply@acme.example"}
    # The platform's own companies are untouched.
    assert {"Q-PBX", _} = Mail.sender(tenant_fixture().id)
  end

  test "a company's own brand needs the plan's feature, and wins over its reseller's field by field" do
    plan = plan_fixture()
    {r, _} = reseller_admin_fixture(%{slug: "acme-tel", plan_ids: [plan.id]})

    {:ok, r} =
      Core.update_reseller_brand(
        r,
        %{
          product_name: "Acme Voice",
          support_email: "help@acme.example",
          portal_domain: "p.acme.example"
        },
        @actor
      )

    {:ok, r} = Notify.put_brand_logo(r, "light", @png, @actor)

    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    assert %{name: "Acme Voice", own?: true, light: %{owner: owner}, dark: %{theme: "light"}} =
             Core.brand(t.id)

    assert owner == r.id

    for host <- ["P.acme.example", Core.reseller_default_address(r), t.sip_domain],
        do: assert(Core.brand_of_host(host).name == "Acme Voice")

    assert Core.brand_of_host("elsewhere.example") == Core.brand(nil)

    assert Core.update_tenant_brand(t, %{product_name: "Dental"}, @actor) ==
             {:error, :not_in_plan}

    assert Notify.put_brand_logo(t, "dark", @png, @actor) == {:error, :not_in_plan}
    {:ok, _} = Core.update_plan(plan, %{features: %{"branding" => true}}, @actor)
    t = Core.get_tenant(t.id)
    {:ok, t} = Core.update_tenant_brand(t, %{product_name: "Dental"}, @actor)

    assert %{name: "Dental", support_email: "help@acme.example", light: %{owner: ^owner}} =
             Core.brand(t.id)

    {:ok, t} = Notify.put_brand_logo(t, "dark", @png, @actor)
    assert Core.brand(t.id).light.owner == t.id

    # Its plan without the feature again: the reseller's, its logo no longer served.
    {:ok, _} = Core.update_plan(Core.get_plan!(plan.id), %{features: %{}}, @actor)
    assert Core.brand(t.id).name == "Acme Voice"
    assert Core.brand_owner(t.id) == nil
  end

  test "a company's emails carry its brand" do
    plan = plan_fixture()
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})

    {:ok, r} =
      Core.update_reseller_brand(
        r,
        %{product_name: "Acme Voice", support_email: "help@acme.example"},
        @actor
      )

    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    # Without a logo its name stands there, not ours.
    email = SetupLinkEmail.build("a@x.test", "Dana", "en", "https://p.test/s", t.id)
    assert email.html_body =~ ">Acme Voice</span>" and email.attachments == []
    refute email.html_body =~ "<img"

    {:ok, _} = Notify.put_brand_logo(r, "dark", @png, @actor)

    email = SetupLinkEmail.build("a@x.test", "Dana", "en", "https://p.test/s", t.id)
    assert email.subject == "Set up your Acme Voice account"
    assert email.html_body =~ "help@acme.example" and email.html_body =~ ~s(alt="Acme Voice")
    refute email.html_body =~ "Q-PBX"
    assert [%{data: @png}] = email.attachments
  end
end
