defmodule QPBX.Directory.AnswersTest do
  @moduledoc "One question of a person at a time, their newest next, and room for everybody else's (G-7)."
  use QPBX.DataCase, async: false
  alias QPBX.Directory.Answers
  alias QPBX.DirectoryNginx

  setup do
    DirectoryNginx.setup_directory()
    :ok
  end

  # A question that runs until it is told its answer.
  defp ask(who, key) do
    test = self()

    ask = fn ->
      send(test, {:running, key, self()})
      receive do: ({:answer, answer} -> answer)
    end

    spawn_link(fn -> send(test, {:got, who, key, Answers.shared(who, key, ask)}) end)
    # Their order is the order they arrive in.
    Process.sleep(5)
  end

  defp answer(key) do
    assert_receive {:running, ^key, pid}
    send(pid, {:answer, key})
  end

  test "a person's second question waits for the first, and a newer one takes its place" do
    [me, other] = [{{:reseller, 1}, 1}, {{:reseller, 2}, 2}]
    ask(me, "a")
    ask(me, "b")
    ask(me, "c")
    assert_receive {:got, ^me, "b", :replaced}
    # What somebody asked already needs no place of its own.
    ask(other, "a")
    ask(other, "d")
    assert_receive {:running, "d", _}
    refute_received {:running, "c", _}
    answer("a")
    for who <- [me, other], do: assert_receive({:got, ^who, "a", {:ok, "a"}})
    answer("c")
    assert_receive {:got, ^me, "c", {:ok, "c"}}
    refute_received {:running, "b", _}
  end

  test "resellers have ten at a time; the platform's and billing's pass by" do
    for n <- 1..30, do: ask({{:reseller, n}, n}, n)
    %{answers: answers} = :sys.get_state(Answers)
    assert Enum.count(1..30, &match?({:asking, _}, answers[&1])) == 10

    ask({:platform, 1}, "platform")
    answer("platform")
    assert_receive {:got, {:platform, 1}, "platform", {:ok, "platform"}}
    billing = Task.Supervisor.async_nolink(Answers.tasks(), fn -> :days end)
    assert Task.await(billing) == :days

    # In turn, all of them.
    for n <- 1..30, do: answer(n)
    for n <- 1..30, do: assert_receive({:got, _, ^n, {:ok, ^n}})
  end

  test "one reseller's admins have three at a time together" do
    for n <- 1..5, do: ask({{:reseller, "one"}, n}, n)
    ask({{:reseller, "other"}, 6}, 6)
    %{answers: answers} = :sys.get_state(Answers)
    assert answers |> Map.keys() |> Enum.sort() == [1, 2, 3, 6]
    for n <- [1, 2, 3, 6, 4, 5], do: answer(n)
    for n <- 1..6, do: assert_receive({:got, _, ^n, {:ok, ^n}})
  end
end
