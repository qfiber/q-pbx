defmodule QPBX.Web.CellPage do
  @moduledoc """
  The pages of a cell that a pass from the directory opens (`QPBX.Web.CellController`), by kind and, for a company or an
  alert, its id. The directory makes the path, and the cell takes no other than these.
  """
  use QPBX.Web, :verified_routes

  @doc "The path of a page for this kind of account (as `QPBX.Core.UserSession` names it): `{:ok, path}`, nil for no page, or `:error`."
  @spec to(String.t(), term(), term()) :: {:ok, String.t() | nil} | :error
  def to(_kind, nil, _id), do: {:ok, nil}

  def to(kind, page, id) when page in ~w(company alert) do
    with {:ok, id} <- Ecto.UUID.cast(id), do: {:ok, one(kind, page, id)}
  end

  def to(kind, page, _id), do: Map.fetch(fixed(kind), page)

  defp one("platform_admin", "company", id), do: ~p"/platform/tenants/#{id}"
  defp one("platform_admin", "alert", id), do: ~p"/platform/alerts/#{id}"
  defp one("reseller_admin", "company", id), do: ~p"/reseller/tenants/#{id}"
  defp one("reseller_admin", "alert", id), do: ~p"/reseller/alerts/#{id}"

  defp fixed("platform_admin"),
    do: %{
      "new_company" => ~p"/platform/tenants/new",
      "calls" => ~p"/platform/calls",
      "alerts" => ~p"/platform/alerts",
      "audit" => ~p"/platform/audit",
      "health" => ~p"/platform/health"
    }

  defp fixed("reseller_admin"),
    do: %{
      "new_company" => ~p"/reseller/tenants/new",
      "calls" => ~p"/reseller/calls",
      "audit" => ~p"/reseller/audit"
    }

  @doc "In the cell: whether what the directory answered is such a path."
  @spec known?(String.t(), term()) :: boolean()
  def known?(kind, path) when is_binary(path) do
    id = path |> String.split("/") |> List.last()

    path in Map.values(fixed(kind)) or
      Enum.any?(~w(company alert), &(to(kind, &1, id) == {:ok, path}))
  end

  def known?(_kind, _path), do: false
end
