defmodule QPBX.Telephony.Recordings.Filters do
  @moduledoc "The recordings list's filters (`QPBX.Telephony.Recordings.list/2`) as a query."
  import Ecto.Query
  alias QPBX.Core

  @directions ~w(inbound outbound internal conference)

  def directions, do: @directions

  @doc "`{:ok, query}` with every filter given, or `{:error, message}`."
  def apply(query, scope, filters) do
    filters
    |> Enum.reject(fn {_, v} -> v in [nil, ""] end)
    |> Enum.reduce_while({:ok, query}, fn {k, v}, {:ok, q} ->
      case filter(q, to_string(k), String.trim(to_string(v)), scope) do
        {:ok, q} -> {:cont, {:ok, q}}
        :skip -> {:cont, {:ok, q}}
        {:error, _} = e -> {:halt, e}
      end
    end)
  end

  defp filter(q, "after", v, scope) do
    with {:ok, at} <- day_start(v, scope), do: {:ok, where(q, [r], r.started_at >= ^at)}
  end

  defp filter(q, "before", v, scope) do
    with {:ok, at} <- day_start(v, scope, 1), do: {:ok, where(q, [r], r.started_at < ^at)}
  end

  defp filter(q, "direction", v, _scope) when v in @directions,
    do: {:ok, where(q, [r], r.direction == ^v)}

  defp filter(_q, "direction", _v, _scope),
    do: {:error, "direction must be inbound, outbound, internal or conference"}

  defp filter(q, "extension", v, scope) do
    case Enum.find(Core.list_extensions(scope), &(&1.number == v)) do
      nil -> {:error, "extension #{v} is not one of this company's"}
      ext -> {:ok, where(q, [r], ^ext.id in r.extension_ids)}
    end
  end

  defp filter(q, "number", v, scope) do
    case patterns(v, scope) do
      [] ->
        {:error, "number must have digits"}

      pats ->
        cond_ =
          Enum.reduce(pats, dynamic(false), fn p, acc ->
            dynamic([r], ^acc or like(r.from, ^p) or like(r.to, ^p))
          end)

        {:ok, where(q, ^cond_)}
    end
  end

  # Other parameters (a page cursor, a limit) are not filters.
  defp filter(_q, _k, _v, _scope), do: :skip

  # The digits as typed, and the number as the tenant dials it made E.164 (a national number
  # finds its stored +country form).
  defp patterns(v, scope) do
    digits = String.replace(v, ~r/[^\d+]/, "")

    e164 =
      case Core.Numbers.to_e164(digits, Core.number_rule(scope)) do
        {:ok, e} -> [e]
        _ -> []
      end

    [digits | e164]
    |> Enum.reject(&(&1 in ["", "+"]))
    |> Enum.uniq()
    |> Enum.map(&("%" <> &1 <> "%"))
  end

  defp day_start(v, scope, plus \\ 0) do
    tz = Core.my_tenant(scope).timezone

    with {:ok, d} <- Date.from_iso8601(v),
         {:ok, at} <- DateTime.new(Date.add(d, plus), ~T[00:00:00], tz) do
      {:ok, DateTime.shift_zone!(at, "Etc/UTC")}
    else
      {:gap, _, after_gap} -> {:ok, DateTime.shift_zone!(after_gap, "Etc/UTC")}
      {:ambiguous, first, _} -> {:ok, DateTime.shift_zone!(first, "Etc/UTC")}
      _ -> {:error, "dates are YYYY-MM-DD"}
    end
  end
end
