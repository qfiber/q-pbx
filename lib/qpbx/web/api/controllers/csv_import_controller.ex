defmodule QPBX.Web.Api.CSVImportController do
  @moduledoc """
  Bulk import from CSV (`QPBX.Migration`): the file is the body (`text/csv`, UTF-8, up to 2 MB by default
  and 2,000 rows); `?apply=true` imports, without it a dry run. The reply is the report, a row
  at a time. Extensions are a tenant's; numbers take the platform's columns with a platform key
  and the tenant's with a tenant key. `GET .../import-template` gives a file to fill in.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Migration

  @item %{
    type: "object",
    properties: %{
      kind: %{type: "string", enum: ~w(extension did file)},
      name: %{type: "string"},
      status: %{type: "string", enum: ~w(new exists partial skipped)},
      notes: %{type: "array", items: %{type: "string"}}
    }
  }

  @report %{
    "x-name": "CSVImport",
    type: "object",
    properties: %{items: %{type: "array", items: @item}}
  }

  @apply query("apply", "true to import; otherwise nothing is written", %{type: "boolean"})

  def operation(:extensions),
    do:
      op(
        "Extensions",
        "Import extensions from CSV (the body): a dry run, or with apply=true the import; a report row by row. Columns: " <>
          Enum.join(Migration.csv_columns(:extensions, nil), ", ") <>
          ". An extension already there is left as it is; a row with a value that does not fit is not imported. New SIP passwords and voicemail PINs are in the report, once.",
        "write",
        :tenant,
        params: [@apply],
        body: {:binary, ["text/csv"]},
        response: @report
      )

  def operation(:numbers),
    do:
      op(
        "Numbers",
        "Import numbers from CSV (the body): a dry run, or with apply=true the import. A platform key adds them (columns number, trunk, reseller, company, destination_type, destination); a tenant key points its own (number, destination_type, destination)",
        "write",
        :any,
        params: [@apply],
        body: {:binary, ["text/csv"]},
        response: @report
      )

  def operation(:contacts),
    do:
      op(
        "Contacts",
        "Import the phonebook from CSV (the body): a dry run, or with apply=true the import. Columns: " <>
          Enum.join(Migration.csv_columns(:contacts, nil), ", ") <>
          ". Up to five numbers in one cell, separated by semicolons; a contact already there by the same name takes the row's values.",
        "write",
        :tenant,
        params: [@apply],
        body: {:binary, ["text/csv"]},
        response: @report
      )

  def operation(:contacts_template),
    do:
      op("Contacts", "A CSV template for importing the phonebook", "read", :tenant,
        response: {:binary, "text/csv"}
      )

  def operation(:extensions_template),
    do:
      op("Extensions", "A CSV template for importing extensions", "read", :tenant,
        response: {:binary, "text/csv"}
      )

  def operation(:numbers_template),
    do:
      op("Numbers", "A CSV template for importing numbers (the key's kind)", "read", :any,
        response: {:binary, "text/csv"}
      )

  def extensions(conn, params), do: run(conn, :extensions, params)
  def numbers(conn, params), do: run(conn, :numbers, params)
  def contacts(conn, params), do: run(conn, :contacts, params)
  def contacts_template(conn, _), do: template(conn, :contacts)

  def extensions_template(conn, _), do: template(conn, :extensions)
  def numbers_template(conn, _), do: template(conn, :numbers)

  defp template(conn, kind) do
    conn
    |> put_resp_content_type("text/csv")
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{kind}.csv"))
    |> send_resp(200, Migration.csv_template(kind, scope(conn)))
  end

  defp run(conn, kind, params) do
    with {:ok, text, conn} <- body(conn),
         {:ok, report} <- import(params["apply"] in ["true", true], kind, conn, text) do
      data(conn, %{items: Enum.map(report.items, &Map.take(&1, [:kind, :name, :status, :notes]))})
    else
      {:error, :too_large, conn} -> reply(conn, {:error, :too_large})
      {:error, reason} -> reply(conn, {:error, {:bad_request, message(reason)}})
    end
  end

  defp import(true, kind, conn, text),
    do: Migration.csv_import(kind, scope(conn), text, actor(conn))

  defp import(false, kind, conn, text), do: Migration.csv_dry_run(kind, scope(conn), text)

  defp body(conn) do
    case read_body(conn, length: QPBX.Core.max_upload(:csv)) do
      {:ok, text, conn} -> {:ok, text, conn}
      {:more, _, conn} -> {:error, :too_large, conn}
      {:error, _} -> {:error, :unreadable}
    end
  end

  defp message(:empty), do: "the file is empty"

  defp message(:too_many_rows),
    do: "more than #{QPBX.Core.platform_limits().csv_rows} rows: split the file"

  defp message(:not_utf8), do: "not UTF-8 text: save the file as CSV UTF-8"
  defp message(:unclosed_quote), do: "a quote is opened and never closed"

  defp message(:missing_number_column),
    do: "the first row must name the columns, number among them"

  defp message(:missing_name_column), do: "the first row must name the columns, name among them"
  defp message(_), do: "the file could not be read"
end
