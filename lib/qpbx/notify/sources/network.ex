defmodule QPBX.Notify.Sources.Network do
  @moduledoc """
  An office's internet address changed (for `QPBX.Notify.Sources`): a tenant's phone registers
  from a new public address while others last seen at its old one have not registered again.
  Behind NAT those are unreachable at the old address until they register, so one alert per
  tenant and old address names them (`address_changed`); it resolves when the last of them
  registers again. Only phones that shared the old address count, so a mobile app moving
  between networks alone raises nothing.

  Pure: `seen/2` takes an `ExtensionRegistration` and the state, returns `{actions, state}`.

  shortcut: the addresses live in memory, so a change during an app restart goes unnoticed;
  keep them in the database if that matters.
  """
  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Events.ExtensionRegistration
  alias QPBX.Notify.AlertText

  @doc "The empty state: each device's last public address, and the alerts still waiting."
  def new, do: %{at: %{}, waiting: %{}}

  @doc "The alert actions for a registration change, and the new state."
  def seen(%ExtensionRegistration{type: "registered", tenant_id: tid, device: d} = e, st) do
    case ip(e.contact) do
      nil ->
        {[], st}

      new_ip ->
        {resolved, st} = back(st, tid, d)
        old_ip = st.at[{tid, d}]
        st = put_in(st.at[{tid, d}], new_ip)

        {raised, st} =
          if old_ip && old_ip != new_ip, do: moved(st, e, old_ip, new_ip), else: {[], st}

        {resolved ++ raised, st}
    end
  end

  # Signed out on purpose: it left, it is not stranded.
  def seen(%ExtensionRegistration{type: "unregistered", reason: "unregister"} = e, st) do
    {resolved, st} = back(st, e.tenant_id, e.device)
    {resolved, %{st | at: Map.delete(st.at, {e.tenant_id, e.device})}}
  end

  # Lost (expired or stopped answering): remembered where it was last.
  def seen(%ExtensionRegistration{type: "unregistered", tenant_id: tid, device: d} = e, st) do
    case ip(e.contact) do
      nil -> {[], st}
      at -> {[], put_in(st.at[{tid, d}], at)}
    end
  end

  def seen(_e, st), do: {[], st}

  # The phones still at the old address when one moved: the alert, unless one is open already.
  defp moved(st, e, old_ip, new_ip) do
    key = {e.tenant_id, old_ip}

    left =
      for {{tid, d}, ^old_ip} <- st.at,
          tid == e.tenant_id,
          d != e.device,
          into: MapSet.new(),
          do: d

    if MapSet.size(left) == 0 or Map.has_key?(st.waiting, key) do
      {[], st}
    else
      {[{:raise, alert(e.tenant_id, old_ip, new_ip, left)}], put_in(st.waiting[key], left)}
    end
  end

  # A stranded phone registered again: the alert resolves with the last of them.
  defp back(st, tid, device) do
    Enum.reduce(st.waiting, {[], st}, fn {{t, old} = key, left}, {acts, st} ->
      cond do
        t != tid or not MapSet.member?(left, device) ->
          {acts, st}

        MapSet.size(left) == 1 ->
          {[{:resolve, tid, "address:#{old}"} | acts],
           %{st | waiting: Map.delete(st.waiting, key)}}

        true ->
          {acts, put_in(st.waiting[key], MapSet.delete(left, device))}
      end
    end)
  end

  defp alert(tid, old_ip, new_ip, left) do
    devices = left |> Enum.sort() |> Enum.join(", ")

    AlertText.put(
      %{
        kind: "address_changed",
        key: "address:#{old_ip}",
        tenant_id: tid,
        data: %{from: old_ip, to: new_ip, devices: Enum.sort(left)}
      },
      {dgettext_noop("alerts", "Internet address changed: %{from} to %{to}"),
       %{from: old_ip, to: new_ip}},
      {dgettext_noop(
         "alerts",
         "Phones of this organization now register from %{to} instead of %{from}. Not registered again yet: %{devices}. They cannot be called until they register again: restart them, or wait until their registration renews."
       ), %{from: old_ip, to: new_ip, devices: devices}}
    )
  end

  @doc """
  The IP address of a reported contact: `ip:port`, `sip:ip:port;params`, `sip:user@ip:port`,
  `[v6]:port` or `v6:port`; nil when there is none.
  """
  def ip(nil), do: nil

  def ip(contact) do
    hostport =
      contact
      |> String.replace_prefix("sip:", "")
      |> String.split(";")
      |> hd()
      |> String.split("@")
      |> List.last()

    case Regex.run(~r/^\[([^\]]+)\]/, hostport) do
      [_, v6] -> v6
      nil -> hostport |> String.split(":") |> drop_port()
    end
  end

  defp drop_port([""]), do: nil
  defp drop_port([host]), do: host
  defp drop_port(parts), do: parts |> Enum.drop(-1) |> Enum.join(":")
end
