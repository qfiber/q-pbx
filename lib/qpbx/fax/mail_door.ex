defmodule QPBX.Fax.MailDoor do
  @moduledoc """
  Where Postfix hands over mail for the fax addresses, on 127.0.0.1 (`config :qpbx, QPBX.Fax,
  mail_port: ...`; not started without it). Postfix faces the internet (TLS, sizes, rates, only
  the fax domains) and passes each session on as it happens (`smtpd_proxy_filter`), with the
  sending server's address (XFORWARD). What `QPBX.Fax.ByMail` refuses is therefore refused while
  that server is still connected, or accepted and answered by email when the sender is proven: no
  bounces to addresses that were forged, and no mail kept on this server. When the app is down, Postfix answers "try again later".
  """
  # The callback names are gen_smtp's.
  # credo:disable-for-this-file Credo.Check.Readability.FunctionNames
  @behaviour :gen_smtp_server_session
  alias QPBX.Fax.ByMail

  # 10 MB of documents, as they grow in an email (base64). Postfix has the same limit.
  @max_message 14_000_000
  @max_recipients 20
  @empty %{ip: nil, helo: "", envelope: nil, recipients: []}

  @doc """
  The listener's child spec, or nil when no port is set. `queue`: places a fax by its id (call
  control's, which this area cannot call).
  """
  def child_spec(queue: queue) do
    if port = Application.get_env(:qpbx, QPBX.Fax, [])[:mail_port] do
      :gen_smtp_server.child_spec(__MODULE__, __MODULE__,
        address: {127, 0, 0, 1},
        port: port,
        domain: ~c"localhost",
        sessionoptions: [callbackoptions: [queue: queue]]
      )
    end
  end

  @impl true
  def init(host, _sessions, _peer, opts),
    do: {:ok, [host, " Q-PBX fax"], Map.put(@empty, :queue, opts[:queue])}

  @impl true
  def handle_HELO(_host, s), do: {:ok, @max_message, s}

  @impl true
  def handle_EHLO(_host, _extensions, s) do
    {:ok,
     [
       {~c"SIZE", Integer.to_charlist(@max_message)},
       {~c"8BITMIME", true},
       {~c"PIPELINING", true},
       {~c"XFORWARD", ~c"NAME ADDR PORT PROTO HELO IDENT SOURCE"}
     ], s}
  end

  # The sending server, from Postfix (RFC-less, its XFORWARD_README): NAME=value pairs, an
  # address it does not know as [UNAVAILABLE], an IPv6 one after "IPV6:".
  @impl true
  def handle_other("XFORWARD", args, s) do
    pairs = for p <- String.split(args), [k, v] <- [String.split(p, "=", parts: 2)], do: {k, v}
    {~c"250 Ok", Enum.reduce(pairs, s, &forwarded/2)}
  end

  def handle_other(_verb, _args, s), do: {~c"500 Error: command not recognized", s}

  defp forwarded({_, "[" <> _}, s), do: s
  defp forwarded({"ADDR", "IPV6:" <> ip}, s), do: %{s | ip: ip}
  defp forwarded({"ADDR", "IPv6:" <> ip}, s), do: %{s | ip: ip}
  defp forwarded({"ADDR", ip}, s), do: %{s | ip: ip}
  defp forwarded({"HELO", helo}, s), do: %{s | helo: helo}
  defp forwarded(_, s), do: s

  @impl true
  def handle_MAIL(from, s), do: {:ok, %{s | envelope: from, recipients: []}}

  @impl true
  def handle_MAIL_extension(_extension, _s), do: :error

  @impl true
  def handle_RCPT(to, s) do
    with {:ok, r} <- ByMail.recipient(to), :ok <- together(r, s.recipients) do
      {:ok, %{s | recipients: s.recipients ++ [r]}}
    else
      {:error, "5" <> _ = reply} ->
        ByMail.unknown_recipient(s.ip)
        {:error, String.to_charlist(reply), s}

      {:error, reply} ->
        {:error, String.to_charlist(reply), s}
    end
  end

  # One answer is given for the whole message, so it is one organization's: the sending server
  # brings the others in a message of their own (as for too many recipients, RFC 5321).
  defp together(_r, []), do: :ok

  defp together(r, [first | _] = all) do
    if r.tenant_id == first.tenant_id and length(all) < @max_recipients,
      do: :ok,
      else: {:error, "452 4.5.3 Too many recipients"}
  end

  @impl true
  def handle_RCPT_extension(_extension, _s), do: :error

  @impl true
  def handle_DATA(_from, _to, _data, %{ip: nil} = s),
    do: {:error, ~c"451 4.3.0 The sending server is not known, try again later", s}

  def handle_DATA(_from, _to, data, s) do
    result = ByMail.take(s.recipients, Map.put(s, :data, data), s.queue)
    s = %{s | envelope: nil, recipients: []}

    case result do
      :ok -> {:ok, ~c"2.0.0 Fax queued", s}
      {:ok, :told} -> {:ok, ~c"2.0.0 Not faxed, the sender is told why by email", s}
      {:error, reply} -> {:error, String.to_charlist(reply), s}
    end
  end

  @impl true
  def handle_RSET(s), do: %{s | envelope: nil, recipients: []}

  @impl true
  def handle_VRFY(_address, s), do: {:error, ~c"252 2.0.0 Not told", s}

  @impl true
  def handle_STARTTLS(s), do: s

  @impl true
  def code_change(_old, s, _extra), do: {:ok, s}

  @impl true
  def terminate(reason, s), do: {:ok, reason, s}
end
