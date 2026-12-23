defmodule QPBX.Web.Platform.TenantImportLive do
  @moduledoc """
  Platform admin: importing a FreePBX or 3CX backup or a FusionPBX domain's export into a
  tenant (`/platform/tenants/:id/import`, `QPBX.Migration.backup_dry_run/2` tells them apart). The
  file (`.tar.gz` from FreePBX's Backup module or our FusionPBX export script, `.zip` from 3CX, up to
  200 MB by default) is
  uploaded and checked at once: a dry run lists what carries over, item by item, with notes.
  "Import" then does it (the same steps); the report shows what was done, new SIP passwords and
  voicemail PINs included (shown once). The uploaded file is deleted when the page closes.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    tenant = Core.get_tenant!(id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Import from FreePBX, FusionPBX or 3CX"),
       tenant: tenant,
       path: nil,
       report: nil,
       done: false,
       error: nil
     )
     |> allow_upload(:backup,
       accept: ~w(.gz .zip),
       max_entries: 1,
       max_file_size: Core.max_upload(:backup)
     )}
  end

  @impl true
  def terminate(_reason, socket), do: drop(socket)

  # sobelow_skip ["Traversal.FileModule"]
  # The path is the copy this page made (a fresh name in the temporary folder).
  defp drop(%{assigns: %{path: p}}) when is_binary(p), do: File.rm(p)
  defp drop(_), do: :ok

  defp scope(socket), do: %Core.Scope{kind: :tenant, tenant_id: socket.assigns.tenant.id}

  # sobelow_skip ["Traversal.FileModule"]
  # The copy holds every SIP secret of the backup: removed unless kept for the import, also when
  # the dry run crashes on something in it.
  defp dry_run(socket, path) do
    QPBX.Migration.backup_dry_run(scope(socket), path)
  rescue
    e ->
      File.rm(path)
      reraise e, __STACKTRACE__
  end

  @impl true
  def handle_event("validate", _, socket), do: {:noreply, socket}

  # sobelow_skip ["Traversal.FileModule"]
  # The source is LiveView's upload file; the copy a fresh name in the temporary folder.
  def handle_event("check", _, socket) do
    drop(socket)

    paths =
      consume_uploaded_entries(socket, :backup, fn %{path: path}, _entry ->
        copy = Path.join(System.tmp_dir!(), "import-#{Ecto.UUID.generate()}")
        File.cp!(path, copy)
        {:ok, copy}
      end)

    case paths do
      [path] ->
        case dry_run(socket, path) do
          {:ok, report} ->
            {:noreply, assign(socket, path: path, report: report, done: false, error: nil)}

          {:error, reason} ->
            File.rm(path)
            {:noreply, assign(socket, path: nil, report: nil, error: reason)}
        end

      [] ->
        {:noreply, assign(socket, error: :no_file)}
    end
  end

  def handle_event("import", _, %{assigns: %{path: path}} = socket) when is_binary(path) do
    case QPBX.Migration.backup_import(scope(socket), path, socket.assigns.current_account) do
      {:ok, report} ->
        drop(socket)

        {:noreply,
         socket
         |> put_flash(:info, gettext("Imported. Check the notes below."))
         |> assign(path: nil, report: report, done: true)}

      {:error, reason} ->
        {:noreply, assign(socket, error: reason)}
    end
  end

  def handle_event("import", _, socket), do: {:noreply, socket}

  defp kind_label(:prompt), do: gettext("Recording")
  defp kind_label(:extension), do: gettext("Extension")
  defp kind_label(:ring_group), do: gettext("Ring group")
  defp kind_label(:ivr), do: gettext("IVR menu")
  defp kind_label(:announcement), do: gettext("Announcement")
  defp kind_label(:time_condition), do: gettext("Time condition")
  defp kind_label(:did), do: gettext("Number")
  defp kind_label(:holiday), do: gettext("Holiday")
  defp kind_label(:queue), do: gettext("Queue")
  defp kind_label(:conference), do: gettext("Conference room")
  defp kind_label(:paging), do: gettext("Paging group")
  defp kind_label(:inbound_rule), do: gettext("Incoming call rule")
  defp kind_label(:blocked), do: gettext("Blocked number")
  defp kind_label(:contact), do: gettext("Contact")
  defp kind_label(:parking), do: gettext("Parking")
  defp kind_label(:trunk), do: gettext("Trunk")
  defp kind_label(:route), do: gettext("Outbound route")
  defp kind_label(:dial_rule), do: gettext("Dial rule")
  defp kind_label(:call_settings), do: gettext("Call settings")
  defp kind_label(:device), do: gettext("Phone")
  defp kind_label(:other), do: gettext("Other")

  defp error_text(:no_file), do: gettext("Choose the backup file first.")

  defp error_text(:not_a_backup),
    do:
      gettext(
        "That is not a FreePBX backup (no Core module data in it), a FusionPBX export or a 3CX backup."
      )

  defp error_text(:encrypted),
    do: gettext("The 3CX backup has a password or is damaged: make one without a password.")

  defp error_text({:threecx_version, v}),
    do:
      gettext(
        "This 3CX backup is from version %{version}: only version 20 can be imported. Update 3CX, make a backup there and import that.",
        version: v || "?"
      )

  defp error_text(:not_an_export),
    do: gettext("That is not an export made by the FusionPBX export script.")

  defp error_text(:legacy_backup),
    do:
      gettext(
        "A backup from FreePBX 13 or 14 cannot be imported: restore it on FreePBX 15 or later, take a backup there and import that."
      )

  defp error_text({:too_large, _}), do: gettext("A file in the backup is too large to import.")
  defp error_text(_), do: gettext("The backup could not be read.")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Import from FreePBX, FusionPBX or 3CX")}
        <:subtitle>
          {gettext(
            "Into %{tenant}: extensions with their phones' passwords, voicemail boxes and greetings, ring groups, IVR menus with their recordings, time conditions, queues, conference rooms, paging, and where the organization's numbers go. Nothing is written until you press Import; what already exists is left as it is; whatever is not carried over is listed with the reason.",
            tenant: @tenant.name
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/platform/tenants/#{@tenant.id}"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {@tenant.name}
          </.link>
        </:actions>
      </.header>

      <form
        :if={!@done}
        id="upload-form"
        phx-change="validate"
        phx-submit="check"
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3 max-w-2xl mb-6"
      >
        <p class="text-sm text-muted">
          {gettext(
            "The backup made by FreePBX's Backup module, one FusionPBX domain exported by our script (both .tar.gz), or a 3CX 20 backup made without a password (.zip); up to %{mb} MB. Call records are not read.",
            mb: div(@uploads.backup.max_file_size, 1_000_000)
          )}
        </p>
        <p class="text-sm text-muted">
          {gettext("FusionPBX: on its server, as root:")}
          <code class="block mt-1 text-xs" dir="ltr">
            curl -fsSLO https://raw.githubusercontent.com/qfiber/q-pbx/main/priv/migration/fusionpbx-export.sh &amp;&amp; bash fusionpbx-export.sh &lt;domain&gt;
          </code>
        </p>
        <.live_file_input upload={@uploads.backup} class="file-input w-full" />
        <p :for={e <- @uploads.backup.entries} class="text-xs text-muted">
          {e.client_name} · {e.progress}%
        </p>
        <.button variant="primary" phx-disable-with={gettext("Reading...")}>
          {gettext("Check the file")}
        </.button>
        <p :if={@error} id="import-error" class="text-sm text-error">{error_text(@error)}</p>
      </form>

      <div :if={@report} id="report" class="space-y-3">
        <div class="flex items-center gap-3">
          <h2 class="font-semibold">
            {if @done, do: gettext("What was imported"), else: gettext("What the import would do")}
          </h2>
          <.button
            :if={!@done}
            id="do-import"
            variant="primary"
            phx-click="import"
            phx-disable-with={gettext("Importing...")}
            data-confirm={gettext("Import into %{tenant} now?", tenant: @tenant.name)}
          >
            {gettext("Import")}
          </.button>
        </div>
        <div class="overflow-x-auto rounded-[12px] border border-hairline bg-base-100">
          <table class="table table-sm">
            <tbody>
              <tr :for={i <- @report.items} id={"item-#{i.kind}-#{i.name}"}>
                <td class="whitespace-nowrap text-muted">{kind_label(i.kind)}</td>
                <td class="font-medium" dir="auto">{i.name}</td>
                <td>
                  <.import_status status={i.status} />
                </td>
                <td class="text-sm" dir="ltr">
                  <p :for={n <- i.notes}>{n}</p>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
