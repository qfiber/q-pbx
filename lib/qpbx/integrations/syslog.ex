defmodule QPBX.Integrations.Syslog do
  @moduledoc """
  Call and fax records to a syslog server, for incident response and SIEMs (platform settings:
  `syslog_enabled`, `syslog_host`, `syslog_port`, `syslog_transport` udp, tcp or tls). One line
  per record, RFC 5424, facility local0, severity info, app `qpbx`, message id `call` or `fax`,
  the record as JSON in the message: the stored call (`QPBX.Events.CallRecorded`, its a-leg),
  a fax received (`FaxReceived`) or sent (`FaxSent`).

  TCP and TLS keep one connection and frame each line with its length (RFC 6587, octet
  counting); TLS checks the server's certificate against the system's authorities. A server
  that cannot be reached keeps up to #{1000} lines here, retried every 10 seconds (older ones
  go first); records are never held up or lost from the database because of it.
  """
  use GenServer
  require Logger
  alias QPBX.Core
  alias QPBX.Core.PlatformSettings
  alias QPBX.Events.{CallRecorded, FaxReceived, FaxSent}

  @max_queue 1000
  @retry_ms 10_000
  # local0.info
  @pri 134

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Sends one test line with the given settings (fresh connection, closed after):
  `:ok` or `{:error, reason}` (a sentence).
  """
  def test(%PlatformSettings{} = s) do
    target = target(s)
    line = line("test", %{type: "test", text: "Q-PBX test line"})

    result =
      with {:ok, conn} <- open(target) do
        sent = send_line(conn, line)
        close(conn)
        sent
      end

    case result do
      :ok -> :ok
      {:error, reason} -> {:error, describe(reason)}
    end
  end

  ## The process

  @impl true
  def init(nil) do
    # shortcut: every node of a cluster would send each record; elect one sender when there
    # is more than one node.
    # FaxReceived and FaxSent share the "faxes" topic: one subscription takes both.
    for e <- [CallRecorded, FaxReceived], do: QPBX.Events.subscribe(e)
    {:ok, %{target: nil, conn: nil, queue: :queue.new(), size: 0, retry: nil}}
  end

  @impl true
  def handle_info({:event, event}, st) do
    s = Core.platform_settings()

    case s.syslog_enabled && s.syslog_host && record(event) do
      {msgid, data} -> {:noreply, st |> push(line(msgid, data)) |> flush(target(s))}
      _ -> {:noreply, st}
    end
  rescue
    e ->
      Logger.error("syslog: #{Exception.message(e)}")
      {:noreply, st}
  end

  def handle_info(:retry, st) do
    s = Core.platform_settings()
    st = %{st | retry: nil}

    if s.syslog_enabled && s.syslog_host,
      do: {:noreply, flush(st, target(s))},
      else: {:noreply, %{close_conn(st) | queue: :queue.new(), size: 0}}
  end

  def handle_info(_, st), do: {:noreply, st}

  defp push(%{size: n} = st, line) when n >= @max_queue,
    do: push(%{st | queue: :queue.drop(st.queue), size: n - 1}, line)

  defp push(st, line), do: %{st | queue: :queue.in(line, st.queue), size: st.size + 1}

  # Sends what is queued; on a failure keeps the rest and tries again later.
  defp flush(st, target) do
    st = if st.target != target, do: %{close_conn(st) | target: target}, else: st

    with {:ok, st} <- connected(st),
         {:ok, st} <- drain(st) do
      st
    else
      {:error, reason, st} ->
        Logger.warning("syslog: #{describe(reason)}; #{st.size} lines kept, retried in 10 s")
        retry(close_conn(st))
    end
  end

  defp connected(%{conn: nil, target: t} = st) do
    case open(t) do
      {:ok, conn} -> {:ok, %{st | conn: conn}}
      {:error, reason} -> {:error, reason, st}
    end
  end

  defp connected(st), do: {:ok, st}

  defp drain(%{size: 0} = st), do: {:ok, st}

  defp drain(st) do
    {{:value, line}, rest} = :queue.out(st.queue)

    case send_line(st.conn, line) do
      :ok -> drain(%{st | queue: rest, size: st.size - 1})
      {:error, reason} -> {:error, reason, st}
    end
  end

  defp retry(%{retry: nil} = st), do: %{st | retry: Process.send_after(self(), :retry, @retry_ms)}
  defp retry(st), do: st

  defp close_conn(%{conn: nil} = st), do: st

  defp close_conn(st) do
    close(st.conn)
    %{st | conn: nil}
  end

  ## Connections

  defp target(%PlatformSettings{} = s),
    do: {s.syslog_transport || "udp", s.syslog_host, PlatformSettings.syslog_port(s)}

  defp open({_, host, _}) when host in [nil, ""], do: {:error, :no_host}

  defp open({"udp", host, port}) do
    with {:ok, sock} <- :gen_udp.open(0, [:binary]), do: {:ok, {:udp, sock, host, port}}
  end

  defp open({"tcp", host, port}) do
    opts = [:binary, active: false, send_timeout: 5_000]

    with {:ok, sock} <- :gen_tcp.connect(String.to_charlist(host), port, opts, 5_000),
         do: {:ok, {:tcp, sock}}
  end

  defp open({"tls", host, port}) do
    h = String.to_charlist(host)

    opts = [
      :binary,
      active: false,
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: h,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    with {:ok, sock} <- :ssl.connect(h, port, opts, 5_000), do: {:ok, {:tls, sock}}
  end

  defp send_line({:udp, sock, host, port}, line),
    do: :gen_udp.send(sock, String.to_charlist(host), port, line)

  defp send_line({:tcp, sock}, line), do: :gen_tcp.send(sock, framed(line))
  defp send_line({:tls, sock}, line), do: :ssl.send(sock, framed(line))

  defp close({:udp, sock, _, _}), do: :gen_udp.close(sock)
  defp close({:tcp, sock}), do: :gen_tcp.close(sock)
  defp close({:tls, sock}), do: :ssl.close(sock)

  # RFC 6587 octet counting: the length, a space, the message.
  defp framed(line), do: [Integer.to_string(byte_size(line)), " ", line]

  defp describe(:no_host), do: "no syslog server set"
  defp describe(:econnrefused), do: "the server refused the connection"
  defp describe(:timeout), do: "no answer from the server"
  defp describe(:nxdomain), do: "the server's name does not resolve"
  defp describe({:tls_alert, {_, text}}), do: "TLS: #{text}"
  defp describe(other), do: inspect(other)

  ## Lines

  @doc false
  # RFC 5424: <PRI>1 TIMESTAMP HOSTNAME APP-NAME PROCID MSGID STRUCTURED-DATA MSG
  def line(msgid, data) do
    at = DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
    "<#{@pri}>1 #{at} #{hostname()} qpbx - #{msgid} - " <> Jason.encode!(data)
  end

  defp hostname do
    case Core.sip_base_domain() do
      d when is_binary(d) and d != "" -> d
      _ -> "-"
    end
  rescue
    _ -> "-"
  end

  @doc false
  # The record as sent: `{msgid, map}`, or nil for events that are not records.
  def record(%CallRecorded{} = e) do
    {"call",
     %{
       type: "call",
       tenant: tenant(e.tenant_id),
       call_id: e.call_id,
       direction: e.direction,
       from: e.caller_number,
       from_name: e.caller_name,
       to: e.destination,
       trunk: trunk(e.trunk_id),
       started_at: e.started_at,
       answered_at: e.answered_at,
       ended_at: e.ended_at,
       duration: e.duration,
       talk_seconds: e.billsec,
       result: e.disposition,
       hangup_cause: e.hangup_cause,
       note: e.note
     }}
  end

  def record(%FaxReceived{} = e) do
    {"fax",
     %{
       type: "fax",
       direction: "in",
       tenant: tenant(e.tenant_id),
       fax_id: e.fax_id,
       call_id: e.call_id,
       from: e.from,
       to: e.to,
       remote_station: e.remote_station,
       pages: e.pages,
       status: e.status,
       result: e.result,
       at: e.at
     }}
  end

  def record(%FaxSent{} = e) do
    {"fax",
     %{
       type: "fax",
       direction: "out",
       tenant: tenant(e.tenant_id),
       fax_id: e.fax_id,
       to: e.to,
       pages: e.pages,
       attempts: e.attempts,
       status: e.status,
       result: e.result,
       at: e.at
     }}
  end

  def record(_), do: nil

  defp tenant(nil), do: nil

  defp tenant(id) do
    t = Core.get_tenant!(id)
    %{id: t.id, slug: t.slug, name: t.name}
  rescue
    _ -> %{id: id}
  end

  defp trunk(nil), do: nil

  defp trunk(id) do
    case Enum.find(Core.list_trunks(%Core.Scope{kind: :platform}), &(&1.id == id)) do
      nil -> nil
      t -> t.name
    end
  end
end
