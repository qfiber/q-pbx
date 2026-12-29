defmodule QPBX.Web.CellPage do
  @moduledoc """
  The pages of a cell that a pass from the directory opens (`QPBX.Web.CellController`), by kind and, for a company,
  its id. The directory makes the path, and the cell takes no other than these.
  """
  use QPBX.Web, :verified_routes

  @doc "The path of a page for this kind of account (as `QPBX.Core.UserSession` names it): `{:ok, path}`, nil for no page, or `:error`."
  @spec to(String.t(), term(), term()) :: {:ok, String.t() | nil} | :error
  def to(_kind, nil, _id), do: {:ok, nil}

  def to(kind, "company", id) do
    with {:ok, id} <- Ecto.UUID.cast(id), do: {:ok, company(kind, id)}
  end

  def to(kind, page, _id), do: Map.fetch(fixed(kind), page)

  defp company("platform_admin", id), do: ~p"/platform/tenants/#{id}"
  defp company("reseller_admin", id), do: ~p"/reseller/tenants/#{id}"

  defp fixed("platform_admin"),
    do: %{
      "new_company" => ~p"/platform/tenants/new",
      "calls" => ~p"/platform/calls",
      "health" => ~p"/platform/health"
    }

  defp fixed("reseller_admin"),
    do: %{"new_company" => ~p"/reseller/tenants/new", "calls" => ~p"/reseller/calls"}

  @doc "In the cell: whether what the directory answered is such a path."
  @spec known?(String.t(), term()) :: boolean()
  def known?(kind, path) when is_binary(path) do
    path in Map.values(fixed(kind)) or
      to(kind, "company", path |> String.split("/") |> List.last()) == {:ok, path}
  end

  def known?(_kind, _path), do: false
end
