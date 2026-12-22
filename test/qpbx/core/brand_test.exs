defmodule QPBX.Core.BrandTest do
  @moduledoc "A reseller's brand (the onboarding wizard): checks, the platform's when empty, logos, addresses, the mail its companies' emails use."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AuditLog
  alias QPBX.Notify.Mail

  @actor {:system, "test"}
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "rest">>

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
    assert Core.brand_name(r) == "Acme Voice"
    audit = Repo.get_by!(AuditLog, action: "reseller.brand")
    refute Map.has_key?(audit.changes, "smtp_password")
    assert "acme-tel.#{base}" in Core.reseller_addresses()
    assert "portal.acme.example" in Core.reseller_addresses()

    other = reseller_admin_fixture() |> elem(0)

    assert {:error, cs} =
             Core.update_reseller_brand(other, %{portal_domain: "portal.acme.example"}, @actor)

    assert errors_on(cs).portal_domain == ["is in use"]

    # An empty password keeps the saved one.
    {:ok, r} = Core.update_reseller_brand(r, %{"smtp_password" => ""}, @actor)
    assert r.smtp_password == "s3cret"

    {:ok, r} = Core.update_reseller_brand(r, %{product_name: nil, portal_domain: nil}, @actor)
    assert Core.brand_name(r) == "Q-PBX"
    refute "portal.acme.example" in Core.reseller_addresses()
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
end
