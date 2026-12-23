defmodule QPBX.Web.Api.FreePBXImportController do
  @moduledoc """
  Importing a FreePBX backup (`create`), a FusionPBX domain's export (`fusionpbx`, written by
  `priv/migration/fusionpbx-export.sh`) or a 3CX 20 backup (`threecx`) into a tenant (platform
  keys, `QPBX.Migration`): the file is the body (`application/gzip`, 3CX's `application/zip`; up
  to 200 MB by default); `?apply=true` imports, without it a dry run.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core

  @item %{
    type: "object",
    properties: %{
      kind: %{
        type: "string",
        enum:
          ~w(prompt extension ring_group ivr announcement holiday time_condition queue conference
             paging did inbound_rule blocked contact parking trunk route dial_rule device other)
      },
      name: %{type: "string"},
      status: %{type: "string", enum: ~w(new exists partial skipped)},
      notes: %{type: "array", items: %{type: "string"}}
    }
  }

  def operation(:create),
    do:
      op(
        "Organizations",
        "Import a FreePBX 15-17 backup (the body) into the tenant: a dry run, or with apply=true the import; the report item by item",
        "admin",
        :platform,
        params: [
          query("apply", "true to import; otherwise nothing is written", %{type: "boolean"})
        ],
        body: {:binary, ["application/gzip"]},
        response: %{
          "x-name": "FreePBXImport",
          type: "object",
          properties: %{items: %{type: "array", items: @item}}
        }
      )

  def operation(:fusionpbx),
    do:
      op(
        "Organizations",
        "Import one FusionPBX domain's export (the body, from priv/migration/fusionpbx-export.sh) into the tenant: a dry run, or with apply=true the import; the report item by item",
        "admin",
        :platform,
        params: [
          query("apply", "true to import; otherwise nothing is written", %{type: "boolean"})
        ],
        body: {:binary, ["application/gzip"]},
        response: %{
          "x-name": "FusionPBXImport",
          type: "object",
          properties: %{items: %{type: "array", items: @item}}
        }
      )

  def operation(:threecx),
    do:
      op(
        "Organizations",
        "Import a 3CX version 20 backup made without a password (the body) into the tenant: a dry run, or with apply=true the import; the report item by item",
        "admin",
        :platform,
        params: [
          query("apply", "true to import; otherwise nothing is written", %{type: "boolean"})
        ],
        body: {:binary, ["application/zip"]},
        response: %{
          "x-name": "ThreeCXImport",
          type: "object",
          properties: %{items: %{type: "array", items: @item}}
        }
      )

  def create(conn, params), do: receive_file(conn, params, :freepbx)
  def fusionpbx(conn, params), do: receive_file(conn, params, :fusionpbx)
  def threecx(conn, params), do: receive_file(conn, params, :threecx)

  # sobelow_skip ["Traversal.FileModule"]
  # The body goes to a fresh name in the temporary folder, deleted after.
  defp receive_file(conn, %{"id" => id} = params, source) do
    tenant = Core.get_tenant!(id)
    scope = %Core.Scope{kind: :tenant, tenant_id: tenant.id}
    path = Path.join(System.tmp_dir!(), "import-#{Ecto.UUID.generate()}")

    try do
      with {:ok, conn} <- body_to(conn, path, Core.max_upload(:backup)),
           {:ok, report} <-
             run(source, params["apply"] in ["true", true], scope, path, actor(conn)) do
        data(conn, %{
          items: Enum.map(report.items, &Map.take(&1, [:kind, :name, :status, :notes]))
        })
      else
        {:error, :too_large, conn} ->
          reply(conn, {:error, :too_large})

        {:error, :legacy_backup} ->
          reply(
            conn,
            {:error,
             {:bad_request,
              "a backup from FreePBX 13 or 14: restore it on FreePBX 15 or later, back it up there and import that"}}
          )

        {:error, reason} ->
          reply(
            conn,
            {:error,
             {:bad_request, "not a #{what(source)} this importer reads: #{inspect(reason)}"}}
          )
      end
    after
      File.rm(path)
    end
  end

  defp run(:freepbx, true, scope, path, actor),
    do: QPBX.Migration.freepbx_import(scope, path, actor)

  defp run(:freepbx, false, scope, path, _actor), do: QPBX.Migration.freepbx_dry_run(scope, path)

  defp run(:fusionpbx, true, scope, path, actor),
    do: QPBX.Migration.fusionpbx_import(scope, path, actor)

  defp run(:fusionpbx, false, scope, path, _actor),
    do: QPBX.Migration.fusionpbx_dry_run(scope, path)

  defp run(:threecx, true, scope, path, actor),
    do: QPBX.Migration.threecx_import(scope, path, actor)

  defp run(:threecx, false, scope, path, _actor), do: QPBX.Migration.threecx_dry_run(scope, path)

  defp what(:freepbx), do: "FreePBX backup"
  defp what(:fusionpbx), do: "FusionPBX export"
  defp what(:threecx), do: "3CX backup"

  # sobelow_skip ["Traversal.FileModule"]
  # The path is the fresh temporary name create/2 chose.
  defp body_to(conn, path, left) do
    case read_body(conn, length: 1_000_000) do
      {:ok, chunk, conn} ->
        with :ok <- File.write(path, chunk, [:append]), do: {:ok, conn}

      {:more, chunk, conn} when byte_size(chunk) <= left ->
        with :ok <- File.write(path, chunk, [:append]),
             do: body_to(conn, path, left - byte_size(chunk))

      {:more, _, conn} ->
        {:error, :too_large, conn}

      {:error, _} ->
        {:error, :unreadable}
    end
  end
end
