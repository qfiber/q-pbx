defmodule QPBX.Core.LeaderTest do
  use ExUnit.Case, async: false
  alias QPBX.Core.Leader

  # The test kills leaders on purpose.
  @moduletag :capture_log

  test "a single server is its own leader: run and cast apply here" do
    assert Leader.leader?()
    assert Leader.run(Enum, :sum, [[1, 2]]) == 3
    me = self()
    assert Leader.cast(Kernel, :send, [me, :cast]) == :ok
    assert_receive :cast
  end

  test "a waiting candidate takes over when the leader goes, and starts the children" do
    me = self()

    child = %{
      id: :probe,
      start:
        {Task, :start_link,
         [
           fn ->
             send(me, {:started, self()})
             Process.sleep(:infinity)
           end
         ]}
    }

    # Chooses not to start until told otherwise (a cell in no directory).
    {:ok, wanted} = Agent.start_link(fn -> false end)

    dormant = %{
      id: :dormant,
      start:
        {Kernel, :apply,
         [
           fn ->
             if Agent.get(wanted, & &1), do: Agent.start_link(fn -> nil end), else: :ignore
           end,
           []
         ]}
    }

    {:ok, candidate} = Leader.start_link([child, dormant])
    refute_receive {:started, _}, 200

    # The application's leader goes, and stays gone (killed, its supervisor would restart it at
    # once and it could win the election before the candidate): the candidate is elected and
    # starts its child.
    :ok = Supervisor.terminate_child(QPBX.Supervisor, Leader)
    assert_receive {:started, _}, 5_000
    assert :global.whereis_name(Leader) == candidate
    start = fn id -> Leader.run(Leader, :start_child, [id]) end
    assert start.(:dormant) == {:ok, :undefined}
    Agent.update(wanted, fn _ -> true end)
    assert {:ok, pid} = start.(:dormant)
    assert is_pid(pid)
    assert start.(:dormant) == {:error, :running}
    assert start.(:unknown) == {:error, :not_found}
    assert :global.whereis_name(Leader) == candidate

    # Back to the application's: it starts again (waiting), the candidate goes.
    {:ok, _} = Supervisor.restart_child(QPBX.Supervisor, Leader)
    Process.unlink(candidate)
    GenServer.stop(candidate)

    wait = fn wait, n ->
      if :global.whereis_name(Leader) != :undefined or n == 0,
        do: :ok,
        else:
          (
            Process.sleep(50)
            wait.(wait, n - 1)
          )
    end

    wait.(wait, 100)
    assert Leader.leader?()
  end

  test "one that loses the name without being told ends its children, and takes over again later" do
    me = self()

    child = %{
      id: :probe,
      start:
        {Task, :start_link, [fn -> send(me, {:started, self()}) && Process.sleep(:infinity) end]}
    }

    {:ok, candidate} = Leader.start_link([child])
    :ok = Supervisor.terminate_child(QPBX.Supervisor, Leader)
    assert_receive {:started, first}, 5_000

    # What another node's registration brings here over a link that has just come back.
    other = spawn(fn -> Process.sleep(:infinity) end)
    ref = Process.monitor(first)
    resolve = &:global.random_exit_name/3
    GenServer.call(:global_name_server, {:register, Leader, other, resolve})
    assert :global.whereis_name(Leader) == other
    assert_receive {:DOWN, ^ref, :process, _, :shutdown}, 5_000
    refute_receive {:started, _}, 2_500

    Process.exit(other, :kill)
    assert_receive {:started, second}, 5_000
    assert :global.whereis_name(Leader) == candidate

    # The name gone and nobody has it: registered again, the children go on.
    :global.unregister_name(Leader)
    Process.sleep(2_500)
    assert :global.whereis_name(Leader) == candidate
    assert Process.alive?(second)

    Process.unlink(candidate)
    GenServer.stop(candidate)
    {:ok, _} = Supervisor.restart_child(QPBX.Supervisor, Leader)
    Process.sleep(500)
    assert Leader.leader?()
  end
end
