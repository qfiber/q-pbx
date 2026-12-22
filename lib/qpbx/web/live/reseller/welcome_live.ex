defmodule QPBX.Web.Reseller.WelcomeLive do
  @moduledoc """
  A reseller admin's onboarding wizard (`/reseller/welcome`): its product name and support
  contacts, its logos, its portal address and the mail server its companies' emails leave
  through. Each step saves by itself and has "Use the platform's", which empties its fields.
  The home page opens here until Finish (or skipping); it stays reachable as Brand and setup.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.Reseller.{DomainCheck, WelcomeParts}

  @steps ~w(name logo address email)
  # Twice the 512 KB a logo may be, so a larger one gets its own reason (Core.check_logo/1).
  @logo_upload [accept: ~w(.png .webp), max_entries: 1, max_file_size: 1024 * 1024]
  @step_fields %{
    "name" => ~w(product_name support_email support_url),
    "address" => ~w(portal_domain),
    "email" => ~w(smtp_host smtp_port smtp_username smtp_password mail_from)
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Set up your brand"), steps: @steps, dns: nil)
     |> load(Core.get_reseller!(socket.assigns.current_scope.reseller_id))
     |> allow_upload(:logo_light, @logo_upload)
     |> allow_upload(:logo_dark, @logo_upload)}
  end

  defp load(socket, r),
    do: assign(socket, reseller: r, form: to_form(Core.change_reseller_brand(r), as: :brand))

  @impl true
  def handle_params(params, _uri, socket) do
    step = if params["step"] in @steps, do: params["step"], else: "name"
    {:noreply, assign(socket, step: step, dns: nil)}
  end

  @impl true
  def handle_event("validate", %{"brand" => p}, socket) do
    cs = socket.assigns.reseller |> Core.change_reseller_brand(p) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs, as: :brand))}
  end

  def handle_event("validate", _, socket), do: {:noreply, socket}

  def handle_event("save", %{"brand" => p}, socket), do: save(socket, p)

  # The step's fields emptied: the platform's name, address or mail server again.
  def handle_event("use_platform", _, %{assigns: %{step: "logo"}} = socket) do
    socket = Enum.reduce(~w(light dark), socket, &put_logo(&2, &1, nil))
    {:noreply, put_flash(socket, :info, gettext("The platform's logo is used."))}
  end

  def handle_event("use_platform", _, socket) do
    fields = Map.fetch!(@step_fields, socket.assigns.step)
    save(socket, Map.new(fields, &{&1, nil}))
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The path is LiveView's own temporary upload file.
  def handle_event("upload_logo", %{"theme" => theme}, socket) when theme in ~w(light dark) do
    %{reseller: r, current_account: actor} = socket.assigns

    result =
      consume_uploaded_entries(socket, String.to_existing_atom("logo_" <> theme), fn %{path: path},
                                                                                     _ ->
        {:ok, QPBX.Notify.put_brand_logo(r, theme, File.read!(path), actor)}
      end)

    case result do
      [{:ok, r}] ->
        {:noreply, socket |> load(r) |> put_flash(:info, gettext("Logo saved."))}

      [{:error, :too_large}] ->
        {:noreply, put_flash(socket, :error, gettext("A logo can be 512 KB at most."))}

      [{:error, :not_an_image}] ->
        {:noreply, put_flash(socket, :error, gettext("Only PNG or WebP pictures."))}

      [{:error, _}] ->
        {:noreply, put_flash(socket, :error, gettext("The logo could not be saved."))}

      [] ->
        {:noreply, put_flash(socket, :error, gettext("Choose a file first."))}
    end
  end

  def handle_event("check_dns", _, socket) do
    r = socket.assigns.reseller

    {:noreply,
     assign(socket, dns: DomainCheck.state(r.portal_domain || Core.reseller_default_address(r)))}
  end

  def handle_event("finish", _, socket) do
    %{reseller: r, current_account: actor} = socket.assigns
    {:ok, _} = Core.finish_reseller_onboarding(r, actor)
    {:noreply, push_navigate(socket, to: ~p"/reseller")}
  end

  defp put_logo(socket, theme, nil) do
    %{reseller: r, current_account: actor} = socket.assigns
    {:ok, r} = QPBX.Notify.put_brand_logo(r, theme, nil, actor)
    load(socket, r)
  end

  defp save(socket, params) do
    %{reseller: r, current_account: actor} = socket.assigns

    case Core.update_reseller_brand(r, params, actor) do
      {:ok, r} ->
        {:noreply, socket |> load(r) |> put_flash(:info, gettext("Saved."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :brand))}
    end
  end

  defp next(step) do
    case Enum.drop_while(@steps, &(&1 != step)) do
      [_, n | _] -> ~p"/reseller/welcome?step=#{n}"
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, next: next(assigns.step))

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Set up your brand")}
        <:subtitle>
          {gettext(
            "What your customers see. Each step saves by itself, and each can use the platform's instead."
          )}
        </:subtitle>
      </.header>

      <WelcomeParts.steps steps={@steps} step={@step} />

      <WelcomeParts.name :if={@step == "name"} form={@form} />
      <WelcomeParts.logo :if={@step == "logo"} reseller={@reseller} uploads={@uploads} />
      <WelcomeParts.address :if={@step == "address"} form={@form} reseller={@reseller} dns={@dns} />
      <WelcomeParts.email :if={@step == "email"} form={@form} reseller={@reseller} />

      <div class="flex flex-wrap gap-3 border-t border-base-300 pt-4">
        <.button type="button" phx-click="use_platform" id="use-platform" class="btn btn-ghost">
          {gettext("Use the platform's")}
        </.button>
        <.link :if={@next} patch={@next} id="welcome-next" class="btn btn-primary">
          {gettext("Next")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.link>
        <.button :if={!@next} variant="primary" phx-click="finish" id="welcome-finish">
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
