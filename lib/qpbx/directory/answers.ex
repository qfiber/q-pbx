defmodule QPBX.Directory.Answers do
  @moduledoc """
  One answer of the cells (`QPBX.Directory.Questions`) for all who ask the same at the same moment or within a few
  seconds after it, so that open pages do not multiply the questions. Runs on the directory only.
  """
  use GenServer

  # Below the 3 seconds after which a page asks again.
  @fresh 2_500
  @tasks __MODULE__.Tasks

  @doc "What the application starts on a directory."
  @spec children() :: [Supervisor.child_spec() | {module(), term()} | module()]
  def children, do: [{Task.Supervisor, name: @tasks}, __MODULE__]

  @doc "The supervisor of whatever asks a cell: what ends there takes nobody else with it."
  def tasks, do: @tasks

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The result of `ask`, or of the one already asked under the same `key`: all that the answer depends on."
  @spec shared(term(), (-> result)) :: result when result: term()
  def shared(key, ask) do
    case GenServer.call(__MODULE__, {:ask, key, ask}, :infinity) do
      {:ok, result} -> result
      {:error, reason} -> exit(reason)
    end
  end

  # Per key: {:asking, who waits} or {:asked, result}; and the key of each running task.
  @impl true
  def init(_), do: {:ok, %{answers: %{}, running: %{}}}

  @impl true
  def handle_call({:ask, key, ask}, from, %{answers: answers} = s) do
    case answers[key] do
      {:asked, result} ->
        {:reply, {:ok, result}, s}

      {:asking, waiting} ->
        {:noreply, put_in(s.answers[key], {:asking, [from | waiting]})}

      nil ->
        %{ref: ref} = Task.Supervisor.async_nolink(@tasks, ask)
        s = put_in(s.answers[key], {:asking, [from]})
        {:noreply, put_in(s.running[ref], key)}
    end
  end

  @impl true
  def handle_info({ref, result}, %{running: running} = s) when is_map_key(running, ref) do
    Process.demonitor(ref, [:flush])
    {key, s} = finish(s, ref, {:ok, result})
    Process.send_after(self(), {:forget, key}, @fresh)
    {:noreply, put_in(s.answers[key], {:asked, result})}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{running: running} = s)
      when is_map_key(running, ref) do
    {_key, s} = finish(s, ref, {:error, reason})
    {:noreply, s}
  end

  def handle_info({:forget, key}, s), do: {:noreply, %{s | answers: Map.delete(s.answers, key)}}

  defp finish(s, ref, reply) do
    {key, running} = Map.pop!(s.running, ref)
    {{:asking, waiting}, answers} = Map.pop!(s.answers, key)
    for from <- waiting, do: GenServer.reply(from, reply)
    {key, %{s | running: running, answers: answers}}
  end
end
