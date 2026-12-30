defmodule QPBX.Web.Platform.ResellersLive do
  @moduledoc """
  Platform admin: resellers (`/platform/resellers`), a new one (`/new`) or one (`/:id`): its
  name, slug (fixed once made), the plans it may give its companies, its limits over all of them,
  its companies, and deleting it (refused while it has companies). A company is put under a
  reseller on the company's page. On a directory also the cells it may be in, and its
  companies counted over all of them; in a cell a directory's are only read.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Directory}
  alias QPBX.Core.Reseller
  alias QPBX.Web.ResellerAdminParts

  @changes ~w(save suspend resume invite_admin send_setup_links delete)

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> assign(page_title: gettext("Resellers"), plans: Core.list_plans())
       |> managed(@changes, &directorys_reseller?/1)
       |> load_rows()}

  defp load_rows(socket) do
    resellers = for {r, _} <- Core.list_resellers(), do: r
    used = Directory.reseller_use(resellers)

    assign(socket,
      rows: for(r <- resellers, do: %{id: r.id, reseller: r, count: used[r.id].tenants})
    )
  end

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
      cells: if(r.id && Directory.enabled?(), do: Directory.joined_cells()),
      calls: if(r.id && Directory.enabled?(), do: Directory.reseller_calls(r.id), else: []),
      its_cells: if(r.id, do: Enum.map(Directory.reseller_cells(r.id), & &1.name), else: []),
      admin_form: to_form(Core.change_reseller_admin(), as: :admin),
      form: to_form(Core.change_reseller(r))
    )
    |> then(&assign(&1, :read_only, directorys_reseller?(&1)))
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

  def handle_event("save_cells", %{"cells" => names}, %{assigns: %{cells: cells}} = socket)
      when is_list(names) and is_list(cells) do
    %{reseller: r, current_account: actor} = socket.assigns
    :ok = Directory.put_reseller_cells(r, names, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("Reseller %{name} saved.", name: r.name))
     |> editing(r)}
  end

  def handle_event("invite_admin", %{"admin" => p}, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    case ResellerAdminParts.invite(r, p, actor) do
      {:ok, message} ->
        {:noreply, socket |> put_flash(:info, message) |> editing(r)}

      {:error, cs} ->
        {:noreply,
         assign(socket, admin_form: to_form(Map.put(cs, :action, :validate), as: :admin))}
    end
  end

  def handle_event("send_setup_links", _, socket) do
    %{reseller: r, current_account: actor} = socket.assigns
    sent = ResellerAdminParts.send_setup_links(r, actor)

    {:noreply,
     socket
     |> put_flash(
       :info,
       ngettext("One setup link is on its way.", "%{count} setup links are on their way.", sent)
     )
     |> editing(r)}
  end

  def handle_event("remove_admin", %{"id" => id}, socket) do
    %{reseller: r, current_account: actor} = socket.assigns

    ResellerAdminParts.remove(r.id, id, actor)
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

  # And the ones it may use already.
  defp offered(plans, reseller) do
    offered = Core.offered_plans(plans)
    Enum.filter(plans, &(&1 in offered or &1.id in reseller.plan_ids))
  end

  # Each cell needs one of them to take a call.
  defp fewer_than_cells?(form, cells) do
    calls = Ecto.Changeset.get_field(form.source, :max_concurrent_calls)
    calls != nil and calls < length(cells)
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
            :if={@live_action == :index && !@managed_by}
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
      <.directory_note address={@read_only && @managed_by} refusal={@directory_refusal} />
      <p
        :if={@reseller.directory_removed_at}
        id="removed-there"
        class="alert alert-warning text-sm mb-4"
      >
        {gettext(
          "The directory has this reseller no more. It goes from this cell once it has no organizations and numbers here and its last months are billed."
        )}
      </p>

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
          <.cell_own row={row.reseller} managed_by={@managed_by} />
          <.chip :if={row.reseller.directory_removed_at} tone={:warm}>
            {gettext("Removed on the directory")}
          </.chip>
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
        <fieldset disabled={@read_only} class="divide-y divide-base-300">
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
            <label
              :for={p <- offered(@plans, @reseller)}
              class="flex items-center gap-2 py-1 text-sm cursor-pointer"
            >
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
            <p
              :if={fewer_than_cells?(@form, @its_cells)}
              id="calls-below-cells"
              class="max-w-2xl text-sm text-warning"
            >
              {gettext(
                "Fewer calls at once than cells it may be in (%{count}): a call can be refused in one cell while others have calls free.",
                count: length(@its_cells)
              )}
            </p>
            <div :if={@calls != []} id="call-shares" class="max-w-2xl text-sm space-y-2">
              <p>
                {gettext("Calls at once now: %{used} of %{limit}",
                  used: Enum.sum_by(@calls, & &1.used),
                  limit: limit_value(@reseller.max_concurrent_calls)
                )}
              </p>
              <.table id="call-shares-table" rows={@calls}>
                <:col :let={c} label={gettext("Cell")}><span dir="ltr">{c.cell}</span></:col>
                <:col :let={c} label={gettext("Calls")}>{c.used}</:col>
                <:col :let={c} :if={@reseller.max_concurrent_calls} label={gettext("Its share")}>
                  {c.share}
                </:col>
              </.table>
              <p class="text-muted">
                {gettext(
                  "As each cell said last, up to a minute ago. A cell that is cut off keeps its share."
                )}
              </p>
            </div>
          </.section>
        </fieldset>
        <.form_actions :if={!@read_only}>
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

      <form :if={@cells} id="reseller-cells" phx-submit="save_cells">
        <.section
          title={gettext("Cells it may be in")}
          icon="hero-cube-transparent"
          hint={
            gettext(
              "Its admins can open only these cells, and only these get its mail server's password and its logos. A cell you take off keeps the password it has: change it at the mail server if you no longer trust that cell."
            )
          }
        >
          <input type="hidden" name="cells[]" value="" />
          <label :for={c <- @cells} class="flex items-center gap-2 py-1 text-sm cursor-pointer">
            <input
              type="checkbox"
              name="cells[]"
              value={c.name}
              id={"in-#{c.name}"}
              checked={c.name in @its_cells}
              class="checkbox checkbox-sm checkbox-primary"
            />
            <span dir="ltr">{c.name}</span>
          </label>
          <p :if={@cells == []} class="text-sm text-muted">{gettext("No cell has joined.")}</p>
        </.section>
        <.form_actions :if={@cells != []}>
          <.button variant="primary" id="save-cells">{gettext("Save")}</.button>
        </.form_actions>
      </form>

      <.section
        :if={@reseller.id}
        title={gettext("Its admins")}
        icon="hero-user-group"
        hint={gettext("They sign in at /reseller with two-factor authentication.")}
      >
        <ResellerAdminParts.admins admins={@admins} form={@admin_form} read_only={@read_only} />
        <ResellerAdminParts.without_password
          :if={!@read_only}
          admins={@admins}
          directory?={@cells != nil}
        />
      </.section>

      <.section
        :if={@reseller.id && (!@cells || @tenants != [])}
        title={gettext("Its organizations")}
        icon="hero-building-office-2"
      >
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
