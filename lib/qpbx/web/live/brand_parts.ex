defmodule QPBX.Web.BrandParts do
  @moduledoc """
  A brand's name and logo forms, shared by the reseller's wizard and the company's brand page.
  """
  use QPBX.Web, :html
  alias QPBX.Web.Logo

  # Twice the 512 KB a logo may be, so a larger one gets its own reason (Core.check_logo/1).
  @upload [accept: ~w(.png .webp), max_entries: 1, max_file_size: 1024 * 1024]

  def allow_logos(socket) do
    socket
    |> Phoenix.LiveView.allow_upload(:logo_light, @upload)
    |> Phoenix.LiveView.allow_upload(:logo_dark, @upload)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The path is LiveView's own temporary upload file.
  @doc "Saves the uploaded logo on `owner` (a reseller or company): `{:ok, owner}` or `{:error, message}`."
  def save_logo(socket, owner, theme) when theme in ~w(light dark) do
    actor = socket.assigns.current_account
    upload = String.to_existing_atom("logo_" <> theme)

    result =
      Phoenix.LiveView.consume_uploaded_entries(socket, upload, fn %{path: path}, _ ->
        {:ok, QPBX.Notify.put_brand_logo(owner, theme, File.read!(path), actor)}
      end)

    case result do
      [{:ok, owner}] -> {:ok, owner}
      [{:error, :too_large}] -> {:error, gettext("A logo can be 512 KB at most.")}
      [{:error, :not_an_image}] -> {:error, gettext("Only PNG or WebP pictures.")}
      [{:error, _}] -> {:error, gettext("The logo could not be saved.")}
      [] -> {:error, gettext("Choose a file first.")}
    end
  end

  @doc "Removes both logos; the owner without them."
  def remove_logos(owner, actor) do
    Enum.reduce(~w(light dark), owner, fn theme, owner ->
      {:ok, owner} = QPBX.Notify.put_brand_logo(owner, theme, nil, actor)
      owner
    end)
  end

  defp logo_key(owner, theme), do: Map.get(owner, String.to_existing_atom("logo_" <> theme))

  attr :form, :any, required: true

  def name(assigns) do
    ~H"""
    <.form for={@form} id="brand-form" phx-change="validate" phx-submit="save">
      <.section
        title={gettext("Name and support")}
        icon="hero-identification"
        hint={gettext("Shown on the sign-in page, in the portal and in emails. Empty: the default.")}
      >
        <div class="grid sm:grid-cols-2 gap-x-4 max-w-2xl">
          <.input field={@form[:product_name]} label={gettext("Product name")} placeholder="Q-PBX" />
          <.input
            field={@form[:support_email]}
            type="email"
            label={gettext("Support email")}
            dir="ltr"
          />
          <.input
            field={@form[:support_url]}
            label={gettext("Support link")}
            placeholder="https://"
            dir="ltr"
          />
        </div>
      </.section>
      <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
    </.form>
    """
  end

  attr :owner, :any, required: true
  attr :uploads, :any, required: true

  def logo(assigns) do
    ~H"""
    <.section
      title={gettext("Logo")}
      icon="hero-photo"
      hint={
        gettext(
          "PNG or WebP, 512 KB at most; one for the light theme and one for the dark, or one alone for both. Not every email program shows WebP. Empty: the default."
        )
      }
    >
      <div class="grid sm:grid-cols-2 gap-6">
        <.form
          :for={theme <- ~w(light dark)}
          for={%{}}
          id={"logo-#{theme}-form"}
          phx-change="validate"
          phx-submit="upload_logo"
        >
          <input type="hidden" name="theme" value={theme} />
          <p class="text-sm font-medium">
            {if theme == "light", do: gettext("Light theme"), else: gettext("Dark theme")}
          </p>
          <div class={[
            "my-2 rounded-box p-4 grid place-items-center h-20",
            theme == "dark" && "bg-neutral"
          ]}>
            <img
              :if={logo_key(@owner, theme)}
              src={Logo.path(%{owner: @owner.id, theme: theme, key: logo_key(@owner, theme)})}
              alt={gettext("Your logo")}
              class="max-h-12"
            />
            <QPBX.Web.Logo.logo
              :if={!logo_key(@owner, theme)}
              class="h-8 w-auto"
            />
          </div>
          <.live_file_input
            upload={@uploads[String.to_existing_atom("logo_" <> theme)]}
            class="file-input file-input-sm"
          />
          <.button class="btn btn-sm mt-2">{gettext("Upload")}</.button>
        </.form>
      </div>
    </.section>
    """
  end
end
