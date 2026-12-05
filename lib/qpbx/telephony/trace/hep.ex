defmodule QPBX.Telephony.Trace.Hep do
  @moduledoc """
  HEP version 3 (the Homer encapsulation Kamailio's `siptrace` sends): the addresses, ports,
  transport, time and payload of one captured SIP message. Pure; `encode/1` is for tests.
  """
  @doc """
  `{:ok, %{src, dst, proto, at, payload}}` (`src`/`dst` as `"ip:port"`, `at` a UTC
  DateTime with microseconds) or `:error`.
  """
  def decode(<<"HEP3", len::16, rest::binary>>) when byte_size(rest) >= len - 6 do
    chunks = chunks(binary_part(rest, 0, len - 6), %{})

    with %{src_ip: s, dst_ip: d, src_port: sp, dst_port: dp, payload: p} <- chunks,
         sec when is_integer(sec) <- chunks[:sec] do
      at = DateTime.from_unix!(sec * 1_000_000 + (chunks[:usec] || 0), :microsecond)

      {:ok,
       %{
         src: endpoint(s, sp),
         dst: endpoint(d, dp),
         proto: proto(chunks[:proto]),
         at: at,
         payload: p
       }}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def decode(_), do: :error

  defp chunks(<<_vendor::16, type::16, len::16, rest::binary>>, acc) when len >= 6 do
    size = len - 6
    <<value::binary-size(size), rest::binary>> = rest
    chunks(rest, put(acc, type, value))
  end

  defp chunks(_, acc), do: acc

  defp put(acc, 2, <<p>>), do: Map.put(acc, :proto, p)
  defp put(acc, 3, <<a, b, c, d>>), do: Map.put(acc, :src_ip, {a, b, c, d})
  defp put(acc, 4, <<a, b, c, d>>), do: Map.put(acc, :dst_ip, {a, b, c, d})
  defp put(acc, 5, <<ip::binary-16>>), do: Map.put(acc, :src_ip, ip6(ip))
  defp put(acc, 6, <<ip::binary-16>>), do: Map.put(acc, :dst_ip, ip6(ip))
  defp put(acc, 7, <<port::16>>), do: Map.put(acc, :src_port, port)
  defp put(acc, 8, <<port::16>>), do: Map.put(acc, :dst_port, port)
  defp put(acc, 9, <<sec::32>>), do: Map.put(acc, :sec, sec)
  defp put(acc, 10, <<usec::32>>), do: Map.put(acc, :usec, usec)
  defp put(acc, 15, payload), do: Map.put(acc, :payload, payload)
  defp put(acc, _type, _value), do: acc

  defp ip6(<<a::16, b::16, c::16, d::16, e::16, f::16, g::16, h::16>>),
    do: {a, b, c, d, e, f, g, h}

  defp endpoint({_, _, _, _} = ip, port), do: "#{:inet.ntoa(ip)}:#{port}"
  defp endpoint(ip, port), do: "[#{:inet.ntoa(ip)}]:#{port}"

  # IP protocol numbers, and 22 for TLS (Kamailio's siptrace; checked on a TLS connection).
  defp proto(6), do: "tcp"
  defp proto(22), do: "tls"
  defp proto(17), do: "udp"
  defp proto(132), do: "sctp"
  defp proto(_), do: "udp"

  @doc false
  # A HEP3 packet for tests: `src`/`dst` as {ip tuple, port}, IPv4, UDP.
  def encode(%{src: {sip, sp}, dst: {dip, dp}, at: %DateTime{} = at, payload: payload} = m) do
    us = DateTime.to_unix(at, :microsecond)

    body =
      [
        chunk(1, <<2>>),
        chunk(2, <<Map.get(m, :proto, 17)>>),
        chunk(3, ip4(sip)),
        chunk(4, ip4(dip)),
        chunk(7, <<sp::16>>),
        chunk(8, <<dp::16>>),
        chunk(9, <<div(us, 1_000_000)::32>>),
        chunk(10, <<rem(us, 1_000_000)::32>>),
        chunk(11, <<1>>),
        chunk(15, payload)
      ]
      |> IO.iodata_to_binary()

    <<"HEP3", byte_size(body) + 6::16, body::binary>>
  end

  defp chunk(type, value), do: <<0::16, type::16, byte_size(value) + 6::16, value::binary>>
  defp ip4({a, b, c, d}), do: <<a, b, c, d>>
end
