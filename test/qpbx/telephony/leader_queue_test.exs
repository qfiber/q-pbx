defmodule QPBX.Telephony.LeaderQueueTest do
  use QPBX.DataCase, async: false
  alias QPBX.Telephony.LeaderQueue

  # Oban's start signal (a NOTIFY) is lost when its listener is not connected yet, as it always is
  # here (the sandbox never commits). Asked once, faxes stayed queued until the next restart.
  test "asks until the queue runs, then no more" do
    test = self()

    :telemetry.attach(
      "fax-queue-test",
      [:qpbx, :repo, :query],
      fn _, _, %{query: q}, _ -> if q =~ "pg_notify", do: send(test, :asked) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("fax-queue-test") end)

    pid = start_supervised!({LeaderQueue, {:fax, 2}})
    assert_receive :asked
    assert_receive :asked, 2_000

    {:ok, _} = Oban.Queues.start_queue(Oban.config(), queue: :fax, limit: 2)
    assert %{limit: 2} = Oban.check_queue(queue: :fax)
    send(pid, :check)
    _ = :sys.get_state(pid)
    refute_receive :asked, 1_500

    Oban.Queues.stop_queue(Oban.config(), "fax")
  end
end
