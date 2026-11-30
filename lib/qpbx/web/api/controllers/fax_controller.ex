defmodule QPBX.Web.Api.FaxController do
  @moduledoc """
  Fax boxes (`QPBX.Core.FaxBoxes`) and the faxes they received (`QPBX.Fax`), tenant keys. A key
  acts as the tenant: it sees every box's faxes.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.FaxBox
  alias QPBX.Fax.Record

  @box Schemas.of(FaxBox, "FaxBox")
  @box_input Schemas.input(FaxBox, "FaxBoxInput", ~w(name))
  @fax Schemas.of(Record, "Fax")

  def operation(:boxes),
    do:
      op("Fax", "List fax boxes", "read", :tenant, params: Page.params(), response: {:list, @box})

  def operation(:box), do: op("Fax", "Get a fax box", "read", :tenant, response: @box)

  def operation(:create_box),
    do:
      op(
        "Fax",
        "Create a fax box (point a number at it: destination type fax_box)",
        "write",
        :tenant,
        body: @box_input,
        status: 201,
        response: @box
      )

  def operation(:update_box),
    do: op("Fax", "Change a fax box", "write", :tenant, body: @box_input, response: @box)

  def operation(:delete_box), do: op("Fax", "Delete a fax box", "write", :tenant, response: nil)

  def operation(:index),
    do:
      op("Fax", "Received faxes, newest first", "read", :tenant,
        params:
          Page.params() ++
            [
              query("box", "a fax box id"),
              query("status", "received or failed", %{type: "string", enum: ~w(received failed)})
            ],
        response: {:list, @fax}
      )

  def operation(:show), do: op("Fax", "Get a fax", "read", :tenant, response: @fax)

  def operation(:document),
    do:
      op("Fax", "A fax's document (PDF)", "read", :tenant, response: {:binary, "application/pdf"})

  def operation(:delete),
    do: op("Fax", "Remove a fax and its document", "write", :tenant, response: nil)

  def boxes(conn, params), do: paged(conn, Core.list_fax_boxes(scope(conn)), params)
  def box(conn, %{"id" => id}), do: data(conn, Core.get_fax_box!(scope(conn), id))

  def create_box(conn, params) do
    with {:ok, b} <- Core.create_fax_box(scope(conn), params, actor(conn)), do: data(conn, b, 201)
  end

  def update_box(conn, %{"id" => id} = params) do
    b = Core.get_fax_box!(scope(conn), id)

    with {:ok, b} <- Core.update_fax_box(scope(conn), b, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, b)
  end

  def delete_box(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_fax_box(scope(conn), Core.get_fax_box!(scope(conn), id), actor(conn)),
        204
      )

  def index(conn, params),
    do:
      paged(
        conn,
        QPBX.Fax.list(scope(conn), :tenant, Map.take(params, ~w(box status)), limit: 10_000),
        params
      )

  def show(conn, %{"id" => id}), do: reply(conn, QPBX.Fax.get(scope(conn), :tenant, id))

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # The content type is fixed (application/pdf), never from the request.
  def document(conn, %{"id" => id}) do
    case QPBX.Fax.document(scope(conn), :tenant, id) do
      {:ok, pdf} -> conn |> put_resp_content_type("application/pdf", nil) |> send_resp(200, pdf)
      _ -> {:error, :not_found}
    end
  end

  def delete(conn, %{"id" => id}),
    do: reply(conn, QPBX.Fax.delete(scope(conn), id, actor(conn)), 204)

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
