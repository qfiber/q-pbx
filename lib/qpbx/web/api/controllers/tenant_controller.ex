defmodule QPBX.Web.Api.TenantController do
  @moduledoc "Tenants and their users, as on the platform's and a reseller's organization pages: a platform key all, a reseller's its own within its plans and limits."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.{Tenant, User}
  alias QPBX.Web.Api.Error

  @tenant Schemas.of(Tenant, "Organization")
  @user Schemas.of(User, "User")
  @admin %{
    type: "object",
    required: ["name", "email"],
    properties: %{name: %{type: "string"}, email: %{type: "string"}}
  }

  def operation(:index),
    do:
      op("Organizations", "List tenants", "read", :platform,
        reseller: true,
        params: Page.params(),
        response: {:list, @tenant}
      )

  def operation(:show),
    do: op("Organizations", "Get a tenant", "read", :platform, reseller: true, response: @tenant)

  def operation(:create),
    do:
      op(
        "Organizations",
        "Create a tenant with its first tenant admin (emailed a setup link). Refused on a directory (422): a company is made in one of its cells",
        "write",
        :platform,
        reseller: true,
        body:
          Schemas.input(
            Tenant,
            "TenantInput",
            ~w(name slug timezone locale voice_language date_format clock plan_id admin),
            %{
              admin: @admin
            }
          ),
        status: 201,
        response: @tenant
      )

  def operation(:update),
    do:
      op(
        "Organizations",
        "Change a tenant (name, plan, reseller_id: its reseller or null for the platform's own, time zone, language, voice language, limit overrides)",
        "write",
        :platform,
        reseller: true,
        body: Schemas.input(Tenant, "TenantChange"),
        response: @tenant
      )

  def operation(:delete),
    do:
      op(
        "Organizations",
        "Delete a tenant with everything of it (users, extensions, recordings, voicemail, faxes); its numbers become unassigned. Cannot be undone.",
        "admin",
        :platform,
        reseller: true,
        params: [query("confirm", "The tenant's slug, to confirm", %{type: "string"})],
        response: nil
      )

  def operation(:suspend),
    do:
      op(
        "Organizations",
        "Suspend an organization: no sign-in, no API keys, no calls but emergency ones",
        "write",
        :platform,
        reseller: true,
        response: @tenant
      )

  def operation(:resume),
    do:
      op(
        "Organizations",
        "Lift an organization's suspension (one under a suspended reseller stays suspended)",
        "write",
        :platform,
        reseller: true,
        response: @tenant
      )

  def operation(:users),
    do:
      op("Organizations", "A tenant's users", "admin", :platform,
        reseller: true,
        params: Page.params(),
        response: {:list, @user}
      )

  def operation(:setup_link),
    do:
      op("Organizations", "Email a tenant user a new setup link", "admin", :platform,
        reseller: true,
        response: nil
      )

  def operation(:sign_out),
    do:
      op("Organizations", "End every session of a tenant user", "admin", :platform,
        reseller: true,
        response: nil
      )

  def index(conn, params), do: paged(conn, tenants(scope(conn)), params)

  defp tenants(%{kind: :reseller} = scope), do: Core.list_reseller_tenants(scope)
  defp tenants(%{kind: :platform}), do: Core.list_tenants()

  defp tenant!(conn, id) do
    case scope(conn) do
      %{kind: :reseller} = scope -> Core.get_reseller_tenant!(scope, id)
      %{kind: :platform} -> Core.get_tenant!(id)
    end
  end

  def show(conn, %{"id" => id}), do: data(conn, tenant!(conn, id))

  def create(conn, params) do
    admin =
      Map.merge(Map.take(params["admin"] || %{}, ~w(name email)), %{"locale" => params["locale"]})

    attrs =
      Map.take(
        params,
        ~w(name slug custom_domain timezone locale voice_language date_format clock plan_id)
      )

    case create_with_admin(scope(conn), attrs, admin, actor(conn)) do
      {:ok, %{tenant: tenant, admin: user}} ->
        {:ok, _job} =
          QPBX.Notify.deliver_setup_link(user, QPBX.Web.setup_url(user, Core.setup_token(user)))

        data(conn, tenant, 201)

      # The admin's field errors under "admin", as the request nests them.
      {:error, :admin, cs} ->
        Error.send(conn, 422, "invalid", "The request has invalid fields.", %{
          admin: Error.changeset_details(cs)
        })

      {:error, _, cs} ->
        {:error, cs}
    end
  end

  defp create_with_admin(%{kind: :reseller} = scope, attrs, admin, actor),
    do: Core.create_reseller_tenant(scope, attrs, admin, actor)

  defp create_with_admin(%{kind: :platform}, attrs, admin, actor),
    do: Core.create_tenant_with_admin(attrs, admin, actor)

  def update(conn, %{"id" => id} = params),
    do:
      reply(
        conn,
        change(scope(conn), tenant!(conn, id), Map.drop(params, ["id", "slug"]), actor(conn))
      )

  defp change(%{kind: :reseller} = scope, t, params, actor),
    do: Core.update_reseller_tenant(scope, t.id, params, actor)

  defp change(%{kind: :platform}, t, params, actor), do: Core.update_tenant(t, params, actor)

  def delete(conn, %{"id" => id} = params) do
    tenant = tenant!(conn, id)

    if params["confirm"] == tenant.slug,
      do: reply(conn, QPBX.Telephony.delete_tenant(tenant, actor(conn)), 204),
      else: {:error, {:bad_request, "Set confirm to the tenant's slug to delete it."}}
  end

  def suspend(conn, %{"id" => id}),
    do: reply(conn, Core.suspend(tenant!(conn, id), actor(conn)))

  def resume(conn, %{"id" => id}), do: reply(conn, Core.resume(tenant!(conn, id), actor(conn)))

  def users(conn, %{"tenant_id" => id} = params),
    do: paged(conn, Core.list_users(%Core.Scope{kind: :platform}, tenant!(conn, id)), params)

  def setup_link(conn, params), do: with_user(conn, params, &send_link(conn, &1))

  def sign_out(conn, params),
    do: with_user(conn, params, &Core.revoke_sessions(&1, actor(conn)))

  defp with_user(conn, %{"tenant_id" => tid, "id" => id}, fun) do
    case Enum.find(
           Core.list_users(%Core.Scope{kind: :platform}, tenant!(conn, tid)),
           &(&1.id == id)
         ) do
      nil -> {:error, :not_found}
      user -> reply(conn, fun.(user), 204)
    end
  end

  # The link goes by email only: returning it would hand the account to whoever holds the key.
  defp send_link(conn, account) do
    {:ok, token} = Core.issue_setup_link(account, actor(conn))
    {:ok, QPBX.Web.send_setup_link(account, token)}
  end
end
