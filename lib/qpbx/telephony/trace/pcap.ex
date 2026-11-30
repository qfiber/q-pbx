defmodule QPBX.Telephony.Trace.Pcap do
  @moduledoc """
  A pcap file (LINKTYPE_RAW: IPv4 or IPv6 packets) of SIP messages, each one UDP packet from
  its source to its destination at its time, for Wireshark or a carrier's support. Messages
  that came over TCP or TLS are written as UDP too: the SIP is what matters. Pure.
  """
  import Bitwise

  @doc "`messages`: `[{%{at, src, dst}, text}]`."
  def build(messages) do
    header = <<0xA1B2C3D4::32, 2::16, 4::16, 0::32, 0::32, 65_535::32, 101::32>>
    IO.iodata_to_binary([header | Enum.map(messages, &packet/1)])
  end

  defp packet({m, text}) do
    {sip, sp} = split(m.src)
    {dip, dp} = split(m.dst)
    udp = <<sp::16, dp::16, byte_size(text) + 8::16, 0::16, text::binary>>
    ip = ip_packet(sip, dip, udp)
    us = DateTime.to_unix(m.at, :microsecond)
    [<<div(us, 1_000_000)::32, rem(us, 1_000_000)::32, byte_size(ip)::32, byte_size(ip)::32>>, ip]
  end

  defp ip_packet({_, _, _, _} = s, {_, _, _, _} = d, udp) do
    len = 20 + byte_size(udp)
    head = <<0x45, 0, len::16, 0::16, 0x4000::16, 64, 17, 0::16, ip4(s)::binary, ip4(d)::binary>>
    <<a::binary-10, _::16, b::binary>> = head
    <<a::binary, checksum(head)::16, b::binary, udp::binary>>
  end

  defp ip_packet(s, d, udp) do
    s = ip6(s)
    d = ip6(d)
    <<6::4, 0::8, 0::20, byte_size(udp)::16, 17, 64, s::binary, d::binary, udp::binary>>
  end

  # "ip:port" or "[ip6]:port"; an address that is not one (masked) becomes 0.0.0.0.
  defp split("[" <> rest) do
    [ip, port] = String.split(rest, "]:")
    {parse(ip), String.to_integer(port)}
  end

  defp split(ep) do
    case String.split(ep, ":") do
      [ip, port] -> {parse(ip), String.to_integer(port)}
      [ip] -> {parse(ip), 0}
    end
  rescue
    _ -> {{0, 0, 0, 0}, 0}
  end

  defp parse(ip) do
    case :inet.parse_address(String.to_charlist(ip)) do
      {:ok, addr} -> addr
      _ -> {0, 0, 0, 0}
    end
  end

  defp ip4({a, b, c, d}), do: <<a, b, c, d>>
  defp ip6({_, _, _, _} = v4), do: <<0::80, 0xFFFF::16, ip4(v4)::binary>>
  defp ip6(t), do: for(x <- Tuple.to_list(t), into: <<>>, do: <<x::16>>)

  defp checksum(bin) do
    sum = for(<<w::16 <- bin>>, reduce: 0, do: (acc -> acc + w))
    sum = (sum &&& 0xFFFF) + (sum >>> 16)
    sum = (sum &&& 0xFFFF) + (sum >>> 16)
    bxor(sum, 0xFFFF)
  end
end
