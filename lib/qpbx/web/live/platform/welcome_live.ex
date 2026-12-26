defmodule QPBX.Web.Platform.WelcomeLive do
  @moduledoc """
  Platform admin: the welcome steps. The terms first (each admin, again when they change), then
  the server's settings the installer no longer asks for: region and language, email, the recording of
  emergency calls, backups, updates and sign-in security. Each step saves by itself; Finish (or skipping) stops the
  dashboard from opening here.
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Platform.SettingsParts
  import QPBX.Web.Platform.EmailSettingsParts
  alias QPBX.Core
  alias QPBX.Web.NumberRuleFields
  alias QPBX.Web.Platform.{SettingsForms, WelcomeParts}

  @steps ~w(terms region email emergency backups updates security)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Welcome"), steps: @steps)
     |> SettingsForms.mount()
     |> load_rule()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    step = if params["step"] in @steps, do: params["step"], else: "terms"
    accepted? = Core.terms_accepted?(socket.assigns.current_account)
    {:noreply, assign(socket, step: if(accepted?, do: step, else: "terms"), accepted: accepted?)}
  end

  defp load_rule(socket) do
    rule = Core.number_rule(socket.assigns.current_scope)
    assign(socket, rule_form: NumberRuleFields.to_form(Core.change_number_rule(rule)))
  end

  @impl true
  def handle_event("accept", %{"agree" => "true"}, socket) do
    {:ok, admin} = Core.accept_terms(socket.assigns.current_account)
    finished? = Core.platform_settings().welcome_finished_at != nil

    {:noreply,
     socket
     |> assign(current_account: admin)
     |> push_navigate(to: if(finished?, do: ~p"/platform", else: next("terms")))}
  end

  def handle_event("accept", _, socket),
    do: {:noreply, put_flash(socket, :error, gettext("Tick the box to accept the terms."))}

  # Nothing else before the terms: the page shows only them, and its events are refused too.
  def handle_event(_event, _params, %{assigns: %{accepted: false}} = socket),
    do: {:noreply, push_patch(socket, to: ~p"/platform/welcome")}

  def handle_event("finish", _, socket) do
    {:ok, _} = Core.finish_welcome(socket.assigns.current_account)
    {:noreply, push_navigate(socket, to: ~p"/platform")}
  end

  def handle_event("pick_country", params, socket) do
    rule = Core.number_rule(socket.assigns.current_scope)
    {:noreply, assign(socket, rule_form: NumberRuleFields.picked(rule, params))}
  end

  def handle_event("save_rule", %{"rule" => params}, socket) do
    %{current_scope: scope, current_account: admin} = socket.assigns

    case Core.put_number_rule(scope, NumberRuleFields.params(params), admin) do
      {:error, :directory} ->
        {:noreply, socket |> set_by_directory() |> load_rule()}

      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load_rule()}

      {:error, cs} ->
        {:noreply,
         assign(socket, rule_form: NumberRuleFields.to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event(event, params, socket), do: SettingsForms.handle_event(event, params, socket)

  defp next(step) do
    case Enum.drop_while(@steps, &(&1 != step)) do
      [_, n | _] -> ~p"/platform/welcome?step=#{n}"
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, next: next(assigns.step))

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Welcome to Q-PBX")}
        <:subtitle>
          {gettext(
            "A few steps to set up this server. Each one saves by itself; skip any and come back from Settings."
          )}
        </:subtitle>
      </.header>

      <WelcomeParts.steps steps={@steps} step={@step} accepted={@accepted} />

      <WelcomeParts.terms :if={@step == "terms"} accepted={@accepted} />

      <div :if={@step == "region"} class="space-y-6">
        <.directory_note address={@managed_by} refusal={@directory_refusal} />
        <.form for={@rule_form} id="rule-form" phx-submit="save_rule">
          <.section
            title={gettext("Country and number format")}
            icon="hero-globe-alt"
            hint={gettext("How numbers are dialled and the ring tone; companies can set their own.")}
          >
            <fieldset disabled={@managed_by != nil}>
              <NumberRuleFields.fields form={@rule_form} special={false} />
            </fieldset>
          </.section>
          <.form_actions :if={!@managed_by}>
            <.button variant="primary">{gettext("Save")}</.button>
          </.form_actions>
        </.form>
        <.defaults_form defaults_form={@defaults_form} managed_by={@managed_by} />
      </div>

      <.email_form
        :if={@step == "email"}
        email_form={@email_form}
        settings={@settings}
        installation={@installation}
        test_to={@test_to}
        test_result={@test_result}
      />

      <.recording_form :if={@step == "emergency"} recording_form={@recording_form} />

      <WelcomeParts.backups :if={@step == "backups"} account={@current_account} />

      <.update_form :if={@step == "updates"} update_form={@update_form} release={@release} />

      <div :if={@step == "security"} class="space-y-6">
        <WelcomeParts.security />
        <.captcha_form
          captcha_form={@captcha_form}
          captcha_default={@captcha_default}
          settings={@settings}
        />
      </div>

      <div :if={@accepted} class="flex flex-wrap gap-3 border-t border-base-300 pt-4">
        <.link :if={@next} patch={@next} id="welcome-next" class="btn btn-primary">
          {gettext("Next")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.link>
        <.button
          :if={!@next}
          variant="primary"
          phx-click="finish"
          id="welcome-finish"
        >
          {gettext("Finish")}
        </.button>
        <.button :if={@next} type="button" phx-click="finish" id="welcome-skip" class="btn btn-ghost">
          {gettext("Skip the rest")}
        </.button>
      </div>
    </Layouts.app>
    """
  end
end
