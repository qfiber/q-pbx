defmodule QPBX.Web.Platform.ResellersLive do
  @moduledoc """
  Platform admin: resellers (`/platform/resellers`), a new one (`/new`) or one (`/:id`): its
  name, slug (fixed once made), the plans it may give its companies, its limits over all of them,
  its companies, and deleting it (refused while it has companies). A company is put under a
  reseller on the company's page.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.Reseller

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       assign(socket, page_title: gettext("Resellers"), plans: Core.list_plans()) |> load_rows()}

  defp load_rows(socket),
    do:
      assign(socket,
        rows: for({r, n} <- Core.list_resellers(), do: %{id: r.id, reseller: r, count: n})
      )

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:noreply, editing(socket, Core.get_reseller!(id))}
      :error -> {:noreply, push_navigate(socket, to: ~p"/platform/resellers")}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, editing(socket, %Reseller{})}

  defp editing(socket, r) do
    assign(socket,
      reseller: r,
      tenants: if(r.id, do: Core.reseller_tenants(r), else: []),
      admins: if(r.id, do: Core.list_reseller_admins(r), else: []),
      admin_form: to_form(Core.change_reseller_admin(), as: :admin),
      form: to_form(Core.change_reseller(r))
    )
  end

  @impl true
  def handle_event("validate", %{"reseller" => p}, socket) do
    cs = socket.assigns.reseller |> Core.change_reseller(params(p)) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"reseller" => p}, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    result =
      if r.id,
        do: Core.update_reseller(r, params(p), actor),
        else: Core.create_reseller(params(p), actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Reseller %{name} saved.", name: saved.name))
         |> load_rows()
         |> push_patch(to: ~p"/platform/resellers/#{saved.id}")}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event(action, _, socket) when action in ~w(suspend resume) do
    %{reseller: r, current_account: actor} = socket.assigns
    {:ok, r} = apply(Core, String.to_existing_atom(action), [r, actor])
    {:noreply, socket |> editing(r) |> load_rows()}
  end

  def handle_event("invite_admin", %{"admin" => p}, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    case Core.create_reseller_admin(r, p, actor) do
      {:ok, admin} ->
        {:ok, token} = Core.issue_setup_link(admin, actor)
        QPBX.Web.send_setup_link(admin, token)

        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("%{email} invited: a setup link is on its way.", email: admin.email)
         )
         |> editing(r)}

      {:error, cs} ->
        {:noreply,
         assign(socket, admin_form: to_form(Map.put(cs, :action, :validate), as: :admin))}
    end
  end

  def handle_event("remove_admin", %{"id" => id}, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    with %{reseller_id: rid} = admin when rid == r.id <- Core.get_reseller_admin(id),
         do: {:ok, _} = Core.delete_reseller_admin(admin, actor)

    {:noreply, editing(socket, r)}
  end

  def handle_event("delete", _, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    case QPBX.Notify.delete_reseller(r, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Reseller %{name} deleted.", name: r.name))
         |> load_rows()
         |> push_patch(to: ~p"/platform/resellers")}

      {:error, :has_tenants} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext("Move its organizations to the platform or another reseller first.")
         )}
    end
  end

  # Limits left empty are none; the hidden "" keeps an empty plan list a list.
  defp params(p),
    do:
      Map.new(p, fn
        {k, ""} when k != "name" and k != "slug" -> {k, nil}
        kv -> kv
      end)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {cond do
          @live_action == :index -> gettext("Resellers")
          @reseller.id -> @reseller.name
          true -> gettext("New reseller")
        end}
        <:subtitle :if={@live_action == :index}>
          {gettext(
            "Companies that sell this service to their own customers, under their own name, within the plans and limits you give them."
          )}
        </:subtitle>
        <:actions>
          <.link
            :if={@live_action == :index}
            patch={~p"/platform/resellers/new"}
            class="btn btn-primary"
            id="new-reseller"
          >
            <.icon name="hero-plus" class="size-4" /> {gettext("New reseller")}
          </.link>
          <.link
            :if={@live_action != :index}
            patch={~p"/platform/resellers"}
            class="btn btn-ghost btn-sm"
          >
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All resellers")}
          </.link>
        </:actions>
      </.header>

      <.live_component
        :if={@live_action == :index}
        module={PagedTable}
        id="resellers"
        rows={@rows}
        search={& &1.reseller.name}
        placeholder={gettext("Search resellers")}
        empty={gettext("No resellers yet.")}
        row_click={&JS.patch(~p"/platform/resellers/#{&1.id}")}
      >
        <:col :let={row} label={gettext("Reseller")}>
          <span class="font-semibold">{row.reseller.name}</span>
          <span class="block text-xs text-muted" dir="ltr">{row.reseller.slug}</span>
        </:col>
        <:col :let={row} label={gettext("Organizations")}>
          {row.count} / {limit_value(row.reseller.max_tenants)}
        </:col>
        <:col :let={row} label={gettext("Plans")}>
          <div class="flex flex-wrap gap-1">
            <.chip :for={p <- Enum.filter(@plans, &(&1.id in row.reseller.plan_ids))}>{p.name}</.chip>
          </div>
        </:col>
      </.live_component>

      <.form
        :if={@live_action != :index}
        for={@form}
        id="reseller-form"
        phx-change="validate"
        phx-submit="save"
      >
        <div class="divide-y divide-base-300">
          <.section title={gettext("Reseller")} icon="hero-briefcase">
            <div class="grid sm:grid-cols-2 gap-x-4 max-w-2xl">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:slug]}
                label={gettext("Short name (its address)")}
                dir="ltr"
                disabled={@reseller.id != nil}
                required
              />
            </div>
          </.section>
          <.section
            title={gettext("Plans it may use")}
            icon="hero-rectangle-stack"
            hint={gettext("Its organizations can only be on these plans.")}
          >
            <input type="hidden" name="reseller[plan_ids][]" value="" />
            <label :for={p <- @plans} class="flex items-center gap-2 py-1 text-sm cursor-pointer">
              <input
                type="checkbox"
                name="reseller[plan_ids][]"
                value={p.id}
                id={"plan-#{p.id}"}
                checked={p.id in (Ecto.Changeset.get_field(@form.source, :plan_ids) || [])}
                class="checkbox checkbox-sm checkbox-primary"
              />
              {p.name}
            </label>
            <p
              :for={msg <- Enum.map(@form[:plan_ids].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
          </.section>
          <.section
            title={gettext("Limits")}
            icon="hero-adjustments-horizontal"
            hint={gettext("Over all its organizations together. Leave a limit empty for none.")}
          >
            <div class="grid sm:grid-cols-2 gap-x-4 max-w-2xl">
              <.input
                field={@form[:max_tenants]}
                type="number"
                min="0"
                label={gettext("Organizations")}
              />
              <.input
                field={@form[:max_extensions]}
                type="number"
                min="0"
                label={gettext("Extensions")}
              />
              <.input field={@form[:max_numbers]} type="number" min="0" label={gettext("Numbers")} />
              <.input
                field={@form[:max_concurrent_calls]}
                type="number"
                min="0"
                label={gettext("Calls at once")}
              />
            </div>
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary" id="save-reseller">
            {if @reseller.id, do: gettext("Save"), else: gettext("Create reseller")}
          </.button>
          <.button
            :if={@reseller.id}
            type="button"
            phx-click={if @reseller.suspended_at, do: "resume", else: "suspend"}
            id="suspend-reseller"
            class="btn btn-ghost"
            data-confirm={
              !@reseller.suspended_at &&
                gettext(
                  "Suspend this reseller? Its organizations cannot sign in or call, except emergency calls."
                )
            }
          >
            {if @reseller.suspended_at, do: gettext("Resume"), else: gettext("Suspend")}
          </.button>
          <.button
            :if={@reseller.id}
            type="button"
            phx-click="delete"
            id="delete-reseller"
            class="btn btn-ghost text-error"
            data-confirm={gettext("Delete this reseller?")}
          >
            {gettext("Delete")}
          </.button>
        </.form_actions>
      </.form>

      <.section
        :if={@reseller.id}
        title={gettext("Its admins")}
        icon="hero-user-group"
        hint={gettext("They sign in at /reseller with two-factor authentication.")}
      >
        <.table id="reseller-admins" rows={@admins}>
          <:col :let={a} label={gettext("Name")}>{a.name}</:col>
          <:col :let={a} label={gettext("Email")}><span dir="ltr">{a.email}</span></:col>
          <:action :let={a}>
            <.button
              type="button"
              phx-click="remove_admin"
              phx-value-id={a.id}
              id={"remove-admin-#{a.id}"}
              class="btn btn-ghost btn-sm text-error"
              data-confirm={gettext("Remove this admin?")}
            >
              {gettext("Remove")}
            </.button>
          </:action>
        </.table>
        <.form for={@admin_form} id="admin-form" phx-submit="invite_admin">
          <div class="grid sm:grid-cols-[1fr_1fr_auto] gap-x-4 items-end">
            <.input field={@admin_form[:name]} label={gettext("Name")} required />
            <.input
              field={@admin_form[:email]}
              type="email"
              label={gettext("Email")}
              dir="ltr"
              required
            />
            <.button variant="primary" class="mb-2">{gettext("Invite")}</.button>
          </div>
        </.form>
      </.section>

      <.section :if={@reseller.id} title={gettext("Its organizations")} icon="hero-building-office-2">
        <.table
          id="reseller-tenants"
          rows={@tenants}
          row_click={&JS.navigate(~p"/platform/tenants/#{&1.id}")}
        >
          <:col :let={t} label={gettext("Organization")}>{t.name}</:col>
          <:col :let={t} label={gettext("Plan")}>{t.plan.name}</:col>
        </.table>
        <p :if={@tenants == []} class="text-sm text-muted">
          {gettext("None yet. Put an organization under it on the organization's page.")}
        </p>
      </.section>
    </Layouts.app>
    """
  end

  defp limit_value(nil), do: "∞"
  defp limit_value(n), do: n
end
