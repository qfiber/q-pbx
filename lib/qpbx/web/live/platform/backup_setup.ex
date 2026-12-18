defmodule QPBX.Web.Platform.BackupSetup do
  @moduledoc """
  Turning backups on (on the welcome page and the Backups page, while they are off): an
  S3-compatible store or an SFTP server, a generated password the admin keeps off the server,
  then the server applies them (`QPBX.Web.Health.Backups.turn_on/2`) and this follows the result.
  """
  use QPBX.Web, :live_component
  alias QPBX.Core
  alias QPBX.Web.Health.Backups

  @impl true
  def update(%{refresh: true}, socket), do: {:ok, follow(socket)}

  def update(assigns, socket) do
    saved = Core.backup_settings()
    password = saved.password || Core.BackupSettings.new_password()

    {:ok,
     socket
     |> assign(assigns)
     |> assign(password: password, stored: false)
     |> assign(form: to_form(Core.change_backup_settings(%{"password" => password}), as: :backup))
     |> follow()}
  end

  @impl true
  def handle_event("validate", %{"backup" => params}, socket) do
    form =
      params
      |> Map.put("password", socket.assigns.password)
      |> Core.change_backup_settings()
      |> Map.put(:action, :validate)
      |> to_form(as: :backup)

    {:noreply, assign(socket, form: form, stored: params["stored"] == "true")}
  end

  def handle_event("turn_on", %{"backup" => %{"stored" => "true"} = params}, socket) do
    attrs = Map.put(params, "password", socket.assigns.password)

    case Backups.turn_on(attrs, socket.assigns.account) do
      {:ok, _} ->
        {:noreply, follow(socket)}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :backup))}

      {:error, _} ->
        {:noreply, follow(socket)}
    end
  end

  def handle_event("turn_on", _, socket), do: {:noreply, socket}

  defp follow(socket) do
    %{state: state, ssh_key: key} = Backups.setup_state()

    if state == :applying,
      do: send_update_after(__MODULE__, [id: socket.assigns.id, refresh: true], 2000)

    assign(socket, state: state, ssh_key: key)
  end

  defp failure("not_authorized"),
    do:
      gettext(
        "The SFTP server refused this server's key. Add the key below to the account's authorized keys, then try again."
      )

  defp failure(detail), do: gettext("Backups could not be turned on: %{detail}", detail: detail)

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <p :if={@state == :on} id="backups-on" class="text-sm">
        <.icon name="hero-check-circle" class="size-5 text-success" />
        {gettext("Backups are on: the first ones ran, and they run every night.")}
        <.link navigate={~p"/platform/health/backups"} class="link">{gettext("Backups")}</.link>
      </p>

      <p :if={@state == :unavailable} class="text-sm text-muted">
        {gettext("This server's backups are set up in its Ansible inventory.")}
      </p>

      <p :if={@state == :applying} id="backups-applying" class="text-sm">
        <span class="loading loading-spinner loading-sm"></span>
        {gettext(
          "Setting up the repositories and running the first backups. This takes a few minutes."
        )}
      </p>

      <.form
        :if={@state == :off or match?({:failed, _}, @state)}
        for={@form}
        id="backup-form"
        phx-change="validate"
        phx-submit="turn_on"
        phx-target={@myself}
      >
        <p
          :if={match?({:failed, _}, @state)}
          id="backups-failed"
          class="alert alert-error mb-4 text-sm"
        >
          {failure(elem(@state, 1))}
        </p>

        <.input
          field={@form[:type]}
          type="select"
          label={gettext("Where to")}
          options={[{gettext("S3-compatible store"), "s3"}, {gettext("SFTP server"), "sftp"}]}
        />

        <div :if={@form[:type].value != "sftp"} class="grid sm:grid-cols-[2fr_1fr] gap-x-4">
          <.input field={@form[:s3_endpoint]} label={gettext("Endpoint (host name)")} dir="ltr" />
          <.input field={@form[:s3_port]} type="number" label={gettext("Port")} />
          <.input field={@form[:s3_bucket]} label={gettext("Bucket (it must exist)")} dir="ltr" />
          <.input field={@form[:s3_region]} label={gettext("Region")} dir="ltr" />
          <.input
            field={@form[:s3_access_key]}
            label={gettext("Access key")}
            autocomplete="off"
            dir="ltr"
          />
          <.input
            field={@form[:s3_uri_style]}
            type="select"
            label={gettext("Addressing")}
            options={[{gettext("Path (most stores)"), "path"}, {gettext("Host (AWS)"), "host"}]}
          />
          <.input
            field={@form[:s3_secret_key]}
            type="password"
            label={gettext("Secret key")}
            autocomplete="new-password"
            dir="ltr"
          />
          <.input
            field={@form[:lock_days]}
            type="number"
            label={gettext("Lock days (0: none)")}
          />
        </div>

        <p :if={@form[:type].value != "sftp"} class="text-sm text-muted mb-4">
          {gettext(
            "Lock days: set them only when the bucket locks objects for that long; nothing younger is then deleted."
          )}
        </p>

        <div :if={@form[:type].value != "sftp"}>
          <.input
            field={@form[:s3_ca_pem]}
            type="textarea"
            label={gettext("Certificate authority (PEM; only for a store with its own)")}
            dir="ltr"
            class="textarea w-full font-mono text-xs"
          />
        </div>

        <div :if={@form[:type].value == "sftp"}>
          <div class="grid sm:grid-cols-[2fr_1fr] gap-x-4">
            <.input field={@form[:sftp_host]} label={gettext("Server")} dir="ltr" />
            <.input field={@form[:sftp_port]} type="number" label={gettext("Port")} />
            <.input field={@form[:sftp_user]} label={gettext("Account")} dir="ltr" />
          </div>
          <p class="text-sm mb-1">
            {gettext("Add this server's key to the account's authorized keys there:")}
          </p>
          <pre
            id="backup-ssh-key"
            dir="ltr"
            class="text-xs bg-base-200 p-2 rounded whitespace-pre-wrap break-all mb-4"
          >{@ssh_key}</pre>
        </div>

        <div class="card bg-warning/10 p-4 mb-4">
          <p class="text-sm font-medium">{gettext("The backup password")}</p>
          <p class="text-sm mb-2">
            {gettext(
              "Restoring needs it, and this server may be gone by then: keep it in a password manager or a safe now. It is not shown again."
            )}
          </p>
          <code id="backup-password" dir="ltr" class="block text-sm break-all select-all">
            {@password}
          </code>
          <label class="label mt-2 text-sm">
            <input type="hidden" name="backup[stored]" value="false" />
            <input
              type="checkbox"
              name="backup[stored]"
              value="true"
              checked={@stored}
              class="checkbox checkbox-sm"
            />
            {gettext("I have stored the password off this server")}
          </label>
        </div>

        <.button variant="primary" disabled={!@stored} phx-disable-with={gettext("Saving...")}>
          {gettext("Turn backups on")}
        </.button>
      </.form>
    </div>
    """
  end
end
