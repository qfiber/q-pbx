defmodule QPBX.Web.Api.DomainController do
  @moduledoc "A company's own domain (tenant keys, `QPBX.Core.Addresses`) and where it points now."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Web.DomainCheck

  @tag "Brand"
  @domain %{type: ["string", "null"]}
  @out %{
    "x-name": "Domain",
    type: "object",
    properties: %{
      default_address: %{type: "string", description: "Always works; the CNAME's target"},
      custom_domain: @domain,
      state: %{
        type: ["string", "null"],
        enum: ["none", "elsewhere", "here", "issued", nil],
        description:
          "Its DNS: no record, pointing elsewhere, pointing here, or here with its certificate issued"
      }
    }
  }

  def operation(:show),
    do: op(@tag, "The company's default address and own domain", "read", :tenant, response: @out)

  def operation(:update),
    do:
      op(
        @tag,
        "Set the company's own domain (null: none); point it with a CNAME at default_address",
        "write",
        :tenant,
        body: %{
          "x-name": "DomainInput",
          type: "object",
          required: ["custom_domain"],
          properties: %{custom_domain: @domain}
        },
        response: @out
      )

  def show(conn, _), do: data(conn, view(Core.my_tenant(scope(conn))))

  def update(conn, params) do
    with {:ok, t} <-
           Core.update_tenant_domain(Core.my_tenant(scope(conn)), params, actor(conn)),
         do: data(conn, view(t))
  end

  defp view(t),
    do: %{default_address: t.sip_domain, custom_domain: t.custom_domain, state: state(t)}

  defp state(%{custom_domain: nil}), do: nil

  defp state(%{custom_domain: d}) do
    case DomainCheck.state(d) do
      {:elsewhere, _} -> :elsewhere
      state -> state
    end
  end
end
