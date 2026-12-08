defmodule QPBX.Web.Tenant.MailSettingsLive do
  @moduledoc """
  Tenant admin: the company's own email server (`/app/email`, #17): its server, port, login
  (the password write-only) and sender; a test email to the signed-in admin; removing it sends
  the company's emails through the platform's server again. Saving needs the plan's `smtp`
  feature; without it the page says so and the form is off.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    tid = socket.assigns.current_scope.tenant_id

    {:ok,
     socket
     |> assign(
       page_title: gettext("Email server"),
       in_plan: Core.plan_feature?(Core.get_tenant(tid), "smtp"),
       test: nil
     )
     |> load()}
  end

  defp load(socket) do
    s = Core.mail_settings(socket.assigns.current_scope)
    assign(socket, settings: s, form: to_form(Core.change_mail_settings(s), as: :mail))
  end

  @impl true
  def handle_event("validate", %{"mail" => p}, socket) do
    cs = socket.assigns.settings |> Core.change_mail_settings(p) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs, as: :mail))}
  end

  def handle_event("save", %{"mail" => p}, socket), do: save(socket, p)

  def handle_event("remove", _, socket) do
    save(socket, %{
      "smtp_host" => nil,
      "smtp_port" => nil,
      "smtp_username" => nil,
      "smtp_password" => nil,
      "mail_from" => nil
    })
  end

  def handle_event("test", _, socket) do
    %{current_account: me, current_scope: scope, locale: locale} = socket.assigns

    {:noreply,
     assign(socket, test: QPBX.Notify.send_test_email(me.email, locale, scope.tenant_id))}
  end

  defp save(socket, attrs) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.put_mail_settings(scope, attrs, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved. It applies to the next email."))
         |> assign(test: nil)
         |> load()}

      {:error, :not_in_plan} ->
        {:noreply, put_flash(socket, :error, gettext("Your plan does not include this."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :mail))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Email server")}
        <:subtitle>
          {gettext(
            "Send this company's emails (voicemail, faxes, alerts, sign-up links) through your own mail server, from your own address. Empty: they go through the provider's."
          )}
        </:subtitle>
      </.header>

      <p
        :if={!@in_plan}
        id="mail-not-in-plan"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Your plan does not include your own email server: ask your provider.")}
      </p>

      <.form for={@form} id="mail-form" phx-change="validate" phx-submit="save">
        <.section
          title={gettext("Server")}
          icon="hero-envelope"
          hint={
            gettext(
              "A public address only. With a login the connection must be encrypted (STARTTLS, usually port 587)."
            )
          }
        >
          <p class="text-sm mb-2" id="mail-state">
            <%= if @settings.smtp_host && @in_plan do %>
              <.icon name="hero-check-circle" class="size-4 text-success" />
              {gettext("In use: emails go through %{host}.", host: @settings.smtp_host)}
            <% else %>
              {gettext("Not set: emails go through the provider's server.")}
            <% end %>
          </p>
          <fieldset disabled={!@in_plan}>
            <div class="grid sm:grid-cols-[2fr_1fr] gap-x-4">
              <.input field={@form[:smtp_host]} label={gettext("Server")} dir="ltr" />
              <.input field={@form[:smtp_port]} type="number" label={gettext("Port")} dir="ltr" />
              <.input
                field={@form[:smtp_username]}
                label={gettext("Login (optional)")}
                autocomplete="off"
                dir="ltr"
              />
              <.input
                field={@form[:smtp_password]}
                type="password"
                value=""
                label={
                  if @settings.smtp_password,
                    do: gettext("Password (saved; type to replace)"),
                    else: gettext("Password")
                }
                autocomplete="new-password"
                dir="ltr"
              />
              <.input field={@form[:mail_from]} label={gettext("Sender address")} dir="ltr" />
            </div>
          </fieldset>
        </.section>
        <.form_actions :if={@in_plan}>
          <.button variant="primary" id="save-mail">{gettext("Save")}</.button>
          <.button
            :if={@settings.smtp_host}
            type="button"
            phx-click="test"
            id="test-mail"
            class="btn btn-ghost"
            phx-disable-with={gettext("Sending...")}
          >
            {gettext("Send me a test email")}
          </.button>
          <.button
            :if={@settings.smtp_host}
            type="button"
            phx-click="remove"
            id="remove-mail"
            class="btn btn-ghost text-error"
            data-confirm={gettext("Remove it? Emails go through the provider's server again.")}
          >
            {gettext("Remove")}
          </.button>
        </.form_actions>
        <p :if={@test == :ok} id="test-ok" class="mt-4 text-sm text-success">
          <.icon name="hero-check-circle" class="size-4" />
          {gettext("Sent to %{email}.", email: @current_account.email)}
        </p>
        <p :if={match?({:error, _}, @test)} id="test-error" class="mt-4 text-sm text-error">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {gettext("Not sent: %{reason}", reason: elem(@test, 1))}
        </p>
      </.form>
    </Layouts.app>
    """
  end
end
