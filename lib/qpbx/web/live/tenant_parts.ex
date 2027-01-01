defmodule QPBX.Web.TenantParts do
  @moduledoc """
  The pieces of an organization's page shared by the platform's and the reseller's: its title,
  language and time zone, limit overrides (empty: the plan's value), suspending, deleting.
  """
  use QPBX.Web, :html
  alias QPBX.Core.Plan
  alias QPBX.Web.{LiveHelpers, PlanFields}

  @doc "The form with one field per limit (override_<limit>); empty means the plan's."
  def tenant_form(cs) do
    overrides = Ecto.Changeset.get_field(cs, :limit_overrides) || %{}

    extra =
      for l <- limit_names(), into: %{}, do: {"override_#{l}", to_string(overrides[l] || "")}

    cs |> to_form(as: :tenant) |> Map.update!(:params, &Map.merge(extra, &1))
  end

  @doc "The limit overrides typed in that form."
  def overrides(params),
    do: PlanFields.typed(Map.new(limit_names(), &{&1, params["override_#{&1}"]}))

  defp limit_names, do: Enum.map(Plan.limits(), &to_string/1) ++ Plan.class_limits()

  @doc "Deletes the organization, or the copy left of one that moved away, when its slug was typed, then goes to `to`."
  def delete(socket, typed, to) do
    %{tenant: tenant, current_account: actor} = socket.assigns

    if String.trim(typed) == tenant.slug do
      deleted =
        if LiveHelpers.left_copy?(tenant),
          do: QPBX.Telephony.remove_moved_tenant(tenant),
          else: QPBX.Telephony.delete_tenant(tenant, actor)

      case deleted do
        {:ok, _, %{files: n}} ->
          socket
          |> Phoenix.LiveView.put_flash(
            :info,
            gettext("%{name} deleted, with %{count} stored files.", name: tenant.name, count: n)
          )
          |> Phoenix.LiveView.push_navigate(to: to)

        {:error, _} ->
          Phoenix.LiveView.put_flash(
            socket,
            :error,
            gettext("%{name} could not be deleted.", name: tenant.name)
          )
      end
    else
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext("Type %{slug} exactly to delete.", slug: tenant.slug)
      )
    end
  end

  attr :tenant, :any, required: true
  attr :suspended?, :boolean, required: true
  slot :inner_block

  def title(assigns) do
    ~H"""
    <div class="flex items-center gap-3 min-w-0">
      <.avatar name={@tenant.name} size={:lg} />
      <div class="min-w-0">
        <h1 class="text-2xl font-semibold leading-tight tracking-tight truncate">
          {@tenant.name}
        </h1>
        <p class="mt-1 flex flex-wrap items-center gap-x-2 text-sm text-muted">
          <span dir="ltr">{@tenant.sip_domain}</span>
          <span aria-hidden="true">·</span>
          <span>{@tenant.plan && @tenant.plan.name}</span>
          {render_slot(@inner_block)}
          <.moving tenant={@tenant} />
          <.chip
            :if={@suspended? && (@tenant.suspended_at || !@tenant.moving_at)}
            tone={:danger}
            id="tenant-suspended"
          >
            {if @tenant.suspended_at,
              do: gettext("Suspended"),
              else: gettext("Suspended with its reseller")}
          </.chip>
        </p>
      </div>
    </div>
    """
  end

  attr :tenant, :any, required: true

  @doc "Says of a company that it is paused for its move to another cell, or is there now."
  def moving(assigns) do
    ~H"""
    <.chip :if={@tenant.moved_to} tone={:plain}>
      {gettext("Now in the cell %{cell}", cell: @tenant.moved_to)}
    </.chip>
    <.chip :if={@tenant.moving_at && !@tenant.moved_to} tone={:warm}>
      {gettext("Moving to another cell")}
    </.chip>
    """
  end

  attr :tenant, :any, required: true

  @doc "On its page: why nothing can be changed."
  def moving_note(assigns) do
    assigns = assign(assigns, :left?, LiveHelpers.left_copy?(assigns.tenant))

    ~H"""
    <p :if={@tenant.moving_at} id="tenant-moving" class="alert alert-info text-sm mb-4">
      {if @tenant.moved_to,
        do:
          gettext(
            "This is only the copy that stays for some days after the move. Change the organization in the cell %{cell}.",
            cell: @tenant.moved_to
          ),
        else:
          gettext(
            "It is paused for the last copy, a few minutes at most. Nothing of it can be changed until then."
          )}
      <span :if={@left?}>
        {gettext(
          "This server is no longer in the directory, so the copy stays until a platform admin deletes it below. Check first that the organization works in its new cell."
        )}
      </span>
    </p>
    """
  end

  attr :form, :any, required: true

  def region(assigns) do
    ~H"""
    <.input field={@form[:timezone]} label={gettext("Time zone")} dir="ltr" />
    <.input
      field={@form[:locale]}
      type="select"
      label={gettext("Language")}
      options={Enum.map(Application.fetch_env!(:qpbx, :locales), &{&1.name, &1.code})}
    />
    <.input
      field={@form[:voice_language]}
      type="select"
      label={gettext("Voice language (what callers hear)")}
      prompt={gettext("Same as the language")}
      options={Enum.map(Application.fetch_env!(:qpbx, :voice_languages), &{&1.name, &1.code})}
    />
    <.input
      field={@form[:date_format]}
      type="select"
      label={gettext("Dates")}
      prompt={gettext("As the platform's")}
      options={date_formats()}
    />
    <.input
      field={@form[:clock]}
      type="select"
      label={gettext("Clock")}
      prompt={gettext("As the platform's")}
      options={clocks()}
    />
    """
  end

  attr :form, :any, required: true
  attr :plan, :any, required: true
  attr :classes, :list, required: true

  def limits(assigns) do
    ~H"""
    <p
      :for={{_k, msg} <- Keyword.take(@form.errors, [:limit_overrides])}
      class="text-error text-sm pt-5"
    >
      {translate_error(msg)}
    </p>
    <PlanFields.limits
      classes={@classes}
      hint={
        gettext(
          "Leave a field empty to use the plan's value (shown as the hint). 0 means none allowed."
        )
      }
      input={
        fn l ->
          %{
            name: "tenant[override_#{l}]",
            id: "override_#{l}",
            value: @form.params["override_#{l}"],
            placeholder: plan_value(@plan, l)
          }
        end
      }
    />
    """
  end

  defp plan_value(nil, _), do: gettext("Unlimited")
  defp plan_value(plan, l), do: to_string(Map.get(plan, l) || gettext("Unlimited"))

  attr :tenant, :any, required: true

  def suspend_button(assigns) do
    ~H"""
    <button
      type="button"
      class="btn btn-ghost btn-sm"
      id="tenant-suspend"
      phx-click={if @tenant.suspended_at, do: "resume", else: "suspend"}
      data-confirm={
        !@tenant.suspended_at &&
          gettext("Suspend this organization? It cannot sign in or call, except emergency calls.")
      }
    >
      <.icon name={if @tenant.suspended_at, do: "hero-play", else: "hero-pause"} class="size-4" />
      {if @tenant.suspended_at, do: gettext("Resume"), else: gettext("Suspend")}
    </button>
    """
  end

  attr :tenant, :any, required: true

  def delete_form(assigns) do
    ~H"""
    <.form for={%{}} as={:delete} id="tenant-delete-form" phx-submit="delete">
      <.section
        title={gettext("Delete this organization")}
        icon="hero-trash"
        hint={
          gettext(
            "Removes its users, extensions, settings, recordings, voicemail and faxes for good. Its numbers become unassigned. Type %{slug} to confirm.",
            slug: @tenant.slug
          )
        }
      >
        <div class="grid sm:grid-cols-[1fr_auto] gap-x-4 items-end">
          <.input
            name="delete[confirm]"
            value=""
            label={gettext("Organization address name")}
            dir="ltr"
            autocomplete="off"
          />
          <button type="submit" class="btn btn-error mb-2" id="tenant-delete">
            {gettext("Delete for good")}
          </button>
        </div>
      </.section>
    </.form>
    """
  end
end
