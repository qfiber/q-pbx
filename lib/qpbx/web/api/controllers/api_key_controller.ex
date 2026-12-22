defmodule QPBX.Web.Api.ApiKeyController do
  @moduledoc """
  API keys of the key's own scope (tenant, reseller or platform), with the admin scope: listed and revoked.
  Keys are made only in the portal, by a signed-in person who gives a fresh 2FA code.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.ApiKey

  @key Schemas.of(ApiKey, "ApiKey")

  def operation(:index),
    do:
      op("API keys", "List API keys", "admin", :any,
        reseller: true,
        params: Page.params(),
        response: {:list, @key}
      )

  def operation(:delete),
    do:
      op("API keys", "Revoke an API key (it stops at once)", "admin", :any,
        reseller: true,
        response: nil
      )

  def index(conn, params), do: paged(conn, Core.list_api_keys(scope(conn)), params)

  def delete(conn, %{"id" => id}),
    do: reply(conn, Core.revoke_api_key(scope(conn), id, actor(conn)), 204)
end
