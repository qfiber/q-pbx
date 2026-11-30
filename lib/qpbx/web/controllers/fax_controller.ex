defmodule QPBX.Web.FaxController do
  @moduledoc """
  A received fax's PDF for the portal: shown in the browser, or downloaded (`?download=1`).
  Admins reach every fax of the tenant, a user those of the boxes that name them (`QPBX.Fax`).
  """
  use QPBX.Web, :controller

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # The content type is fixed (application/pdf), never from the request; nosniff is set.
  def document(conn, %{"id" => id} = params) do
    %{current_scope: scope, current_account: user} = conn.assigns

    case QPBX.Fax.document(scope, user, id) do
      {:ok, pdf} ->
        disposition = if params["download"], do: "attachment", else: "inline"

        conn
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("content-disposition", ~s(#{disposition}; filename="fax-#{id}.pdf"))
        |> put_resp_content_type("application/pdf", nil)
        |> send_resp(200, pdf)

      _ ->
        conn |> put_status(404) |> text("Not found")
    end
  end
end
