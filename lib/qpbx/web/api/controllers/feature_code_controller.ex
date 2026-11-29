defmodule QPBX.Web.Api.FeatureCodeController do
  @moduledoc "Feature codes (tenant keys): what phones dial for each feature."
  use QPBX.Web, :api_controller
  alias QPBX.Core

  @codes %{
    "x-name": "FeatureCodes",
    type: "object",
    description: "feature name => code",
    additionalProperties: %{type: "string"},
    example: Core.feature_code_defaults()
  }

  def operation(:show),
    do: op("Feature codes", "The tenant's feature codes", "read", :tenant, response: @codes)

  def operation(:update),
    do:
      op(
        "Feature codes",
        "Change codes (an empty one goes back to the default)",
        "admin",
        :tenant,
        body: @codes,
        response: @codes
      )

  def show(conn, _), do: data(conn, Core.feature_codes(scope(conn)))

  def update(conn, params) do
    case Core.save_feature_codes(
           scope(conn),
           Map.take(params, Core.feature_code_names()),
           conn.assigns.api_key
         ) do
      {:ok, codes} ->
        data(conn, codes)

      {:error, errors} ->
        reply(conn, {:error, {:bad_request, Enum.map_join(errors, "; ", &problem/1)}})
    end
  end

  defp scope(conn), do: conn.assigns.current_scope

  defp problem({name, {msg, opts}}),
    do:
      "#{name} " <>
        Enum.reduce(opts, msg, fn {k, v}, m -> String.replace(m, "%{#{k}}", to_string(v)) end)
end
