defmodule QPBX.Migration.CSVTest do
  @moduledoc "Reading CSV files as people and spreadsheets write them."
  use ExUnit.Case, async: true
  alias QPBX.Migration.CSV

  defp parse(text), do: CSV.parse(text, 2_000_000, 2_000)

  test "a header and rows; quotes, commas and line breaks inside quotes; line numbers" do
    text =
      "Number,Name,Note\r\n101,\"Levi, Dana\",\"says \"\"hi\"\"\"\r\n\r\n102,Bob,\"two\nlines\"\r\n103,Eve,\r\n"

    assert {:ok, rows} = parse(text)

    assert [
             %{
               line: 2,
               values: %{"number" => "101", "name" => "Levi, Dana", "note" => ~s(says "hi")}
             },
             %{line: 4, values: %{"name" => "Bob", "note" => "two\nlines"}},
             %{line: 6, values: %{"number" => "103", "note" => ""}}
           ] = rows
  end

  test "a byte-order mark, semicolons, spaces in column names, missing cells" do
    assert {:ok, [%{values: v}]} = parse("\uFEFFNumber;Caller ID\n101; +972 3 999 0001 \n")
    assert v == %{"number" => "101", "caller_id" => "+972 3 999 0001"}

    assert {:ok, [%{values: %{"number" => "101"} = v}]} = parse("number,name\n101\n")
    refute Map.has_key?(v, "name")
  end

  test "files that cannot be read" do
    assert parse("") == {:error, :empty}
    assert parse("number\n\"101\n") == {:error, :unclosed_quote}
    assert parse(<<"number\n", 0xE0, 0xE1, "\n">>) == {:error, :not_utf8}
    assert parse(String.duplicate("x", 2_000_001)) == {:error, :too_large}

    many = "number\n" <> Enum.map_join(1..2001, "\n", &to_string/1)
    assert parse(many) == {:error, :too_many_rows}
  end

  test "writing a line quotes what needs it, and reads back" do
    line = CSV.line(["101", "Levi, Dana", ~s(a "b")])
    assert line == ~s(101,"Levi, Dana","a ""b"""\r\n)

    assert {:ok, [%{values: %{"b" => "Levi, Dana", "c" => ~s(a "b")}}]} =
             parse("a,b,c\r\n" <> line)
  end
end
