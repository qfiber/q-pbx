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

    {:ok, candidate} = Leader.start_link([child])
    refute_receive {:started, _}, 200

    # The application's leader goes, and stays gone (killed, its supervisor would restart it at
    # once and it could win the election before the candidate): the candidate is elected and
    # starts its child.
    :ok = Supervisor.terminate_child(QPBX.Supervisor, Leader)
    assert_receive {:started, _}, 5_000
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
end
