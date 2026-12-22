defmodule QPBX.Web.Api.Authorize do
  @moduledoc """
  Controller plug: lets a request through only when the key may use the action. Each API
  controller describes its actions in `operation/1` (`QPBX.Web.Api.Spec` builds the OpenAPI
  document from the same descriptions), so the documented scope is the enforced one.
  """
  @behaviour Plug
  alias QPBX.Core.ApiKey
  alias QPBX.Web.Api.Error

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    op =
      Phoenix.Controller.controller_module(conn).operation(Phoenix.Controller.action_name(conn))

    key = conn.assigns.api_key

    cond do
      not audience?(op, key) ->
        Error.send(conn, 403, "wrong_key_kind", audience_message(op.audience, key))

      not ApiKey.allows?(key, op.scope) ->
        Error.send(conn, 403, "missing_scope", "This API key lacks the \"#{op.scope}\" scope.", %{
          required_scope: op.scope
        })

      true ->
        conn
    end
  end

  # A reseller's key without a company: only what is opened to it (`reseller: true`), so an
  # endpoint nobody thought of stays closed.
  defp audience?(op, %{tenant_id: nil, reseller_id: id}) when is_binary(id),
    do: Map.get(op, :reseller, false)

  defp audience?(%{audience: :any}, _), do: true
  defp audience?(%{audience: :tenant}, key), do: not is_nil(key.tenant_id)
  defp audience?(%{audience: :platform}, key), do: is_nil(key.tenant_id)

  defp audience_message(audience, %{tenant_id: nil, reseller_id: id})
       when is_binary(id) and audience != :platform,
       do: "Name one of the reseller's organizations (its id) in the X-Tenant header."

  defp audience_message(:tenant, _), do: "This endpoint needs a tenant's API key."
  defp audience_message(_, _), do: "This endpoint needs a platform API key."
end
