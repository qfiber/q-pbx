defmodule QPBX.FakeHelper do
  @moduledoc "Test stand-in for qpbx-fwd: keeps the last replace per set in an ETS table."
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour QPBX.Firewall.Helper

  @table __MODULE__

  def reset do
    if :ets.whereis(@table) == :undefined, do: :ets.new(@table, [:named_table, :public, :set])
    :ets.delete_all_objects(@table)
    :ok
  end

  def fail_with(reason), do: :ets.insert(@table, {:fail, reason})

  def sets,
    do:
      for(
        {set, addresses} <- :ets.tab2list(@table),
        is_binary(set) and is_list(addresses),
        into: %{},
        do: {set, addresses}
      )

  def timeouts(set),
    do: :ets.lookup(@table, {:timeouts, set}) |> Enum.map(&elem(&1, 1)) |> List.first(%{})

  @doc "What a remote target (another server of the cell) was given, by set."
  def sets(host),
    do: for({{^host, set}, addresses} <- :ets.tab2list(@table), into: %{}, do: {set, addresses})

  @impl true
  def replace_all(target, requests), do: for(r <- requests, do: {elem(r, 0), replace(target, r)})

  defp replace(target, {set, addresses, timeouts}) do
    case :ets.lookup(@table, :fail) do
      [{:fail, reason}] ->
        {:error, reason}

      [] when target == :local ->
        :ets.insert(@table, {set, addresses})
        :ets.insert(@table, {{:timeouts, set}, timeouts})
        :ok

      [] ->
        :ets.insert(@table, {{target, set}, addresses})
        :ok
    end
  end
end
