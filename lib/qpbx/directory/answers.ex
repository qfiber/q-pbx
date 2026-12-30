defmodule QPBX.Directory.Answers do
  @moduledoc """
  One answer of the cells (`QPBX.Directory.Questions`) for all who ask the same at the same moment or within a few
  seconds after it, so that open pages do not multiply the questions. A person has one question running at a time and one
  waiting, their newest; and only so many run at once, the resellers' counted apart from the platform's, and each
  reseller's among them. Billing asks beside them. Runs on the directory only.
  """
  use GenServer

  # Below the 3 seconds after which a page asks again.
  @fresh 2_500
  @most %{platform: 20, reseller: 10}
  @most_of_one_reseller 3
  # Of cells one question asks at once.
  @cells 20
  @tasks __MODULE__.Tasks

  @doc "What the application starts on a directory."
  @spec children() :: [Supervisor.child_spec() | {module(), term()} | module()]
  def children do
    # All questions of people, and as many again beside them.
    most = 2 * (@most.platform + @most.reseller) * (@cells + 1)
    [{Task.Supervisor, name: @tasks, max_children: most}, __MODULE__]
  end

  @doc "The supervisor of whatever asks a cell: what ends there takes nobody else with it."
  def tasks, do: @tasks

  @doc "How many cells a question asks at once."
  def cells_at_once, do: @cells

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @typedoc "Who asks: the platform or a reseller, and the account's id."
  @type who :: {:platform | {:reseller, String.t()}, term()}

  @doc """
  The result of `ask`, or of the one already asked under the same `key`: all that the answer depends on. It waits while
  the same person's question before runs, or too many do; `:replaced` when they asked another one meanwhile.
  """
  @spec shared(who(), term(), (-> result)) :: {:ok, result} | :replaced when result: term()
  def shared(who, key, ask) do
    case GenServer.call(__MODULE__, {:ask, who, key, ask}, :infinity) do
      {:error, reason} -> exit(reason)
      answered -> answered
    end
  end

  # Per key: {:asking, who waits for it} or {:asked, result}; the key and the person of each running task; and the
  # questions not asked yet, a person's one, in the order they came.
  @impl true
  def init(_), do: {:ok, %{answers: %{}, running: %{}, waiting: []}}

  @impl true
  def handle_call({:ask, who, key, ask}, from, s) do
    {same, others} = Enum.split_with(s.waiting, &(&1.who == who))
    for %{from: from} <- same, do: GenServer.reply(from, :replaced)
    question = %{who: who, key: key, ask: ask, from: from}
    {:noreply, next(%{s | waiting: others ++ [question]})}
  end

  @impl true
  def handle_info({ref, result}, %{running: running} = s) when is_map_key(running, ref) do
    Process.demonitor(ref, [:flush])
    {key, s} = finish(s, ref, {:ok, result})
    Process.send_after(self(), {:forget, key}, @fresh)
    {:noreply, next(put_in(s.answers[key], {:asked, result}))}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{running: running} = s)
      when is_map_key(running, ref) do
    {_key, s} = finish(s, ref, {:error, reason})
    {:noreply, next(s)}
  end

  def handle_info({:forget, key}, s), do: {:noreply, %{s | answers: Map.delete(s.answers, key)}}

  # Every waiting question that need not wait any more.
  defp next(%{waiting: waiting} = s),
    do: Enum.reduce(waiting, %{s | waiting: []}, &take/2)

  defp take(%{key: key, from: from} = question, s) do
    case s.answers[key] do
      {:asked, result} ->
        GenServer.reply(from, {:ok, result})
        s

      {:asking, waiting} ->
        put_in(s.answers[key], {:asking, [from | waiting]})

      nil ->
        if room?(question.who, Map.values(s.running)),
          do: start(question, s),
          else: %{s | waiting: s.waiting ++ [question]}
    end
  end

  defp room?({of, _} = who, running) do
    asking = Enum.map(running, fn {_key, who} -> who end)
    who not in asking and room_for?(of, Enum.map(asking, &elem(&1, 0)))
  end

  defp room_for?(:platform, asking), do: Enum.count(asking, &(&1 == :platform)) < @most.platform

  defp room_for?(reseller, asking),
    do:
      Enum.count(asking, &(&1 != :platform)) < @most.reseller and
        Enum.count(asking, &(&1 == reseller)) < @most_of_one_reseller

  defp start(%{key: key, who: who, from: from, ask: ask}, s) do
    %{ref: ref} = Task.Supervisor.async_nolink(@tasks, ask)
    s = put_in(s.answers[key], {:asking, [from]})
    put_in(s.running[ref], {key, who})
  end

  defp finish(s, ref, reply) do
    {{key, _who}, running} = Map.pop!(s.running, ref)
    {{:asking, waiting}, answers} = Map.pop!(s.answers, key)
    for from <- waiting, do: GenServer.reply(from, reply)
    {key, %{s | running: running, answers: answers}}
  end
end
