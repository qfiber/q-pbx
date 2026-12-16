defmodule QPBX.Web.Tenant.IvrsLive do
  @moduledoc """
  Tenant admin: IVR menus. The list (`/app/ivrs`), a new one and one to edit on their own
  pages: the greeting (an uploaded prompt or a system one), the keys and where each goes,
  direct dial to extensions, how long to wait and how many tries, and where the call goes
  when nobody presses a key or the keys are wrong.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Ivr
  alias QPBX.Web.{DestinationFields, NumberInput}
  alias QPBX.Web.Tenant.PromptsLive

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(DestinationFields.choices(scope))
     |> assign(
       prompts: Telephony.list_prompts(scope),
       saved_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("IVR menus"), ivr: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Ivr{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New IVR menu")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        ivr = Core.get_ivr!(socket.assigns.current_scope, id)
        editing(socket, ivr, ivr.name)

      :error ->
        push_navigate(socket, to: ~p"/app/ivrs")
    end
  end

  defp editing(socket, ivr, title),
    do:
      assign(socket,
        page_title: title,
        ivr: ivr,
        greeting: greeting_value(ivr.prompt_id, ivr.system_prompt),
        invalid_greeting: greeting_value(ivr.invalid_prompt_id, ivr.invalid_system_prompt),
        form: to_form(Core.change_ivr(ivr))
      )

  @impl true
  def handle_event("validate", %{"ivr" => params}, socket) do
    cs =
      socket.assigns.ivr |> Core.change_ivr(clean(params, socket)) |> Map.put(:action, :validate)

    {:noreply,
     assign(socket,
       form: to_form(cs),
       greeting: params["greeting"] || "",
       invalid_greeting: params["invalid_greeting"] || ""
     )}
  end

  def handle_event("save", %{"ivr" => params}, socket) do
    %{current_scope: scope, current_account: actor, ivr: ivr} = socket.assigns
    attrs = clean(params, socket)

    result =
      if ivr.id,
        do: Core.update_ivr(scope, ivr, attrs, actor),
        else: Core.create_ivr(scope, attrs, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(
           ivrs: Core.list_ivrs(scope),
           fax_boxes: Core.list_fax_boxes(scope),
           saved_id: saved.id
         )
         |> push_patch(to: ~p"/app/ivrs")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    ivr = Core.get_ivr!(scope, id)
    {:ok, _} = Core.delete_ivr(scope, ivr, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: ivr.name))
     |> push_patch(to: ~p"/app/ivrs")}
  end

  # The greeting picker is one select ("p:<prompt id>" or "s:<system path>"); options'
  # outside numbers may be typed the local way.
  defp clean(params, socket) do
    scope = socket.assigns.current_scope

    {prompt_id, system} = split_greeting(params["greeting"])
    {invalid_id, invalid_system} = split_greeting(params["invalid_greeting"])

    options =
      Map.new(params["options"] || %{}, fn {k, o} ->
        {k, NumberInput.normalize(o, scope, ["number"])}
      end)

    params
    |> Map.drop(["greeting", "invalid_greeting"])
    |> Map.merge(%{
      "prompt_id" => prompt_id,
      "system_prompt" => system,
      "invalid_prompt_id" => invalid_id,
      "invalid_system_prompt" => invalid_system,
      "options" => options
    })
    |> NumberInput.normalize(scope, ["timeout_number", "invalid_number"])
  end

  defp split_greeting("p:" <> id), do: {id, ""}
  defp split_greeting("s:" <> path), do: {"", path}
  defp split_greeting(_), do: {"", ""}

  defp greeting_value(id, _path) when is_binary(id), do: "p:" <> id
  defp greeting_value(_id, path) when is_binary(path), do: "s:" <> path
  defp greeting_value(_id, _path), do: ""

  defp greetings(prompts, none) do
    [
      {none, ""},
      {gettext("Your prompts"), Enum.map(prompts, &{&1.name, "p:" <> &1.id})},
      {gettext("System prompts"),
       for(
         {path, key} <- Telephony.system_prompts(),
         do: {PromptsLive.system_label(key), "s:" <> path}
       )}
    ]
  end

  defp key_label("*"), do: "*"
  defp key_label("#"), do: "#"
  defp key_label(k), do: k

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("IVR menus")}
        <:subtitle>
          {gettext("A greeting, then callers press a key to choose where to go.")}
        </:subtitle>
        <:actions>
          <.link patch={~p"/app/ivrs/new"} class="btn btn-primary" id="new-ivr">
            <.icon name="hero-plus" class="size-4" /> {gettext("New IVR menu")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="ivrs"
        rows={@ivrs}
        search={& &1.name}
        placeholder={gettext("Search IVR menus")}
        empty={gettext("No IVR menus yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/ivrs/#{&1.id}")}
      >
        <:col :let={ivr} label={gettext("IVR menu")}>
          <span class="font-semibold">{ivr.name}</span>
        </:col>
        <:col :let={ivr} label={gettext("Keys")}>
          <span dir="ltr" class="tabular-nums">
            {Enum.map_join(ivr.options, " ", &key_label(&1.key))}
          </span>
          <.chip :if={ivr.direct_dial} tone={:plain}>{gettext("Direct dial")}</.chip>
        </:col>
        <:action :let={ivr}>
          <.link
            phx-click="delete"
            phx-value-id={ivr.id}
            id={"delete-#{ivr.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: ivr.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        others: Enum.reject(assigns.ivrs, &(&1.id == assigns.ivr.id)),
        keys: Ivr.keys()
      )

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/ivrs"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All IVR menus")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="ivr-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("IVR menu")} icon="hero-squares-2x2">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                name="ivr[greeting]"
                id="ivr_greeting"
                value={@greeting}
                type="select"
                label={gettext("Greeting")}
                options={greetings(@prompts, gettext("None (silence)"))}
                errors={Enum.map(@form[:prompt_id].errors, &translate_error/1)}
              />
              <.input
                name="ivr[invalid_greeting]"
                id="ivr_invalid_greeting"
                value={@invalid_greeting}
                type="select"
                label={gettext("Wrong-key message")}
                options={greetings(@prompts, gettext("“That was an invalid entry” (built in)"))}
                errors={Enum.map(@form[:invalid_prompt_id].errors, &translate_error/1)}
              />
              <.input
                field={@form[:timeout_seconds]}
                type="number"
                min="1"
                max="30"
                label={gettext("Wait for a key (seconds)")}
              />
              <.input
                field={@form[:attempts]}
                type="number"
                min="1"
                max="5"
                label={gettext("Times the menu plays before giving up")}
              />
              <.input
                field={@form[:connect_with]}
                type="select"
                label={gettext("While a key's destination rings")}
                options={[
                  {gettext("A ring tone"), "ring"},
                  {gettext("The hold music (set on the prompts page)"), "music"}
                ]}
              />
              <.input
                field={@form[:direct_dial]}
                type="checkbox"
                label={gettext("Callers may dial an extension's number")}
              />
            </div>
          </.section>

          <.section
            title={gettext("Keys")}
            icon="hero-hashtag"
            hint={
              gettext(
                "For a menu inside this one, create that menu first, then choose “An IVR menu” for a key."
              )
            }
          >
            <p
              :for={msg <- Enum.map(@form[:options].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
            <.inputs_for :let={o} field={@form[:options]}>
              <input type="hidden" name="ivr[options_sort][]" value={o.index} />
              <div class="grid sm:grid-cols-[6rem_1fr_1fr_auto] gap-x-4 items-end border-b border-base-200 pb-2 mb-2">
                <.input
                  field={o[:key]}
                  type="select"
                  label={gettext("Key")}
                  options={Enum.map(@keys, &{&1, &1})}
                />
                <DestinationFields.fields
                  form={o}
                  prefix=""
                  label={gettext("Goes to")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  time_conditions={@time_conditions}
                  ivrs={@others}
                  conferences={@conferences}
                  announcements={@announcements}
                  voice_agents={@voice_agents}
                  queues={@queues}
                />
                <label class="label cursor-pointer gap-2 mb-2">
                  <input
                    type="checkbox"
                    name="ivr[options_drop][]"
                    value={o.index}
                    class="checkbox checkbox-sm"
                  />
                  {gettext("Remove")}
                </label>
                <div class="sm:col-span-4">
                  <.input
                    field={o[:opt_out]}
                    type="checkbox"
                    label={gettext("Reach does not call this person again")}
                  />
                </div>
              </div>
            </.inputs_for>
            <input type="hidden" name="ivr[options_drop][]" />
            <button
              type="button"
              name="ivr[options_sort][]"
              value="new"
              phx-click={JS.dispatch("change")}
              class="btn btn-sm"
              id="add-option"
            >
              <.icon name="hero-plus" class="size-4" /> {gettext("Add a key")}
            </button>
          </.section>

          <.section
            title={gettext("When nothing works")}
            icon="hero-arrow-uturn-right"
            hint={
              gettext(
                "No key, or a wrong key: the menu plays again (a wrong key hears the wrong-key message first). After the last time, the call goes here."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="timeout"
                  label={gettext("No key pressed")}
                  nowhere={gettext("Say goodbye and hang up")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  time_conditions={@time_conditions}
                  ivrs={@others}
                  conferences={@conferences}
                  announcements={@announcements}
                  voice_agents={@voice_agents}
                  queues={@queues}
                />
              </div>
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="invalid"
                  label={gettext("Wrong keys")}
                  nowhere={gettext("Say goodbye and hang up")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  time_conditions={@time_conditions}
                  ivrs={@others}
                  conferences={@conferences}
                  announcements={@announcements}
                  voice_agents={@voice_agents}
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
