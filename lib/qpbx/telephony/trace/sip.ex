defmodule QPBX.Telephony.Trace.Sip do
  @moduledoc """
  Just enough SIP for the trace (`QPBX.Telephony.Trace.Collector`): a message's first line,
  Call-ID, CSeq, the hosts it names (request URI, From, To) and Q-PBX's tenant header; and
  `redact/1`, which removes what must not be stored (digest responses, nonces, SRTP keys,
  Q-PBX's own headers). Pure.
  """

  @doc """
  `%{method, status, reason, call_id, cseq, cseq_method, hosts, from_user, tenant}` or `:error`
  (`method` nil for a response, `status` nil for a request).
  """
  def parse(payload) when is_binary(payload) do
    [head | _] = String.split(payload, ~r/\r?\n\r?\n/, parts: 2)
    [first | lines] = String.split(head, ~r/\r?\n/)
    headers = headers(lines)

    with call_id when is_binary(call_id) <- headers["call-id"],
         {:ok, line} <- first_line(first) do
      {cseq, cseq_method} = cseq(headers["cseq"])

      Map.merge(line, %{
        call_id: call_id,
        cseq: cseq,
        cseq_method: cseq_method,
        hosts:
          Enum.reject([line[:ruri_host], host(headers["from"]), host(headers["to"])], &is_nil/1),
        from_user: user(headers["from"]),
        tenant: headers["x-qpbx-tenant"]
      })
      |> Map.delete(:ruri_host)
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  defp first_line("SIP/2.0 " <> rest) do
    case Integer.parse(rest) do
      {code, reason} -> {:ok, %{method: nil, status: code, reason: String.trim(reason)}}
      :error -> :error
    end
  end

  defp first_line(line) do
    case String.split(line, " ") do
      [method, uri, "SIP/2.0"] ->
        {:ok, %{method: method, status: nil, reason: nil, ruri_host: host(uri)}}

      _ ->
        :error
    end
  end

  # Header names in lower case (compact forms expanded); the first value of each.
  @compact %{"i" => "call-id", "f" => "from", "t" => "to", "v" => "via", "m" => "contact"}

  defp headers(lines) do
    Enum.reduce(lines, %{}, fn line, acc ->
      case String.split(line, ":", parts: 2) do
        [name, value] ->
          name = String.downcase(String.trim(name))
          Map.put_new(acc, Map.get(@compact, name, name), String.trim(value))

        _ ->
          acc
      end
    end)
  end

  defp cseq(nil), do: {nil, nil}

  defp cseq(value) do
    case String.split(value, " ", trim: true) do
      [n, method] -> {n, method}
      _ -> {value, nil}
    end
  end

  # The user part of a SIP URI (a device's login in its From).
  defp user(nil), do: nil

  defp user(value) do
    case Regex.run(~r/sips?:([^@;>\s:]+)@/i, value) do
      [_, u] -> String.slice(URI.decode(u), 0, 100)
      _ -> nil
    end
  end

  # The host of a SIP URI (inside <> or bare).
  defp host(nil), do: nil

  defp host(value) do
    case Regex.run(~r/sips?:(?:[^@;>\s]*@)?(\[[^\]]+\]|[^:;>\s]+)/i, value) do
      [_, h] -> String.downcase(h)
      _ -> nil
    end
  end

  @doc """
  The message as it is stored: digest `response`, `nonce`, `cnonce` and `opaque` values
  replaced in Authorization and Proxy-Authorization (the user name, realm and URI stay: they
  explain a refused login), challenges' nonces too, `X-QPBX-*` headers removed, and SDES keys
  in the body (`a=crypto:... inline:<key>`) replaced.
  """
  def redact(payload) do
    {head, body} =
      case String.split(payload, ~r/\r?\n\r?\n/, parts: 2) do
        [h, b] -> {h, b}
        [h] -> {h, nil}
      end

    head =
      head
      |> String.split(~r/\r?\n/)
      |> Enum.reject(&String.match?(&1, ~r/\AX-QPBX-/i))
      |> Enum.map_join("\r\n", &redact_line/1)

    if body,
      do: head <> "\r\n\r\n" <> Regex.replace(~r/\binline:[A-Za-z0-9+\/=]+/i, body, "inline:…"),
      else: head
  end

  defp redact_line(line) do
    if String.match?(line, ~r/\A(Proxy-)?(Authorization|Authenticate|WWW-Authenticate)\s*:/i),
      do: Regex.replace(~r/\b(response|nonce|cnonce|opaque)="[^"]*"/i, line, ~s(\\1="…")),
      else: line
  end
end
