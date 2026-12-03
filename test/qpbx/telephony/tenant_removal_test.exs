defmodule QPBX.Telephony.TenantRemovalTest do
  @moduledoc "Deleting a tenant: its rows and stored files go, its numbers return to the platform; the API and the page ask for its slug."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import Ecto.Query, only: [from: 2]
  alias QPBX.{Core, Repo, Storage, Telephony}
  alias QPBX.Migration.FreePBXSample

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97231234567", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, e} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)
    {:ok, _, _} = Core.add_device(scope, e, %{label: "", kind: "softphone"}, @actor)
    {:ok, prompt} = Telephony.upload_prompt(scope, "Welcome", FreePBXSample.wav(), @actor)
    {:ok, fax_key} = Storage.put("faxes", "%PDF-1.4 a fax")

    Core.with_tenant(t.id, fn ->
      Repo.insert!(%QPBX.Fax.Record{
        tenant_id: t.id,
        status: "received",
        storage_key: fax_key,
        received_at: DateTime.utc_now(:second)
      })
    end)

    %{t: t, did: did, prompt: prompt, fax_key: fax_key}
  end

  test "the tenant, its rows and files go; its number stays, unassigned; audited", ctx do
    %{t: t, did: did, prompt: prompt, fax_key: fax_key} = ctx
    QPBX.Events.subscribe(QPBX.Events.TenantsChanged)

    assert {:ok, _, %{files: 2}} = Telephony.delete_tenant(t, @actor)
    assert Core.get_tenant(t.id) == nil
    assert {:error, _} = Storage.get(prompt.file_key)
    assert {:error, _} = Storage.get(fax_key)
    assert %{tenant_id: nil} = Repo.get!(Core.Did, did.id)
    assert Repo.all(Core.SipCredential) == []
    %{rows: rows} = Repo.query!("SELECT key_name FROM kamailio.domains")
    refute [t.sip_domain] in rows
    assert_receive {:event, %QPBX.Events.TenantsChanged{tenant_id: id}} when id == t.id

    assert [%{action: "tenant.delete", tenant_id: nil, changes: %{"slug" => slug}}] =
             Repo.all(from a in Core.AuditLog, where: a.action == "tenant.delete")

    assert slug == t.slug
  end

  test "the API deletes only with the slug as confirm", %{conn: conn, t: t} do
    {:ok, _, key} =
      Core.create_api_key(
        %Core.Scope{kind: :platform},
        %{name: "p", scopes: ~w(read write admin)},
        @actor
      )

    call = fn q ->
      conn
      |> put_req_header("authorization", "Bearer " <> key)
      |> put_req_header("accept", "application/json")
      |> delete("/v1/tenants/#{t.id}" <> q)
    end

    assert call.("?confirm=wrong") |> json_response(400)
    assert Core.get_tenant(t.id)
    assert call.("?confirm=#{t.slug}") |> response(204)
    assert Core.get_tenant(t.id) == nil
  end

  test "the page deletes only with the slug typed", %{conn: conn, t: t} do
    admin = platform_admin_fixture()
    secret = Core.new_totp_secret()
    {:ok, admin} = Core.enable_totp(admin, secret, totp_code(secret, -1))
    Repo.update!(Ecto.Changeset.change(admin, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/platform/login", login: %{email: admin.email, password: password()})
    conn = conn |> recycle() |> post(~p"/2fa", totp: %{code: totp_code(secret)}) |> recycle()

    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}")
    html = view |> form("#tenant-delete-form", delete: %{confirm: "nope"}) |> render_submit()
    assert html =~ "exactly to delete"
    assert Core.get_tenant(t.id)

    view |> form("#tenant-delete-form", delete: %{confirm: t.slug}) |> render_submit()
    assert_redirect(view, ~p"/platform/tenants")
    assert Core.get_tenant(t.id) == nil
  end
end
