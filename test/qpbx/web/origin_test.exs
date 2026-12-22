defmodule QPBX.Web.OriginTest do
  @moduledoc "The live socket's origin check: the portal, addresses under the base domain and resellers' own domains; nothing else."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Web.Origin

  test "the portal, the base domain's names and a reseller's own domain" do
    {r, _} = reseller_admin_fixture()

    {:ok, _} =
      Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, {:system, "t"})

    assert Origin.allowed?(URI.parse(Application.fetch_env!(:qpbx, :portal_url)))
    assert Origin.allowed?(URI.parse("https://acme.#{Core.sip_base_domain()}"))
    assert Origin.allowed?(URI.parse("https://portal.acme.example"))
    refute Origin.allowed?(URI.parse("https://evil.example"))
    refute Origin.allowed?(URI.parse("https://#{Core.sip_base_domain()}.evil.example"))
    refute Origin.allowed?(URI.parse("file:///x"))
  end
end
