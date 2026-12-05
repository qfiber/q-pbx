defmodule QPBX.Web.Api.SpecController do
  @moduledoc """
  `GET /v1/openapi.json` (the OpenAPI document) and `GET /v1/docs` (the explorer: a page of
  this app with its own script, so the portal's CSP holds). Both are public: the document
  describes the software, not any tenant's data. `?for=tenant` or `?for=platform` keeps only
  the operations that kind of key may call (the portal links companies to the tenant one).
  """
  use QPBX.Web, :controller

  def show(conn, params), do: json(conn, QPBX.Web.Api.Spec.document(audience(params)))

  # `?for=tenant` or `?for=platform`: only what that kind of key may call.
  def docs(conn, params) do
    conn
    |> assign(:page_title, gettext("API explorer"))
    |> assign(:for, audience(params))
    |> render(:docs, layout: false)
  end

  defp audience(%{"for" => "tenant"}), do: :tenant
  defp audience(%{"for" => "platform"}), do: :platform
  defp audience(_), do: nil
end
