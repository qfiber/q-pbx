defmodule QPBX.Telephony.ReportRange do
  @moduledoc "The days a report covers (`from` and `to`, inclusive, in the tenant's time zone)."
  alias QPBX.Core.LocalDay

  @days 7
  @max_days 366

  @type t :: %{from: Date.t(), to: Date.t(), start: DateTime.t(), stop: DateTime.t()}

  @doc """
  From a report's filters: the last #{@days} days by default, #{@max_days} at most. `start` and
  `stop` are the instants it begins and ends (the end not included).
  """
  @spec parse(map, String.t()) :: {:ok, t} | {:error, String.t()}
  def parse(filters, tz) do
    with {:ok, to} <- day(filters["to"], today(tz)),
         {:ok, from} <- day(filters["from"], Date.add(to, 1 - @days)) do
      cond do
        Date.after?(from, to) ->
          {:error, "from is after to"}

        Date.diff(to, from) >= @max_days ->
          {:error, "at most #{@max_days} days"}

        true ->
          stop = LocalDay.start(Date.add(to, 1), tz)
          {:ok, %{from: from, to: to, start: LocalDay.start(from, tz), stop: stop}}
      end
    end
  end

  defp day(empty, default) when empty in [nil, ""], do: {:ok, default}

  defp day(text, _default) when is_binary(text) do
    with {:error, _} <- Date.from_iso8601(text), do: {:error, "dates are YYYY-MM-DD"}
  end

  defp day(_, _default), do: {:error, "dates are YYYY-MM-DD"}

  defp today(tz) do
    case DateTime.now(tz) do
      {:ok, now} -> DateTime.to_date(now)
      _ -> Date.utc_today()
    end
  end

  @doc """
  A row for every day of `range` (`:day`) or hour (`:hour`), also one without calls: `counts` are
  `%{day, hour, outcome, calls}`, `outcomes` the columns.
  """
  @spec by([map], :day | :hour, t, [atom]) :: [map]
  def by(counts, key, range, outcomes) do
    all = if key == :day, do: Date.range(range.from, range.to), else: 0..23

    sums =
      Enum.reduce(counts, %{}, fn c, acc ->
        Map.update(acc, {c[key], to_string(c.outcome)}, c.calls, &(&1 + c.calls))
      end)

    for k <- all do
      outcomes |> Map.new(&{&1, Map.get(sums, {k, to_string(&1)}, 0)}) |> Map.put(key, k)
    end
  end
end
