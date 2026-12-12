defmodule QPBX.Telephony.Wakeups.Scheduler do
  @moduledoc """
  Places wake-up calls (#52), once per cell (`Telephony.control_children/0`): every 15 seconds
  the due ones ring their extension's phones, with the company's first number as caller ID.
  Answered, the call is parked and its call process runs `WakeupFlow` (`qpbx_wakeup`). An
  attempt with no result 75 seconds after it was placed, or after it was answered (not answered
  within 45 seconds, or left without a key), is a missed try; one that cannot be placed (no
  phone, no media server) too.
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.{Cache, Media, Router, Wakeups}
  alias QPBX.Telephony.ESL.Connection

  @every 15_000
  @ring_seconds 45
  @no_result_seconds 75

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    Process.send_after(self(), :tick, @every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, @every)
    tick(DateTime.utc_now() |> DateTime.truncate(:second))
    {:noreply, s}
  end

  @doc false
  def tick(now) do
    for w <- Wakeups.stale(DateTime.add(now, -@no_result_seconds)),
        do: Wakeups.result(w.id, :missed, now)

    for w <- Wakeups.due(now), do: place(Wakeups.calling(w, now), now)
    :ok
  rescue
    e -> Logger.error("wake-up calls: #{Exception.message(e)}")
  end

  defp place(w, now) do
    t = Cache.tenant(w.tenant_id)

    with %{} <- t,
         {:ok, legs, _login} <- Router.click_legs(t, w.extension_id),
         {:ok, host} <- Media.pick(),
         {:ok, _} <- Connection.bgapi(host, "originate {#{vars(w, t)}}#{legs} &park()") do
      :ok
    else
      other ->
        Logger.info("wake-up #{w.id} not placed: #{inspect(other)}")
        Wakeups.result(w.id, :missed, now)
    end
  end

  defp vars(w, t) do
    from = t.dids |> Enum.map(& &1.number) |> Enum.sort() |> List.first() || "wakeup"
    ext = Cache.extension(t, :id, w.extension_id)

    Enum.map_join(
      [
        origination_uuid: Ecto.UUID.generate(),
        origination_caller_id_number: from,
        origination_caller_id_name: "Wake-up",
        originate_timeout: @ring_seconds,
        qpbx_call: "true",
        qpbx_source: "wakeup",
        qpbx_tenant: w.tenant_id,
        qpbx_wakeup: w.id,
        qpbx_destination: ext.number
      ],
      ",",
      fn {k, v} -> "#{k}=#{v}" end
    )
  end
end
