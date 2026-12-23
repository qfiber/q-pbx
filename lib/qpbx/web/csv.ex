defmodule QPBX.Web.CSV do
  @moduledoc "CSV lines for the portal's and the API's exports (RFC 4180)."

  @doc "One row: texts, numbers, amounts, times (ISO 8601) and nil (empty)."
  def line(cells), do: Enum.map_join(cells, ",", &(&1 |> value() |> cell())) <> "\r\n"

  @doc "Sends a report's `{name, rows}` (the first row its columns) as a file named for its days."
  @spec send_report(Plug.Conn.t(), {String.t(), [list]}, map) :: Plug.Conn.t()
  def send_report(conn, {name, rows}, %{from: from, to: to}),
    do: send_rows(conn, "#{name}-#{from}-#{to}.csv", rows)

  @doc "Sends `rows` (the first row its columns) as a CSV file, never kept by a cache."
  @spec send_rows(Plug.Conn.t(), String.t(), [list]) :: Plug.Conn.t()
  def send_rows(conn, filename, rows) do
    conn
    |> Plug.Conn.put_resp_header("cache-control", "private, no-store")
    |> Phoenix.Controller.send_download({:binary, Enum.map_join(rows, &line/1)},
      filename: filename,
      content_type: "text/csv"
    )
  end

  defp value(nil), do: ""
  defp value(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp value(%Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp value(v), do: to_string(v)

  # A text starting with = + - @ (a spreadsheet formula) gets a leading quote, except plain
  # numbers such as +447700900123.
  defp cell(v) do
    v =
      if Regex.match?(~r/\A[=+\-@\t\r]/, v) and not Regex.match?(~r/\A[+-]?\d+(\.\d+)?\z/, v),
        do: "'" <> v,
        else: v

    if String.contains?(v, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(v, "\"", "\"\"") <> "\"",
      else: v
  end
end
