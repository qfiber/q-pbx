defmodule QPBX.Web.Tenant.FaxBoxesLive do
  @moduledoc """
  Tenant admin: fax boxes (`/app/fax-boxes`, `/new`, `/:id`; `QPBX.Core.FaxBoxes`). A box gets
  the faxes of the numbers pointed at it (Numbers page), emails each as a PDF to its
  recipients, and shows them to the tenant's admins and to the users it names; old faxes go
  after its retention. The senders a box allows can fax by email from it (`QPBX.Fax.mail_domain/1`,
  shown where this server takes mail). The plan must include fax for calls to reach it.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.FaxBox

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    tenant = Core.get_tenant!(socket.assigns.current_scope.tenant_id)

    {:ok,
     assign(socket,
       page_title: gettext("Fax boxes"),
       users: Core.list_users(scope),
       fax_plan: Core.plan_feature?(tenant, "fax"),
       mail_domain: QPBX.Fax.mail_domain(tenant)
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    assign(socket, boxes: Core.list_fax_boxes(scope), dids: Core.list_dids(scope))
  end

  @impl true
  def handle_params(params, _uri, socket) do
    box =
      case {socket.assigns.live_action, params["id"]} do
        {:edit, id} -> Core.get_fax_box!(socket.assigns.current_scope, id)
        {:new, _} -> %FaxBox{}
        _ -> nil
      end

    {:noreply, assign(socket, box: box, form: box && form(box, %{}))}
  end

  defp form(box, params) do
    params =
      params
      |> Map.update("email_recipients", nil, &lines/1)
      |> Map.update("allowed_senders", nil, &lines/1)

    params =
      Map.update(
        params,
        "user_ids",
        nil,
        &(&1 |> List.wrap() |> Enum.reject(fn id -> id == "" end))
      )

    params = params |> Map.reject(fn {_, v} -> is_nil(v) end)
    to_form(Core.change_fax_box(box, params), as: :box)
  end

  defp lines(text) when is_binary(text), do: String.split(text, ~r/[\s,;]+/, trim: true)
  defp lines(list), do: list

  @impl true
  def handle_event("validate", %{"box" => params}, socket),
    do:
      {:noreply,
       assign(socket, form: form(socket.assigns.box, params) |> Map.put(:action, :validate))}

  def handle_event("save", %{"box" => params}, socket) do
    %{current_scope: scope, current_account: actor, box: box} = socket.assigns

    params =
      params
      |> Map.update("email_recipients", [], &lines/1)
      # Not on the page when this server takes no mail: what is saved stays.
      |> Map.replace_lazy("allowed_senders", &lines/1)
      |> Map.put_new("user_ids", [])
      |> Map.update!("user_ids", &(&1 |> List.wrap() |> Enum.reject(fn id -> id == "" end)))

    result =
      if box.id,
        do: Core.update_fax_box(scope, box, params, actor),
        else: Core.create_fax_box(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Fax box %{name} saved.", name: saved.name))
         |> load()
         |> push_patch(to: ~p"/app/fax-boxes")}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :insert), as: :box))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, b} = Core.delete_fax_box(scope, Core.get_fax_box!(scope, id), actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("Fax box %{name} removed.", name: b.name))
     |> load()}
  end

  defp numbers(dids, box),
    do:
      for(d <- dids, d.destination_type == "fax_box" and d.destination_id == box.id, do: d.number)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Fax boxes")}
        <:subtitle>
          {gettext(
            "Point a number at a fax box: its faxes arrive here as PDF, by email and in the fax inbox."
          )}
        </:subtitle>
        <:actions :if={is_nil(@box)}>
          <.link patch={~p"/app/fax-boxes/new"} class="btn btn-primary btn-sm" id="new-box">
            <.icon name="hero-plus" class="size-4" /> {gettext("New fax box")}
          </.link>
        </:actions>
      </.header>

      <p
        :if={!@fax_plan}
        class="rounded-[10px] p-3 mb-4 text-sm bg-warm-pale text-warm-ink"
        id="no-fax-plan"
      >
        {gettext("Your plan does not include fax: calls to a fax box are refused until it does.")}
      </p>

      <.form
        :if={@form}
        for={@form}
        id="box-form"
        phx-change="validate"
        phx-submit="save"
        class="max-w-2xl"
      >
        <.section title={gettext("Fax box")} icon="hero-printer">
          <.input field={@form[:name]} label={gettext("Name")} placeholder={gettext("e.g. Accounts")} />
          <.input
            type="textarea"
            name="box[email_recipients]"
            id="box_email_recipients"
            value={Enum.join(List.wrap(@form[:email_recipients].value), "\n")}
            label={gettext("Email each fax to (one address a line)")}
            errors={Enum.map(@form[:email_recipients].errors, &translate_error/1)}
          />
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input
              field={@form[:retry_attempts]}
              type="number"
              label={gettext("Tries when sending")}
            />
            <.input
              field={@form[:retry_minutes]}
              type="number"
              label={gettext("Minutes between tries")}
            />
          </div>
          <.input
            field={@form[:retention_days]}
            type="number"
            label={gettext("Keep faxes for (days; empty: until removed)")}
          />
          <div class="fieldset mb-2">
            <span class="label mb-1">{gettext("Who else sees its faxes (admins always do)")}</span>
            <input type="hidden" name="box[user_ids][]" value="" />
            <label :for={u <- @users} class="flex items-center gap-2 text-sm py-0.5">
              <input
                type="checkbox"
                name="box[user_ids][]"
                value={u.id}
                checked={u.id in List.wrap(@form[:user_ids].value)}
                class="checkbox checkbox-sm"
              />
              {u.name} <span class="text-muted text-xs">{u.email}</span>
            </label>
          </div>
        </.section>
        <.section :if={@mail_domain} title={gettext("Send faxes by email")} icon="hero-envelope">
          <p class="text-sm text-muted mb-3">
            {gettext(
              "The people below can email a PDF, TIFF or images to the fax number at this address. The fax goes out from this box, and they get an email when it is sent."
            )}
          </p>
          <p class="mb-3 text-sm font-mono wrap-anywhere" id="fax-address">
            <bdi dir="ltr">+442079460123@{@mail_domain}</bdi>
          </p>
          <.input
            type="textarea"
            name="box[allowed_senders]"
            id="box_allowed_senders"
            value={Enum.join(List.wrap(@form[:allowed_senders].value), "\n")}
            label={gettext("Who may send (one address a line, or a whole domain as @company.com)")}
            errors={Enum.map(@form[:allowed_senders].errors, &translate_error/1)}
          />
          <p class="text-xs text-muted">
            {gettext(
              "Email is only taken when the sender's mail domain proves it is theirs (SPF or DKIM), as company mail and the large mail services do. On a mail domain you share with others, rely on this only if its provider lets nobody send as someone else."
            )}
          </p>
        </.section>
        <.form_actions>
          <.link patch={~p"/app/fax-boxes"} class="btn btn-ghost">{gettext("Cancel")}</.link>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>

      <div :if={is_nil(@form)} class="space-y-3" id="boxes">
        <p :if={@boxes == []} class="text-sm text-muted">{gettext("No fax boxes yet.")}</p>
        <div
          :for={b <- @boxes}
          class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 flex flex-wrap items-center gap-3"
          id={"box-#{b.id}"}
        >
          <span class="size-9 rounded-[8px] grid place-items-center bg-accent-pale text-secondary">
            <.icon name="hero-printer" class="size-5" />
          </span>
          <div class="min-w-0 flex-1">
            <p class="font-semibold">{b.name}</p>
            <p class="text-xs text-muted" dir="auto">
              {case numbers(@dids, b) do
                [] -> gettext("No number points here yet (Numbers page).")
                ns -> gettext("Numbers: %{numbers}", numbers: Enum.join(ns, ", "))
              end} · {if b.email_recipients == [],
                do: gettext("not emailed"),
                else: gettext("emailed to %{emails}", emails: Enum.join(b.email_recipients, ", "))}
              <span :if={@mail_domain && b.allowed_senders != []}>
                · {gettext("sends by email for %{senders}",
                  senders: Enum.join(b.allowed_senders, ", ")
                )}
              </span>
            </p>
          </div>
          <.link patch={~p"/app/fax-boxes/#{b.id}"} class="btn btn-ghost btn-sm">
            <.icon name="hero-pencil-square" class="size-4" /> {gettext("Edit")}
          </.link>
          <button
            type="button"
            phx-click="delete"
            phx-value-id={b.id}
            class="btn btn-ghost btn-sm text-error"
            data-confirm={
              gettext("Remove fax box %{name}? Numbers pointing here will refuse calls.",
                name: b.name
              )
            }
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
