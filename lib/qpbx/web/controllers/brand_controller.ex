defmodule QPBX.Web.BrandController do
  @moduledoc "A reseller's or company's logo (`/brand/:id/:theme`), public: the sign-in page shows it before anyone signs in."
  use QPBX.Web, :controller
  alias QPBX.Core

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # Only image/png or image/webp, as the bytes' own signature shows (Core.check_logo/1); nosniff.
  def show(conn, %{"id" => id, "theme" => theme}) when theme in ~w(light dark) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %{} = r <- Core.brand_owner(id),
         {:ok, type, bin} <- QPBX.Notify.brand_logo(r, theme) do
      conn
      |> put_resp_content_type(type, nil)
      |> put_resp_header("cache-control", "public, max-age=86400")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, bin)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def show(conn, _params), do: send_resp(conn, 404, "")
end
