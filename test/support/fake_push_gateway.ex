defmodule QPBX.Notify.Push.FakeGateway do
  @moduledoc "A push gateway for tests: reports each request to the process in `:push_test_pid`."
  @behaviour QPBX.Notify.Push

  defp report(what, args) do
    if pid = Application.get_env(:qpbx, :push_test_pid), do: send(pid, {:push, what, args})
  end

  @impl true
  def wake(_c, w) do
    report(:wake, w)
    {:ok, %{sent: 1, failed: 0, removed: 0}}
  end

  @impl true
  def cancel(_c, c) do
    report(:cancel, c)
    :ok
  end

  @impl true
  def notify(_c, n) do
    report(:notify, n)
    {:ok, %{sent: 1, failed: 0, removed: 0}}
  end

  @impl true
  def test(_c), do: :ok
end
