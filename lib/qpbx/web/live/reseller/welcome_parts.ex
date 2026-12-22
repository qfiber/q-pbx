defmodule QPBX.Web.Reseller.WelcomeParts do
  @moduledoc "The reseller onboarding wizard's steps (`QPBX.Web.Reseller.WelcomeLive`)."
  use QPBX.Web, :html
  alias QPBX.Core

  attr :steps, :list, required: true
  attr :step, :string, required: true

  def steps(assigns) do
    ~H"""
    <ol id="welcome-steps" class="flex flex-wrap gap-2 text-sm">
      <li :for={{s, i} <- Enum.with_index(@steps, 1)}>
        <.link
          patch={~p"/reseller/welcome?step=#{s}"}
          class={["badge badge-lg", if(s == @step, do: "badge-primary", else: "badge-ghost")]}
        >
          {i}. {step_name(s)}
        </.link>
      </li>
    </ol>
    """
  end

  defp step_name("name"), do: gettext("Name")
  defp step_name("logo"), do: gettext("Logo")
  defp step_name("address"), do: gettext("Address")
  defp step_name("email"), do: gettext("Email")

  attr :form, :any, required: true

  def name(assigns) do
    ~H"""
    <.form for={@form} id="brand-form" phx-change="validate" phx-submit="save">
      <.section
        title={gettext("Name and support")}
        icon="hero-identification"
        hint={
          gettext("Shown on the sign-in page, in the portal and in emails. Empty: the platform's.")
        }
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

  attr :reseller, :any, required: true
  attr :uploads, :any, required: true

  def logo(assigns) do
    ~H"""
    <.section
      title={gettext("Logo")}
      icon="hero-photo"
      hint={
        gettext(
          "PNG or WebP, 512 KB at most; one for the light theme and one for the dark. Empty: the platform's."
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
              :if={Map.get(@reseller, String.to_existing_atom("logo_" <> theme))}
              src={logo_path(@reseller, theme)}
              alt={gettext("Your logo")}
              class="max-h-12"
            />
            <QPBX.Web.Logo.logo
              :if={!Map.get(@reseller, String.to_existing_atom("logo_" <> theme))}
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

  @doc "Where a reseller's logo is served; its key in the address, so a new one is fetched at once."
  def logo_path(reseller, theme) do
    key = Map.get(reseller, String.to_existing_atom("logo_" <> theme))
    ~p"/brand/#{reseller.id}/#{theme}?v=#{:erlang.phash2(key)}"
  end

  attr :form, :any, required: true
  attr :reseller, :any, required: true
  attr :dns, :any, default: nil

  def address(assigns) do
    assigns = assign(assigns, default: Core.reseller_default_address(assigns.reseller))

    ~H"""
    <.form for={@form} id="brand-form" phx-change="validate" phx-submit="save">
      <.section
        title={gettext("Portal address")}
        icon="hero-globe-alt"
        hint={gettext("Your default address always works. Add a domain of your own if you want one.")}
      >
        <p class="text-sm">
          {gettext("Default address:")}
          <span dir="ltr" class="font-mono" id="default-address">https://{@default}</span>
        </p>
        <div class="max-w-md">
          <.input
            field={@form[:portal_domain]}
            label={gettext("Your own domain")}
            placeholder="portal.example.com"
            dir="ltr"
          />
        </div>
        <div :if={@reseller.portal_domain} class="text-sm space-y-2" id="dns-help">
          <p>
            {gettext("At your DNS provider, add a CNAME record for %{domain} pointing to %{target}.",
              domain: @reseller.portal_domain,
              target: @default
            )}
          </p>
          <p>{gettext("Once it points here, the certificate follows within minutes.")}</p>
          <.button type="button" phx-click="check_dns" id="check-dns" class="btn btn-sm">
            {gettext("Check now")}
          </.button>
          <p :if={@dns} id="dns-state">{dns_text(@dns)}</p>
        </div>
      </.section>
      <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
    </.form>
    """
  end

  defp dns_text(:here), do: gettext("It points here.")
  defp dns_text(:issued), do: gettext("It points here and its certificate is issued.")
  defp dns_text(:none), do: gettext("No DNS record yet.")

  defp dns_text({:elsewhere, ips}),
    do: gettext("It points elsewhere: %{ips}.", ips: Enum.join(ips, ", "))

  attr :form, :any, required: true
  attr :reseller, :any, required: true

  def email(assigns) do
    ~H"""
    <.form for={@form} id="brand-form" phx-change="validate" phx-submit="save">
      <.section
        title={gettext("Email")}
        icon="hero-envelope"
        hint={
          gettext(
            "Your companies' emails leave through your mail server, from your address. Empty: through the platform's, from its address with your product name."
          )
        }
      >
        <div class="grid sm:grid-cols-2 gap-x-4 max-w-2xl">
          <.input field={@form[:smtp_host]} label={gettext("Mail server")} dir="ltr" />
          <.input field={@form[:smtp_port]} type="number" label={gettext("Port")} placeholder="587" />
          <.input field={@form[:smtp_username]} label={gettext("Login")} dir="ltr" autocomplete="off" />
          <.input
            field={@form[:smtp_password]}
            type="password"
            label={gettext("Password")}
            value=""
            placeholder={@reseller.smtp_password && gettext("Saved; type to change")}
            autocomplete="new-password"
          />
          <.input field={@form[:mail_from]} type="email" label={gettext("Sender address")} dir="ltr" />
        </div>
      </.section>
      <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
    </.form>
    """
  end
end
