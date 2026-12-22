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
  attr :test, :any, required: true, doc: "the last test email: :ok, {:error, reason} or nil"
  attr :to, :string, required: true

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
      <.form_actions>
        <.button variant="primary">{gettext("Save")}</.button>
        <.button
          type="button"
          phx-click="test_email"
          id="test-mail"
          class="btn btn-ghost"
          phx-disable-with={gettext("Sending...")}
        >
          {gettext("Send me a test email")}
        </.button>
      </.form_actions>
      <.mail_test_result test={@test} to={@to} />
    </.form>
    """
  end
end
