defmodule QPBX.Web.Api.AdminController do
  @moduledoc """
  Platform admins (platform keys with the admin scope): listed, sent a setup link, signed out.
  Adding one or clearing their 2FA is done in the portal by a signed-in admin.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.PlatformAdmin

  @admin Schemas.of(PlatformAdmin, "PlatformAdmin")

  def operation(:index),
    do:
      op("Platform admins", "List platform admins", "admin", :platform,
        params: Page.params(),
        response: {:list, @admin}
      )

  def operation(:setup_link),
    do: op("Platform admins", "Email a new setup link", "admin", :platform, response: nil)

  def operation(:sign_out),
    do:
      op("Platform admins", "End every session of a platform admin", "admin", :platform,
        response: nil
      )

  def index(conn, params), do: paged(conn, Core.list_platform_admins(), params)

  def setup_link(conn, %{"id" => id}), do: with_admin(id, &reply(conn, send_link(conn, &1), 204))

  def sign_out(conn, %{"id" => id}),
    do: with_admin(id, &reply(conn, Core.revoke_sessions(&1, actor(conn)), 204))

  defp with_admin(id, fun) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> if a = Core.get_platform_admin(id), do: fun.(a), else: {:error, :not_found}
      :error -> {:error, :not_found}
    end
  end

  # Emailed only: returning it would hand the account to whoever holds the key.
  defp send_link(conn, account) do
    with {:ok, token} <- Core.issue_setup_link(account, actor(conn)),
         do: {:ok, QPBX.Web.send_setup_link(account, token)}
  end
end
