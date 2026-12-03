defmodule QPBX.Core.IP do
  @moduledoc """
  IP addresses and prefixes, IPv4 and IPv6, for every area: parsing typed text (strict: no
  shorthand like `127.1`, no zone like `%eth0`), canonical prefixes and range checks.
  """
  import Bitwise

  @doc "An address as text into a tuple (surrounding spaces ignored): `{:ok, ip}` or `:error`."
  def parse(text) when is_binary(text) do
    trimmed = String.trim(text)

    if String.contains?(trimmed, "%"),
      do: :error,
      else: :inet.parse_strict_address(String.to_charlist(trimmed)) |> ok_or_error()
  end

  def parse(_), do: :error

  @doc "True when `text` is an IP address (strict)."
  def address?(text), do: match?({:ok, _}, parse(text))

  @doc "An address tuple as text; anything else (text, nil) passes through."
  def to_string(ip) when is_tuple(ip), do: ip |> :inet.ntoa() |> List.to_string()
  def to_string(other), do: other

  @doc """
  An address or prefix as canonical text (host bits cleared, one address without `/len`):
  `{:ok, canonical, :v4 | :v6, prefix_len}` or `:error`.
  """
  def parse_cidr(text) do
    with {:ok, net, fam, len} <- network(text) do
      bits = bits(net)
      shown = net |> to_int() |> band(mask(len, bits)) |> from_int(fam) |> __MODULE__.to_string()
      {:ok, if(len == bits, do: shown, else: "#{shown}/#{len}"), fam, len}
    end
  end

  @doc "Whether the address tuple `ip` lies in `cidr` (text, canonical or not; malformed: false)."
  def in_cidr?(ip, cidr) when is_tuple(ip) do
    case network(cidr) do
      {:ok, net, _fam, len} -> in_range?(ip, {net, len})
      :error -> false
    end
  end

  @doc "Whether `ip` lies in `{network_tuple, prefix_len}`; another family never does."
  def in_range?(ip, {net, len}) when tuple_size(ip) == tuple_size(net) do
    m = mask(len, bits(ip))
    band(to_int(ip), m) == band(to_int(net), m)
  end

  def in_range?(_ip, _range), do: false

  defp network(text) when is_binary(text) do
    with [addr | rest] when length(rest) <= 1 <- String.split(String.trim(text), "/"),
         {:ok, ip} <- parse(addr),
         {:ok, len} <- prefix_len(rest, bits(ip)) do
      {:ok, ip, family(ip), len}
    else
      _ -> :error
    end
  end

  defp network(_), do: :error

  defp ok_or_error({:ok, ip}), do: {:ok, ip}
  defp ok_or_error(_), do: :error

  defp family(ip) when tuple_size(ip) == 4, do: :v4
  defp family(_), do: :v6

  defp bits(ip) when tuple_size(ip) == 4, do: 32
  defp bits(_), do: 128

  defp prefix_len([], bits), do: {:ok, bits}

  defp prefix_len([len], bits) do
    case Integer.parse(len) do
      {n, ""} when n >= 0 and n <= bits -> {:ok, n}
      _ -> :error
    end
  end

  defp mask(len, bits), do: (1 <<< bits) - (1 <<< (bits - len))

  defp to_int({a, b, c, d}), do: a <<< 24 ||| b <<< 16 ||| c <<< 8 ||| d
  defp to_int(t), do: t |> Tuple.to_list() |> Enum.reduce(0, &(&2 <<< 16 ||| &1))

  defp from_int(n, :v4), do: {n >>> 24 &&& 255, n >>> 16 &&& 255, n >>> 8 &&& 255, n &&& 255}

  defp from_int(n, :v6),
    do: for(i <- 7..0//-1, do: n >>> (i * 16) &&& 0xFFFF) |> List.to_tuple()
end
