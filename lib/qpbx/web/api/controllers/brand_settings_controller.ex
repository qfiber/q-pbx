defmodule QPBX.Web.Api.BrandSettingsController do
  @moduledoc """
  A company's own brand (tenant keys, `QPBX.Core.Brands`): name, support contacts, logos. Changing
  it needs the plan's `branding` feature (422 `not_in_plan` without it).
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core

  @tag "Brand"
  @text Map.new(~w(product_name support_email support_url)a, &{&1, %{type: ["string", "null"]}})
  @out %{
    "x-name": "Brand",
    type: "object",
    properties:
      Map.merge(@text, %{
        logo_light: %{type: "boolean", description: "A logo for the light theme is set"},
        logo_dark: %{type: "boolean", description: "A logo for the dark theme is set"}
      })
  }

  def operation(:show), do: op(@tag, "The company's own brand", "read", :tenant, response: @out)

  def operation(:update),
    do:
      op(@tag, "Change it (null: the provider's; support_url https only)", "write", :tenant,
        body: %{"x-name": "BrandInput", type: "object", properties: @text},
        response: @out
      )

  def operation(:put_logo),
    do:
      op(
        @tag,
        "Upload the logo for the light or dark theme (PNG or WebP, 512 KB at most)",
        "write",
        :tenant,
        body: {:binary, ["image/png", "image/webp"]},
        response: @out
      )

  def operation(:delete_logo),
    do: op(@tag, "Remove the logo of a theme", "write", :tenant, response: @out)

  def show(conn, _), do: data(conn, view(tenant(conn)))

  def update(conn, params) do
    with {:ok, t} <- Core.update_tenant_brand(tenant(conn), params, actor(conn)),
         do: data(conn, view(t))
  end

  def put_logo(conn, %{"theme" => theme}), do: put_brand_logo(conn, tenant(conn), theme, &view/1)

  def delete_logo(conn, %{"theme" => theme}) when theme in ~w(light dark) do
    with {:ok, t} <- QPBX.Notify.put_brand_logo(tenant(conn), theme, nil, actor(conn)),
         do: data(conn, view(t))
  end

  def delete_logo(conn, _), do: reply(conn, nil)

  defp tenant(conn), do: Core.my_tenant(scope(conn))

  defp view(t),
    do:
      t
      |> Map.take(~w(product_name support_email support_url)a)
      |> Map.merge(%{logo_light: t.logo_light != nil, logo_dark: t.logo_dark != nil})
end
