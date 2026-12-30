defmodule QPBX.Web.AlertLiveTest do
  @moduledoc "One alert's page, which the directory opens in the alert's cell (G-7)."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Notify, Repo}
  alias QPBX.Core.Scope
  alias QPBX.Notify.Alerts.Alert
  alias QPBX.Web.CellPage

  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    {r, admin} = reseller_admin_fixture()
    {:ok, _} = Core.finish_reseller_onboarding(r, admin)
    [t, other] = for n <- ~w(Ours Theirs), do: tenant_fixture(%{name: n})
    t |> Ecto.Changeset.change(reseller_id: r.id) |> Repo.update!()
    %{admin: admin, tenant: t, other: other}
  end

  test "an alert has a page of its own, for a reseller's admin too", c do
    raise = fn t, kind ->
      attrs = %{kind: kind, key: kind, tenant_id: t.id, title: "T " <> kind, message: "What"}
      {:ok, a} = Notify.raise_alert(Map.put(attrs, :data, %{}))
      a
    end

    alert = raise.(c.tenant, "trunk_down")

    for {account, kind, base} <- [
          {platform_admin_fixture(), "platform_admin", "/platform"},
          {c.admin, "reseller_admin", "/reseller"}
        ] do
      path = "#{base}/alerts/#{alert.id}"
      assert CellPage.to(kind, "alert", alert.id) == {:ok, path}
      assert CellPage.known?(kind, path)
      refute CellPage.known?(kind, "#{base}/alerts/x")
      {conn, _} = signed_in(build_conn(), account)
      {:ok, view, html} = live(conn, path)
      assert html =~ "T trunk_down" and html =~ "What" and html =~ "Ours"
      view |> element("#acknowledge") |> render_click()
      refute has_element?(view, "#acknowledge")
      {:ok, _} = Notify.resolve_alert(@platform, alert.id, @actor)
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#resolve")
      Repo.update_all(Alert, set: [state: "open"])

      # Nobody else's, no one person's to a reseller, none that is gone.
      hidden =
        if base == "/reseller",
          do: [raise.(c.other, "trunk_down").id, raise.(c.tenant, "voicemail").id],
          else: []

      for id <- [Ecto.UUID.generate(), "x" | hidden],
          do: assert({:error, {:live_redirect, _}} = live(conn, "#{base}/alerts/#{id}"))
    end
  end
end
