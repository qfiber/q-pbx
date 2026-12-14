defmodule QPBX.Core.NumberLocations do
  @moduledoc """
  The address a carrier keeps for each of a company's numbers (E911, E112; #62): the location
  whose call-back number it is, else the company's default, else none. For the operator to give
  the carrier: the API, the CSV and `location.changed` (its `numbers`: those whose address a
  change moved).
  """
  import Ecto.Query
  alias QPBX.Core.{Did, Location, Scope}
  alias QPBX.Repo

  @typedoc "`source`: `callback` (the location's call-back number), `default`, or nil (none)."
  @type row :: %{
          id: Ecto.UUID.t(),
          number: String.t(),
          tenant_id: Ecto.UUID.t(),
          location: %Location{} | nil,
          source: String.t() | nil
        }

  @doc "Every number assigned to a company (platform), or the company's own, with its address."
  @spec list(Scope.t()) :: [row()]
  def list(%Scope{kind: :platform}), do: rows(from(d in Did, where: not is_nil(d.tenant_id)))

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> rows(from(d in Did, where: d.tenant_id == ^tid)) end)

  @doc "One number's address (`{:error, :not_found}` for no such number of the scope's)."
  @spec get(Scope.t(), Ecto.UUID.t()) :: {:ok, row()} | {:error, :not_found}
  def get(scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> scope |> list() |> Enum.find(&(&1.id == id)) |> found()
      :error -> {:error, :not_found}
    end
  end

  defp found(nil), do: {:error, :not_found}
  defp found(row), do: {:ok, row}

  @doc "Company `tid`'s numbers and what their address is now, to compare (`moved/2`)."
  @spec by_number(Ecto.UUID.t()) :: %{String.t() => {Ecto.UUID.t(), list()} | nil}
  def by_number(tid) do
    for r <- rows(from(d in Did, where: d.tenant_id == ^tid)), into: %{} do
      {r.number, r.location && {r.location.id, address(r.location)}}
    end
  end

  @doc "The numbers whose address differs between two `by_number/1` maps, with their location now."
  @spec moved(map(), map()) :: [%{number: String.t(), location_id: Ecto.UUID.t() | nil}]
  def moved(before, now) do
    for {number, where} <- Enum.sort(now), Map.get(before, number) != where do
      %{number: number, location_id: where && elem(where, 0)}
    end
  end

  defp address(l),
    do: [l.latitude, l.longitude | Enum.map(Location.address_fields(), &Map.get(l, &1))]

  defp rows(dids) do
    dids = Repo.all(from d in dids, order_by: d.number)
    tids = dids |> Enum.map(& &1.tenant_id) |> Enum.uniq()

    locations =
      Repo.all(from l in Location, where: l.tenant_id in ^tids, order_by: [l.name, l.id])

    defaults = for l <- locations, l.is_default, into: %{}, do: {l.tenant_id, l}

    callbacks =
      locations
      |> Enum.reject(&is_nil(&1.callback_number))
      |> Enum.reverse()
      |> Map.new(&{{&1.tenant_id, &1.callback_number}, &1})

    for d <- dids do
      {location, source} =
        case {callbacks[{d.tenant_id, d.number}], defaults[d.tenant_id]} do
          {%Location{} = l, _} -> {l, "callback"}
          {nil, %Location{} = l} -> {l, "default"}
          _ -> {nil, nil}
        end

      %{id: d.id, number: d.number, tenant_id: d.tenant_id, location: location, source: source}
    end
  end
end
