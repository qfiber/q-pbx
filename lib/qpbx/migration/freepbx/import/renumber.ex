defmodule QPBX.Migration.FreePBX.Import.Renumber do
  @moduledoc """
  Numbers of the backup (extensions, ring groups, queues, conference rooms, paging groups) that
  are an emergency number of the company's country here: a phone dialling one would reach the
  emergency service, so Core refuses them. Each gets the first number above it of the same
  length that is neither an emergency number nor used in the backup. The choice depends on the
  backup alone, so a second run finds what the first made.
  """

  @doc "`%{old => new}` for the backup's numbers that are among `emergency`."
  @spec map(map(), [String.t()]) :: %{String.t() => String.t()}
  def map(model, emergency) do
    used = MapSet.new(numbers(model))

    used
    |> Enum.filter(&(&1 in emergency))
    |> Enum.sort()
    |> Enum.reduce({%{}, used}, fn n, {map, taken} ->
      case free_above(n, taken, emergency) do
        nil -> {map, taken}
        new -> {Map.put(map, n, new), MapSet.put(taken, new)}
      end
    end)
    |> elem(0)
  end

  defp numbers(model) do
    for key <- [:extensions, :ring_groups, :queues, :conferences, :paging],
        x <- Map.get(model, key) || [],
        do: x.number
  end

  defp free_above(n, taken, emergency) do
    width = String.length(n)

    case Integer.parse(n) do
      {i, ""} ->
        (i + 1)..(Integer.pow(10, width) - 1)//1
        |> Stream.map(&String.pad_leading(Integer.to_string(&1), width, "0"))
        |> Enum.find(&(not MapSet.member?(taken, &1) and &1 not in emergency))

      _ ->
        nil
    end
  end
end
