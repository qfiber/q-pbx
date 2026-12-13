defmodule QPBX.Telephony.EmergencyFallback do
  @moduledoc """
  Emergency calls while Elixir is down (#57). FreeSWITCH's static fallback dialplan bridges a
  phone's call to an emergency number with the global variable
  `qpbx_em_<tenant id>_<number>`: the same dial string the router builds. This process, on the cell's leader, sets those variables on each
  media server when its event socket connects and again after a change to emergency routes,
  trunks, numbers, number rules or companies; only the ones that changed are sent.

  shortcut: a FreeSWITCH restarted while Elixir is down has none of them (it answers 503 as
  before), until a media server can keep them on disk.
  """
  use GenServer
  require Logger
  alias QPBX.Events
  alias QPBX.Events.{ConfigChanged, TenantsChanged}
  alias QPBX.Telephony.{Cache, Router}
  alias QPBX.Telephony.ESL.Connection

  @kinds ~w(emergency_routes trunks dids number_rules)
  @debounce_ms 1_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "A media server's event socket is ready: send it every variable."
  @spec connected(String.t()) :: :ok
  def connected(host), do: GenServer.cast(__MODULE__, {:connected, host})

  @doc "Every variable FreeSWITCH needs (`%{name => value}`)."
  @spec variables() :: %{String.t() => String.t()}
  def variables do
    platform = Cache.platform()

    for caller <- QPBX.Core.emergency_callers(),
        route <- platform.emergency,
        dial = Router.emergency_dial(platform, caller, route.number),
        not String.contains?(dial, "'"),
        into: %{},
        do: {"qpbx_em_#{caller.tenant_id}_#{route.number}", dial}
  end

  @impl true
  def init(_) do
    Events.subscribe(ConfigChanged)
    Events.subscribe(TenantsChanged)
    {:ok, %{sent: %{}, timer: nil}}
  end

  @impl true
  def handle_cast({:connected, host}, s), do: {:noreply, push(s, host, %{})}

  @impl true
  def handle_info({:event, %ConfigChanged{kind: kind}}, s) when kind in @kinds,
    do: {:noreply, later(s)}

  def handle_info({:event, %TenantsChanged{}}, s), do: {:noreply, later(s)}
  def handle_info({:event, _}, s), do: {:noreply, s}

  def handle_info(:push, s) do
    s = %{s | timer: nil}
    {:noreply, Enum.reduce(Map.keys(s.sent), s, &push(&2, &1, s.sent[&1]))}
  end

  defp later(%{timer: nil} = s), do: %{s | timer: Process.send_after(self(), :push, @debounce_ms)}
  defp later(s), do: s

  defp push(s, host, before) do
    now = variables()
    gone = for {k, _} <- before, not Map.has_key?(now, k), into: %{}, do: {k, ""}
    changed = for {k, v} <- now, before[k] != v, into: gone, do: {k, v}

    case Enum.find(changed, fn {k, v} -> set(host, k, v) != :ok end) do
      nil -> put_in(s.sent[host], now)
      {k, _} -> failed(s, host, k)
    end
  rescue
    e -> failed(s, host, Exception.message(e))
  end

  # Quoted: unquoted, a second `=` would make it "set only if it equals" (FreeSWITCH's
  # conditional form). No value unsets it.
  defp set(host, k, v) do
    value = if v == "", do: "", else: "'#{v}'"

    case Connection.api(host, "global_setvar #{k}=#{value}") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  # Sent again in full at the next change, or when its socket comes back.
  defp failed(s, host, what) do
    Logger.warning("emergency fallback not set on #{host} (#{what})")
    put_in(s.sent[host], %{})
  end
end
