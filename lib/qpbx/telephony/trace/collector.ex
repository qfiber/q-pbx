defmodule QPBX.Telephony.Trace.Collector do
  @moduledoc """
  Receives the SIP messages Kamailio mirrors (`siptrace`, HEP3 over UDP on 127.0.0.1, in a cell
  from every edge) and
  stores those of calls and registrations (`INVITE` dialogs, `REGISTER`) for the tenant they
  belong to.

  A Call-ID's tenant comes from the first of: Q-PBX's `X-QPBX-Tenant` header (Kamailio adds it
  towards FreeSWITCH, the router adds it to the legs FreeSWITCH places), a tenant's SIP domain
  in the request URI, From or To, or the call process claiming it (`claim/2`, a call from a
  shared trunk). Messages of a Call-ID no tenant takes within 30 seconds (scanners, strangers)
  are dropped: nothing is stored for them. Pending Call-IDs are capped, so a flood costs memory
  only up to a limit. Writes go out in batches every second.
  """
  use GenServer
  require Logger
  alias QPBX.Repo
  alias QPBX.Telephony.Trace.{Hep, Sip, SipMessage}

  @flush_ms 1_000
  @unowned_ms 30_000
  @owned_ms 6 * 3_600_000
  @max_pending 20_000
  @domain_cache_ms 600_000
  @methods ~w(INVITE ACK BYE CANCEL PRACK UPDATE REFER INFO REGISTER)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Call control: this SIP Call-ID belongs to this tenant's call."
  def claim(call_id, tenant_id) when is_binary(call_id) and is_binary(tenant_id) do
    if Process.whereis(__MODULE__), do: GenServer.cast(__MODULE__, {:claim, call_id, tenant_id})
    :ok
  end

  def claim(_, _), do: :ok

  @doc false
  # Tests: one HEP packet, as if it came from Kamailio; then everything written.
  def ingest(packet), do: GenServer.call(__MODULE__, {:ingest, packet})
  def flush, do: GenServer.call(__MODULE__, :flush)

  @impl true
  def init(opts) do
    port = Keyword.get(opts, :port, 9060)
    # A cell's edges send from their own servers: every address (the firewall admits only them).
    {:ok, ip} =
      opts |> Keyword.get(:ip, "127.0.0.1") |> String.to_charlist() |> :inet.parse_address()

    socket =
      if port do
        {:ok, socket} =
          :gen_udp.open(port, [:binary, ip: ip, active: 100, recbuf: 4_194_304])

        socket
      end

    Process.send_after(self(), :flush, @flush_ms)
    {:ok, %{socket: socket, pending: %{}, owners: %{}, rows: [], domains: %{}, domains_at: now()}}
  end

  @impl true
  def handle_info({:udp, _sock, _ip, _port, packet}, s), do: {:noreply, take(packet, s)}

  def handle_info({:udp_passive, sock}, s) do
    :inet.setopts(sock, active: 100)
    {:noreply, s}
  end

  def handle_info(:flush, s) do
    Process.send_after(self(), :flush, @flush_ms)
    {:noreply, s |> write() |> expire()}
  end

  @impl true
  def handle_cast({:claim, call_id, tenant_id}, s), do: {:noreply, own(s, call_id, tenant_id)}

  @impl true
  def handle_call({:ingest, packet}, _from, s), do: {:reply, :ok, take(packet, s)}
  def handle_call(:flush, _from, s), do: {:reply, :ok, write(s)}

  defp take(packet, s) do
    with {:ok, hep} <- Hep.decode(packet),
         %{} = sip <- Sip.parse(hep.payload),
         true <- (sip.method || sip.cseq_method) in @methods do
      row = row(hep, sip)
      {tenant, s} = tenant_of(sip, s)

      cond do
        tenant ->
          s |> own(sip.call_id, tenant) |> add(tenant, row)

        Map.has_key?(s.pending, sip.call_id) ->
          update_in(s.pending[sip.call_id].rows, &[row | &1])

        map_size(s.pending) < @max_pending ->
          put_in(s.pending[sip.call_id], %{since: now(), rows: [row]})

        true ->
          s
      end
    else
      _ -> s
    end
  end

  defp row(hep, sip) do
    %{
      id: Ecto.UUID.generate(),
      call_id: String.slice(sip.call_id, 0, 255),
      at: hep.at,
      src: hep.src,
      dst: hep.dst,
      proto: hep.proto,
      method: sip.method,
      status: sip.status,
      cseq_method: sip.cseq_method,
      from_user: sip.from_user,
      payload: Sip.redact(hep.payload)
    }
  end

  # The tenant of a message's Call-ID: already known, its header, or a tenant's domain.
  defp tenant_of(sip, s) do
    case s.owners[sip.call_id] do
      {tenant, _} ->
        {tenant, s}

      nil ->
        case uuid(sip.tenant) do
          nil -> by_domain(sip.hosts, s)
          tenant -> {tenant, s}
        end
    end
  end

  defp by_domain(hosts, s) do
    Enum.reduce_while(hosts, {nil, s}, fn host, {_, s} ->
      {tenant, s} = domain(host, s)
      if tenant, do: {:halt, {tenant, s}}, else: {:cont, {nil, s}}
    end)
  end

  defp domain(host, s) do
    case Map.fetch(s.domains, host) do
      {:ok, tenant} ->
        {tenant, s}

      :error ->
        tenant = QPBX.Core.tenant_id_for_domain(host)
        # Only tenants' domains are remembered: a scanner's random names do not pile up.
        {tenant, if(tenant, do: put_in(s.domains[host], tenant), else: s)}
    end
  rescue
    _ -> {nil, s}
  end

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp uuid(_), do: nil

  # A Call-ID taken by a tenant: what waited is written with it.
  defp own(s, call_id, tenant) do
    {waiting, pending} = Map.pop(s.pending, call_id)
    s = %{s | pending: pending, owners: Map.put(s.owners, call_id, {tenant, now()})}

    case waiting do
      nil -> s
      %{rows: rows} -> Enum.reduce(Enum.reverse(rows), s, &add(&2, tenant, &1))
    end
  end

  defp add(s, tenant, row), do: %{s | rows: [Map.put(row, :tenant_id, tenant) | s.rows]}

  defp write(%{rows: []} = s), do: s

  defp write(s) do
    rows = Enum.reverse(s.rows)
    Enum.each(Enum.chunk_every(rows, 500), &insert/1)
    %{s | rows: []}
  end

  # A batch refused (a row of a tenant deleted meanwhile) is written row by row, so the other
  # tenants' messages are kept.
  defp insert(chunk) do
    Repo.insert_all(SipMessage, chunk)
  rescue
    _ ->
      kept =
        Enum.count(chunk, fn row ->
          try do
            Repo.insert_all(SipMessage, [row])
            true
          rescue
            _ -> false
          end
        end)

      if kept < length(chunk),
        do: Logger.warning("trace: #{length(chunk) - kept} SIP messages not stored")
  end

  defp expire(s) do
    t = now()

    %{
      s
      | pending: Map.reject(s.pending, fn {_, p} -> t - p.since > @unowned_ms end),
        owners: Map.reject(s.owners, fn {_, {_, at}} -> t - at > @owned_ms end)
    }
    |> then(fn s ->
      if t - s.domains_at > @domain_cache_ms, do: %{s | domains: %{}, domains_at: t}, else: s
    end)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
