defmodule QPBX.Web.Platform.ProtectionLive do
  @moduledoc """
  Platform admin: SIP edge protection settings (applied by Kamailio within seconds, no
  restart) and the active bans, which can be lifted; the limits against abuse of faxes by email.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Edge, Fax}
  alias QPBX.Fax.MailGuard

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(5_000, :refresh_bans)
    {:ok, socket |> assign(page_title: gettext("SIP and fax email protection")) |> load()}
  end

  defp load(socket) do
    s = Edge.get_settings()

    assign(socket,
      settings: s,
      form: to_form(Edge.change_settings(s)),
      fax_form: to_form(Fax.change_mail_settings(Fax.mail_settings()), as: :fax_mail),
      bans: Edge.list_bans()
    )
  end

  @impl true
  def handle_info(:refresh_bans, socket), do: {:noreply, assign(socket, bans: Edge.list_bans())}

  @impl true
  def handle_event("validate", %{"settings" => params}, socket),
    do:
      {:noreply,
       assign(socket,
         form:
           to_form(
             Map.put(Edge.change_settings(socket.assigns.settings, params), :action, :validate)
           )
       )}

  def handle_event("save", %{"settings" => params}, socket) do
    case Edge.update_settings(params, socket.assigns.current_account) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved. The SIP edge applies it within seconds."))
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("save_fax", %{"fax_mail" => params}, socket) do
    case Fax.update_mail_settings(params, socket.assigns.current_account) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}

      {:error, cs} ->
        {:noreply,
         assign(socket, fax_form: to_form(Map.put(cs, :action, :update), as: :fax_mail))}
    end
  end

  def handle_event("lift", %{"key" => key}, socket) do
    :ok = Edge.lift_ban(key, socket.assigns.current_account)

    {:noreply,
     socket |> put_flash(:info, gettext("Ban lifted.")) |> assign(bans: Edge.list_bans())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("SIP and fax email protection")}
        <:subtitle>
          {gettext(
            "The platform SIP allowlist is never limited. Organization office IPs skip flood detection, get three times the per-phone limit and are never banned as a whole: an alert is raised instead."
          )}
        </:subtitle>
      </.header>

      <.form for={@form} id="protection-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Floods and rates")} icon="hero-bolt">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:flood_requests]}
                type="number"
                label={gettext("Flood: requests per address in 2 seconds")}
              />
              <.input
                field={@form[:ban_seconds]}
                type="number"
                label={gettext("Ban length (seconds)")}
              />
              <.input
                field={@form[:register_per_minute]}
                type="number"
                label={gettext("REGISTER per phone per minute")}
              />
              <.input
                field={@form[:invite_per_minute]}
                type="number"
                label={gettext("INVITE per phone per minute")}
              />
            </div>
          </.section>
          <.section title={gettext("Failed logins")} icon="hero-lock-closed">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:auth_failures_port]}
                type="number"
                label={gettext("Failed logins in 15 minutes to ban one phone (address and port)")}
              />
              <.input
                field={@form[:auth_failures_ip]}
                type="number"
                label={gettext("Failed logins in 15 minutes to ban the whole address")}
              />
            </div>
          </.section>
          <.section
            title={gettext("Phone registrations")}
            icon="hero-phone"
            hint={
              gettext(
                "A phone asks how long it stays registered; less or more than these becomes these. Shorter finds a phone that is gone sooner, and means more traffic."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:registration_min_seconds]}
                type="number"
                label={gettext("Shortest (seconds)")}
              />
              <.input
                field={@form[:registration_max_seconds]}
                type="number"
                label={gettext("Longest (seconds)")}
              />
            </div>
          </.section>
          <.section title={gettext("Scanners")} icon="hero-eye-slash">
            <.input
              field={@form[:scanner_agents]}
              type="textarea"
              dir="ltr"
              label={gettext("Scanner user agents (names separated by |): dropped and banned")}
            />
          </.section>
        </div>
        <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
      </.form>

      <.form for={@fax_form} id="fax-mail-form" phx-submit="save_fax">
        <.section
          title={gettext("Faxes by email")}
          icon="hero-envelope"
          hint={
            gettext(
              "A sender whose address is proven gets an email saying why a message was not faxed. Anyone past these limits gets none, and an address that keeps sending refused messages is blocked by the firewall, for mail only."
            )
          }
        >
          <div class="grid sm:grid-cols-2 lg:grid-cols-4 gap-x-4 items-end">
            <.range_input
              field={@fax_form[:replies_per_day]}
              range={MailGuard.Settings.range(:replies_per_day)}
              label={gettext("Emails to one sender in a day (0: none)")}
            />
            <.range_input
              field={@fax_form[:refusals_per_hour]}
              range={MailGuard.Settings.range(:refusals_per_hour)}
              label={gettext("Refused messages in an hour before a block (0: never)")}
            />
            <.range_input
              field={@fax_form[:block_minutes]}
              range={MailGuard.Settings.range(:block_minutes)}
              label={gettext("Block length (minutes)")}
            />
            <.range_input
              field={@fax_form[:message_mb]}
              range={MailGuard.Settings.range(:message_mb)}
              label={gettext("Largest documents in one email (MB)")}
            />
          </div>
          <.form_actions>
            <.button variant="primary">{gettext("Save")}</.button>
          </.form_actions>
        </.section>
      </.form>

      <.section
        title={gettext("Active bans")}
        icon="hero-no-symbol"
        hint={
          gettext(
            "Kept on disk: a restarted SIP edge loads them back. Whole-address bans are also in the firewall until they expire."
          )
        }
      >
        <.live_component
          module={PagedTable}
          id="bans"
          rows={@bans}
          row_id={&"ban-#{String.replace(&1.key, ~r/[^A-Za-z0-9]/, "-")}"}
          search={&"#{&1.ip} #{&1.reason}"}
          placeholder={gettext("Search by address")}
          empty={gettext("No active bans.")}
        >
          <:col :let={b} label={gettext("Address")}>
            <span class="font-semibold tabular-nums" dir="ltr">{b.ip}</span>
          </:col>
          <:col :let={b} label={gettext("Port")}>{b.port || gettext("all")}</:col>
          <:col :let={b} label={gettext("Reason")}>
            <.chip tone={:warm}>{reason_label(b.reason)}</.chip>
          </:col>
          <:col :let={b} label={gettext("Until")}>
            <span class="text-muted">{local_time(b.expires_at, nil, :seconds)}</span>
          </:col>
          <:action :let={b}>
            <.link
              phx-click="lift"
              phx-value-key={b.key}
              id={"lift-" <> String.replace(b.key, ~r/[^A-Za-z0-9]/, "-")}
              class="btn btn-ghost btn-xs"
              data-confirm={gettext("Lift the ban of %{address}?", address: b.key)}
            >
              <.icon name="hero-lock-open" class="size-4" /> {gettext("Lift")}
            </.link>
          </:action>
        </.live_component>
      </.section>
    </Layouts.app>
    """
  end

  defp reason_label("flood"), do: gettext("Flood")
  defp reason_label("scanner"), do: gettext("Scanner")
  defp reason_label("rate"), do: gettext("Rate limit")
  defp reason_label("auth failures"), do: gettext("Failed logins")
  defp reason_label(other), do: other
end
