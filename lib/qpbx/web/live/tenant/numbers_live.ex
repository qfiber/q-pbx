defmodule QPBX.Web.Tenant.NumbersLive do
  @moduledoc "Tenant admin: where calls to each of the tenant's phone numbers go, and their hold music."
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Numbers
  alias QPBX.Web.{DestinationFields, NumberInput}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(DestinationFields.choices(scope))
     |> assign(
       page_title: gettext("Numbers"),
       rule: Core.number_rule(scope),
       prompts: Telephony.list_prompts(scope)
     )
     |> load()}
  end

  defp load(socket) do
    dids = Core.list_dids(socket.assigns.current_scope)

    forms =
      Map.new(
        dids,
        &{&1.id, to_form(Core.change_did_destination(&1), as: "did", id: "did-#{&1.id}")}
      )

    assign(socket, dids: dids, forms: forms)
  end

  @impl true
  # The form shows the fields of the kind picked (an extension, or a number to dial).
  def handle_event("pick", %{"id" => id, "did" => params}, socket) do
    did = Enum.find(socket.assigns.dids, &(&1.id == id))
    params = Map.update(params, "destination_type", nil, &blank_to_nil/1)
    form = to_form(Core.change_did_destination(did, params), as: "did", id: "did-#{id}")
    {:noreply, assign(socket, forms: Map.put(socket.assigns.forms, id, form))}
  end

  def handle_event("save", %{"id" => id, "did" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    did = Enum.find(socket.assigns.dids, &(&1.id == id))

    params =
      params
      |> Map.update("destination_type", nil, &blank_to_nil/1)
      |> NumberInput.normalize(scope, ["destination_number"])

    case Core.set_did_destination(scope, did, params, actor) do
      {:ok, did} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("%{number} saved.", number: Numbers.display(did.number, socket.assigns.rule))
         )
         |> load()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply,
         assign(socket,
           forms:
             Map.put(
               socket.assigns.forms,
               id,
               to_form(Map.put(cs, :action, :update), as: "did", id: "did-#{id}")
             )
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Numbers")}
        <:subtitle>
          {gettext(
            "Your phone numbers and where their calls go. The platform adds and removes numbers."
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/numbers/import"} class="btn btn-sm" id="csv-import">
            <.icon name="hero-arrow-up-tray" class="size-4" /> {gettext("Import from CSV")}
          </.link>
        </:actions>
      </.header>

      <div
        :if={@dids == []}
        id="no-numbers"
        class="rounded-[12px] border border-dashed border-hairline bg-base-100/60 px-6 py-10 text-center text-sm text-muted"
      >
        <.icon name="hero-hashtag" class="size-6 mx-auto mb-2 opacity-60" />
        {gettext("No numbers yet.")}
      </div>

      <div
        :for={did <- @dids}
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3"
        id={"number-#{did.id}"}
      >
        <div class="flex flex-wrap items-center gap-3">
          <span class="size-9 shrink-0 rounded-[8px] grid place-items-center bg-accent-pale text-secondary">
            <.icon name="hero-phone-arrow-down-left" class="size-5" />
          </span>
          <span class="text-lg font-semibold tabular-nums" dir="ltr">
            {Numbers.display(did.number, @rule)}
          </span>
          <.chip :if={did.alias_of_id} tone={:warm}>{gettext("Backup number")}</.chip>
          <.link
            :if={!did.alias_of_id}
            navigate={~p"/app/numbers/#{did.id}/flow"}
            class="btn btn-ghost btn-sm ms-auto"
            id={"flow-#{did.id}"}
          >
            <.icon name="hero-share" class="size-4" /> {gettext("Call flow")}
          </.link>
        </div>
        <p :if={did.alias_of_id} class="text-sm text-muted">
          {gettext(
            "Backup number: calls to it go where its main number goes. Ask the main number's carrier to forward to it when this PBX does not answer."
          )}
        </p>
        <.form
          :if={!did.alias_of_id}
          for={@forms[did.id]}
          phx-submit="save"
          phx-change="pick"
          phx-value-id={did.id}
          id={"did-form-#{did.id}"}
        >
          <div class="grid sm:grid-cols-[1fr_1fr_1fr_1fr_auto] gap-x-4 items-end">
            <DestinationFields.fields
              form={@forms[did.id]}
              label={gettext("Calls go to")}
              extensions={@extensions}
              ring_groups={@ring_groups}
              time_conditions={@time_conditions}
              ivrs={@ivrs}
              fax_boxes={@fax_boxes}
              conferences={@conferences}
              announcements={@announcements}
              voice_agents={@voice_agents}
              queues={@queues}
            />
            <.input
              field={@forms[did.id][:hold_prompt_id]}
              type="select"
              label={gettext("Hold music")}
              options={QPBX.Web.Tenant.PromptsLive.hold_choices(@prompts)}
            />
            <.button variant="primary" class="mb-2">{gettext("Save")}</.button>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
