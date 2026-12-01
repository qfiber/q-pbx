defmodule QPBX.Migration.FreePBX.Sql do
  @moduledoc """
  Reads the rows of a MySQL dump's `INSERT INTO `table` VALUES (...),(...);` statements (as
  FreePBX writes them in its backups): strings with MySQL's backslash escapes, numbers, NULL.
  `rows(sql, table)` gives each row as a list of values (strings, integers or nil).
  """

  def rows(sql, table) do
    marker = "INSERT INTO `#{table}` VALUES"

    sql
    |> String.split(marker)
    |> Enum.drop(1)
    |> Enum.flat_map(&tuples(&1, []))
  end

  # Tuples until the statement's closing semicolon.
  defp tuples(<<c, rest::binary>>, acc) when c in [?\s, ?\n, ?\r, ?\t, ?,], do: tuples(rest, acc)

  defp tuples(<<"(", rest::binary>>, acc) do
    {row, rest} = values(rest, [])
    tuples(rest, [row | acc])
  end

  defp tuples(_rest, acc), do: Enum.reverse(acc)

  defp values(<<c, rest::binary>>, acc) when c in [?\s, ?\n, ?\r, ?\t, ?,], do: values(rest, acc)
  defp values(<<")", rest::binary>>, acc), do: {Enum.reverse(acc), rest}

  defp values(<<"'", rest::binary>>, acc) do
    {s, rest} = string(rest, [])
    values(rest, [s | acc])
  end

  defp values(<<"NULL", rest::binary>>, acc), do: values(rest, [nil | acc])

  defp values(bin, acc) do
    [num, rest] = Regex.run(~r/\A(-?[0-9.eE+]+)(.*)\z/s, bin, capture: :all_but_first)

    value =
      case Integer.parse(num) do
        {n, ""} -> n
        _ -> num
      end

    values(rest, [value | acc])
  end

  @escapes %{?0 => <<0>>, ?n => "\n", ?r => "\r", ?t => "\t", ?Z => <<26>>, ?b => "\b"}

  defp string(<<"\\", c, rest::binary>>, acc),
    do: string(rest, [Map.get(@escapes, c, <<c>>) | acc])

  defp string(<<"''", rest::binary>>, acc), do: string(rest, ["'" | acc])

  defp string(<<"'", rest::binary>>, acc),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp string(<<c::utf8, rest::binary>>, acc), do: string(rest, [<<c::utf8>> | acc])
  defp string(<<c, rest::binary>>, acc), do: string(rest, [<<c>> | acc])
end
