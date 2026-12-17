defmodule QPBX.Migration.CSV do
  @moduledoc """
  Reading a CSV file people filled in by hand or in a spreadsheet: RFC 4180 quoting (commas,
  quotes and line breaks inside quoted fields), CRLF or LF, a byte-order mark, and the semicolon
  that spreadsheets in many countries save with (when the header has no comma). The first row
  names the columns (case and spaces do not matter); blank rows are skipped. Each row comes back
  as `%{line, values}`, `values` keyed by column name with trimmed text.
  """

  @doc """
  `{:ok, rows}` or `{:error, reason}`: `:empty`, `:too_large` (over `max_bytes`),
  `:too_many_rows` (over `max_rows`; the platform's limits), `:not_utf8` (saved in another encoding), `:unclosed_quote`.
  """
  def parse(text, _max_bytes, _max_rows) when not is_binary(text), do: {:error, :empty}

  def parse(text, max_bytes, _max_rows) when byte_size(text) > max_bytes,
    do: {:error, :too_large}

  def parse(text, _max_bytes, max_rows) do
    if String.valid?(text), do: read(text, max_rows), else: {:error, :not_utf8}
  end

  defp read(text, max_rows) do
    text = text |> String.replace_prefix("\uFEFF", "") |> String.replace("\r\n", "\n")
    sep = separator(text)

    case records(text, sep) do
      {:ok, [{header, _} | rows]} -> named(Enum.map(header, &column/1), rows, max_rows)
      {:ok, []} -> {:error, :empty}
      error -> error
    end
  end

  defp named(names, rows, max_rows) do
    rows =
      for {fields, line} <- rows, Enum.any?(fields, &(String.trim(&1) != "")) do
        %{line: line, values: names |> Enum.zip(Enum.map(fields, &String.trim/1)) |> Map.new()}
      end

    if length(rows) > max_rows, do: {:error, :too_many_rows}, else: {:ok, rows}
  end

  defp column(name),
    do: name |> String.trim() |> String.downcase() |> String.replace(~r/\s+/, "_")

  defp separator(text) do
    header = text |> String.split("\n", parts: 2) |> hd()
    if String.contains?(header, ";") and not String.contains?(header, ","), do: ";", else: ","
  end

  # Records with the line each starts on (for the report).
  defp records(text, sep), do: fields(text, sep, "", [], [], 1, 1)

  defp fields("", _sep, field, record, acc, start, _line),
    do:
      {:ok, Enum.reverse(done(field, record, acc, start)) |> Enum.reject(&(&1 == {[""], start}))}

  defp fields("\"" <> rest, sep, "", record, acc, start, line) do
    case quoted(rest, "", line) do
      {:ok, value, rest, line} -> fields(rest, sep, {:quoted, value}, record, acc, start, line)
      :error -> {:error, :unclosed_quote}
    end
  end

  defp fields("\n" <> rest, sep, field, record, acc, start, line),
    do: fields(rest, sep, "", [], done(field, record, acc, start), line + 1, line + 1)

  defp fields(<<c::utf8, rest::binary>>, sep, field, record, acc, start, line) do
    if <<c::utf8>> == sep,
      do: fields(rest, sep, "", [value(field) | record], acc, start, line),
      else: fields(rest, sep, append(field, <<c::utf8>>), record, acc, start, line)
  end

  defp done(field, record, acc, start), do: [{Enum.reverse([value(field) | record]), start} | acc]

  defp value({:quoted, v}), do: v
  defp value(v), do: v

  # Text after a closing quote (before the separator) is kept, as spreadsheets do.
  defp append({:quoted, v}, c), do: {:quoted, v <> c}
  defp append(v, c), do: v <> c

  defp quoted("\"\"" <> rest, acc, line), do: quoted(rest, acc <> "\"", line)
  defp quoted("\"" <> rest, acc, line), do: {:ok, acc, rest, line}
  defp quoted("\n" <> rest, acc, line), do: quoted(rest, acc <> "\n", line + 1)
  defp quoted(<<c::utf8, rest::binary>>, acc, line), do: quoted(rest, acc <> <<c::utf8>>, line)
  defp quoted(_, _acc, _line), do: :error

  @doc "A CSV line from values (quoted when they need it)."
  def line(values), do: Enum.map_join(values, ",", &cell/1) <> "\r\n"

  defp cell(v) do
    v = to_string(v)

    if String.contains?(v, [",", "\"", "\n", ";"]),
      do: "\"" <> String.replace(v, "\"", "\"\"") <> "\"",
      else: v
  end
end
