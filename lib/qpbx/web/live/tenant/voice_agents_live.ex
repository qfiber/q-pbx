defmodule QPBX.Web.Tenant.VoiceAgentsLive do
  @moduledoc """
  Tenant admin: AI voice agents (#68). The list (`/app/voice-agents`), a new one and one to edit on
  their own pages: its SIP address and login, how the call is protected, and where calls go when it
  does not answer.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.VoiceAgent
  alias QPBX.Web.{DestinationFields, NumberInput}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(DestinationFields.choices(socket.assigns.current_scope))
     |> assign(saved_id: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("AI voice agents"), agent: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %VoiceAgent{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New AI voice agent")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        a = Core.get_voice_agent!(socket.assigns.current_scope, id)
        editing(socket, a, a.name)

      :error ->
        push_navigate(socket, to: ~p"/app/voice-agents")
    end
  end

  # The form never carries the saved password.
  defp editing(socket, a, title),
    do:
      assign(socket,
        page_title: title,
        agent: a,
        form: to_form(Core.change_voice_agent(%{a | password: nil}))
      )

  @impl true
  def handle_event("validate", %{"voice_agent" => params}, socket) do
    cs =
      %{socket.assigns.agent | password: nil}
      |> Core.change_voice_agent(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"voice_agent" => params}, socket) do
    %{current_scope: scope, current_account: actor, agent: a} = socket.assigns
    params = clean(params, socket)

    result =
      if a.id,
        do: Telephony.update_voice_agent(scope, a, params, actor),
        else: Telephony.create_voice_agent(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(voice_agents: Core.list_voice_agents(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/voice-agents")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    a = Core.get_voice_agent!(scope, id)
    {:ok, _} = Core.delete_voice_agent(scope, a, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: a.name))
     |> assign(voice_agents: Core.list_voice_agents(scope))
     |> push_patch(to: ~p"/app/voice-agents")}
  end

  defp clean(params, socket),
    do: NumberInput.normalize(params, socket.assigns.current_scope, ["fallback_number"])

  defp fallback_label(%{fallback_type: nil}), do: gettext("Nowhere (refused)")

  defp fallback_label(%{fallback_type: type}),
    do: Enum.find_value(DestinationFields.kinds(), type, fn {label, t} -> t == type && label end)

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("AI voice agents")}
        <:subtitle>
          {gettext(
            "Outside AI services that answer calls over SIP. Send a number or a menu key to one."
          )}
        </:subtitle>
        <:actions>
          <.link patch={~p"/app/voice-agents/new"} class="btn btn-primary" id="new-voice-agent">
            <.icon name="hero-plus" class="size-4" /> {gettext("New AI voice agent")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="voice-agents"
        rows={@voice_agents}
        search={&"#{&1.name} #{&1.host}"}
        placeholder={gettext("Search AI voice agents")}
        empty={gettext("No AI voice agents yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/voice-agents/#{&1.id}")}
      >
        <:col :let={a} label={gettext("AI voice agent")}>
          <span class="font-semibold">{a.name}</span>
        </:col>
        <:col :let={a} label={gettext("SIP address")}>
          <span dir="ltr" class="break-all">{a.sip_user}@{a.host}</span>
        </:col>
        <:col :let={a} label={gettext("When it does not answer")}>{fallback_label(a)}</:col>
        <:action :let={a}>
          <.link
            phx-click="delete"
            phx-value-id={a.id}
            id={"delete-#{a.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: a.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/voice-agents"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("All AI voice agents")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="voice-agent-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("AI voice agent")} icon="hero-sparkles">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:answer_seconds]}
                type="number"
                min="3"
                max="60"
                label={gettext("Seconds to wait for an answer")}
              />
            </div>
          </.section>

          <.section title={gettext("Its SIP address")} icon="hero-globe-alt">
            <p class="text-sm text-base-content/70 mb-2">
              {gettext(
                "From the service's instructions: the part before the @ is the user, the part after it the host."
              )}
            </p>
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:sip_user]} label={gettext("SIP user")} dir="ltr" required />
              <.input field={@form[:host]} label={gettext("Host")} dir="ltr" required />
              <.input
                field={@form[:transport]}
                type="select"
                label={gettext("Transport")}
                options={[{gettext("TLS (encrypted)"), "tls"}, {"TCP", "tcp"}, {"UDP", "udp"}]}
              />
              <.input
                field={@form[:port]}
                type="number"
                min="1"
                max="65535"
                label={gettext("Port (empty: the usual one)")}
              />
              <.input
                field={@form[:srtp]}
                type="checkbox"
                label={gettext("Require encrypted audio (SRTP)")}
              />
            </div>
          </.section>

          <.section title={gettext("Login")} icon="hero-key">
            <p class="text-sm text-base-content/70 mb-2">
              {gettext("Only if the service asks for one.")}
            </p>
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:username]}
                label={gettext("Username")}
                dir="ltr"
                autocomplete="off"
              />
              <.input
                field={@form[:password]}
                type="password"
                label={
                  if @agent.password,
                    do: gettext("Password (empty: keep)"),
                    else: gettext("Password")
                }
                dir="ltr"
                autocomplete="new-password"
              />
            </div>
          </.section>

          <.section title={gettext("When it does not answer")} icon="hero-arrow-uturn-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="fallback"
                  label={gettext("Then the call goes to")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  time_conditions={@time_conditions}
                  ivrs={@ivrs}
                  announcements={@announcements}
                  voice_agents={@voice_agents}
                  fax_boxes={@fax_boxes}
                  conferences={@conferences}
                  queues={@queues}
                />
              </div>
            </div>
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
