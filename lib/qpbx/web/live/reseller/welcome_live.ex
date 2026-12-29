defmodule QPBX.Web.Reseller.WelcomeLive do
  @moduledoc """
  A reseller admin's onboarding wizard (`/reseller/welcome`): its product name and support
  contacts, its logos, its portal address and the mail server its companies' emails leave
  through. Each step saves by itself and has "Use the platform's", which empties its fields.
  The home page opens here until Finish (or skipping); it stays reachable as Brand and setup. In a cell a
  directory's reseller only reads it, without the address, which leads to the directory.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.{BrandParts, DomainCheck}
  alias QPBX.Web.Reseller.WelcomeParts

  @steps ~w(name logo address email)
  @step_fields %{
    "name" => ~w(product_name support_email support_url),
    "address" => ~w(portal_domain),
    "email" => ~w(smtp_host smtp_port smtp_username smtp_password mail_from)
  }

  @changes ~w(save use_platform upload_logo finish)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Set up your brand"), dns: nil, test: nil)
     |> load(Core.get_reseller!(socket.assigns.current_scope.reseller_id))
     |> managed(@changes, &directorys_reseller?/1)
     |> then(&assign(&1, :read_only, directorys_reseller?(&1)))
     |> then(
       &assign(&1, :steps, if(&1.assigns.read_only, do: @steps -- ["address"], else: @steps))
     )
     |> BrandParts.allow_logos()}
  end

  defp load(socket, r),
    do: assign(socket, reseller: r, form: to_form(Core.change_reseller_brand(r), as: :brand))

  @impl true
  def handle_params(params, _uri, socket) do
    step = if params["step"] in socket.assigns.steps, do: params["step"], else: "name"
    {:noreply, assign(socket, step: step, dns: nil, test: nil)}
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
    %{reseller: r, current_account: actor} = socket.assigns

    {:noreply,
     socket
     |> load(BrandParts.remove_logos(r, actor))
     |> put_flash(:info, gettext("The platform's logo is used."))}
  end

  def handle_event("use_platform", _, socket) do
    fields = Map.fetch!(@step_fields, socket.assigns.step)
    save(socket, Map.new(fields, &{&1, nil}))
  end

  def handle_event("upload_logo", %{"theme" => theme}, socket) do
    case BrandParts.save_logo(socket, socket.assigns.reseller, theme) do
      {:ok, r} -> {:noreply, socket |> load(r) |> put_flash(:info, gettext("Logo saved."))}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("test_email", _, socket) do
    %{reseller: r, current_account: me, locale: locale} = socket.assigns
    {:noreply, assign(socket, test: QPBX.Notify.send_test_email(me.email, locale, r))}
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

  defp save(socket, params) do
    %{reseller: r, current_account: actor} = socket.assigns

    case Core.update_reseller_brand(r, params, actor) do
      {:ok, r} ->
        {:noreply, socket |> load(r) |> assign(test: nil) |> put_flash(:info, gettext("Saved."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :brand))}
    end
  end

  defp next(steps, step) do
    case Enum.drop_while(steps, &(&1 != step)) do
      [_, n | _] -> ~p"/reseller/welcome?step=#{n}"
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, next: next(assigns.steps, assigns.step))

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

      <.directory_note address={@read_only && @managed_by} area="/reseller" />
      <WelcomeParts.steps steps={@steps} step={@step} />

      <fieldset disabled={@read_only}>
        <BrandParts.name :if={@step == "name"} form={@form} />
        <BrandParts.logo :if={@step == "logo"} owner={@reseller} uploads={@uploads} />
        <WelcomeParts.address :if={@step == "address"} form={@form} reseller={@reseller} dns={@dns} />
        <WelcomeParts.email
          :if={@step == "email"}
          form={@form}
          reseller={@reseller}
          test={@test}
          to={@current_account.email}
        />
      </fieldset>

      <div class="flex flex-wrap gap-3 border-t border-base-300 pt-4">
        <.button
          :if={!@read_only}
          type="button"
          phx-click="use_platform"
          id="use-platform"
          class="btn btn-ghost"
        >
          {gettext("Use the platform's")}
        </.button>
        <.link :if={@next} patch={@next} id="welcome-next" class="btn btn-primary">
          {gettext("Next")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.link>
        <.button :if={!@next && !@read_only} variant="primary" phx-click="finish" id="welcome-finish">
          {gettext("Finish")}
        </.button>
        <.button
          :if={@next && !@read_only}
          type="button"
          phx-click="finish"
          id="welcome-skip"
          class="btn btn-ghost"
        >
          {gettext("Skip the rest")}
        </.button>
      </div>
    </Layouts.app>
    """
  end
end
