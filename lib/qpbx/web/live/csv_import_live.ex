defmodule QPBX.Web.CSVImportLive do
  @moduledoc """
  Bulk import from a CSV file (`QPBX.Migration`), one page for four imports: a tenant's
  extensions (`/app/extensions/import`), a tenant's numbers' destinations (`/app/numbers/import`),
  a tenant's phonebook (`/app/contacts/import`) and the platform's numbers
  (`/platform/numbers/import`). A template to fill in, the file
  checked at once (a dry run, row by row, with notes), then "Import" does it; the report shows
  what was done, new SIP passwords and voicemail PINs included (shown once).
  """
  use QPBX.Web, :live_view
  alias QPBX.Migration

  @impl true
  def mount(_params, _session, socket) do
    kind = socket.assigns.live_action
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: title(kind),
       kind: kind,
       back: back(kind, scope),
       template: Migration.csv_template(kind, scope),
       columns: Migration.csv_columns(kind, scope),
       text: nil,
       report: nil,
       done: false,
       error: nil
     )
     |> allow_upload(:csv,
       accept: ~w(.csv .txt),
       max_entries: 1,
       max_file_size: QPBX.Core.max_upload(:csv)
     )}
  end

  defp title(:extensions), do: gettext("Import extensions")
  defp title(:numbers), do: gettext("Import numbers")
  defp title(:contacts), do: gettext("Import contacts")

  defp back(:extensions, _), do: {~p"/app/extensions", gettext("Extensions")}
  defp back(:numbers, %{kind: :platform}), do: {~p"/platform/numbers", gettext("Numbers")}
  defp back(:numbers, _), do: {~p"/app/numbers", gettext("Numbers")}
  defp back(:contacts, _), do: {~p"/app/contacts", gettext("Phonebook")}

  @impl true
  def handle_event("validate", _, socket), do: {:noreply, socket}

  # sobelow_skip ["Traversal.FileModule"]
  # The path is LiveView's own upload file.
  def handle_event("check", _, socket) do
    texts = consume_uploaded_entries(socket, :csv, fn %{path: p}, _ -> {:ok, File.read!(p)} end)

    case texts do
      [text] ->
        case Migration.csv_dry_run(socket.assigns.kind, socket.assigns.current_scope, text) do
          {:ok, report} ->
            {:noreply, assign(socket, text: text, report: report, done: false, error: nil)}

          {:error, reason} ->
            {:noreply, assign(socket, text: nil, report: nil, error: reason)}
        end

      [] ->
        {:noreply, assign(socket, error: :no_file)}
    end
  end

  def handle_event("import", _, %{assigns: %{text: text}} = socket) when is_binary(text) do
    %{kind: kind, current_scope: scope, current_account: actor} = socket.assigns

    case Migration.csv_import(kind, scope, text, actor) do
      {:ok, report} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Imported. Check the notes below."))
         |> assign(text: nil, report: report, done: true)}

      {:error, reason} ->
        {:noreply, assign(socket, error: reason)}
    end
  end

  def handle_event("import", _, socket), do: {:noreply, socket}

  def handle_event("again", _, socket),
    do: {:noreply, assign(socket, text: nil, report: nil, done: false, error: nil)}

  defp subtitle(:extensions),
    do:
      gettext(
        "A row per extension: its phone (the SIP login is the extension number), call features and, when asked, a voicemail box. Extensions already here are left as they are. Nothing is written until you press Import."
      )

  defp subtitle(:numbers),
    do:
      gettext(
        "A row per number and where its calls go. Nothing is written until you press Import."
      )

  defp subtitle(:contacts),
    do:
      gettext(
        "A row per contact: up to five numbers in one cell, separated by semicolons (the first is the main number). A contact already here by the same name takes the row's values. Nothing is written until you press Import."
      )

  defp error_text(:no_file), do: gettext("Choose the file first.")
  defp error_text(:empty), do: gettext("The file is empty.")

  defp error_text(:too_large),
    do:
      gettext("The file is larger than %{mb} MB.", mb: QPBX.Core.platform_limits().csv_upload_mb)

  defp error_text(:too_many_rows),
    do:
      gettext("More than %{rows} rows: split the file.",
        rows: QPBX.Core.platform_limits().csv_rows
      )

  defp error_text(:not_utf8),
    do: gettext("The file is not UTF-8 text. In your spreadsheet, save it as \"CSV UTF-8\".")

  defp error_text(:unclosed_quote), do: gettext("A quote in the file is opened and never closed.")

  defp error_text(:missing_number_column),
    do: gettext("The first row must name the columns, with a \"number\" column among them.")

  defp error_text(:missing_name_column),
    do: gettext("The first row must name the columns, with a \"name\" column among them.")

  defp error_text(_), do: gettext("The file could not be read.")

  defp template_href(text),
    do: "data:text/csv;charset=utf-8," <> URI.encode(text, &URI.char_unreserved?/1)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>{subtitle(@kind)}</:subtitle>
        <:actions>
          <.link navigate={elem(@back, 0)} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {elem(@back, 1)}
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
          {gettext("Columns:")} <code dir="ltr" class="text-xs">{Enum.join(@columns, ", ")}</code>
        </p>
        <p class="text-sm text-muted">
          {gettext(
            "Fill in the template in a spreadsheet and save it as CSV (UTF-8). Empty cells keep the defaults; phone numbers can be written as you dial them."
          )}
          <a
            id="template"
            href={template_href(@template)}
            download={"#{@kind}.csv"}
            class="link link-primary"
          >
            {gettext("Download the template")}
          </a>
        </p>
        <.live_file_input upload={@uploads.csv} class="file-input w-full" />
        <p :for={e <- @uploads.csv.entries} class="text-xs text-muted">
          {e.client_name} · {e.progress}%
          <span :for={_ <- upload_errors(@uploads.csv, e)} class="text-error">
            {error_text(:too_large)}
          </span>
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
            data-confirm={gettext("Import these rows now?")}
          >
            {gettext("Import")}
          </.button>
          <.button :if={@done} id="again" phx-click="again">{gettext("Import another file")}</.button>
        </div>
        <p :if={@report.items == []} class="text-sm text-muted">{gettext("The file has no rows.")}</p>
        <div
          :if={@report.items != []}
          class="overflow-x-auto rounded-[12px] border border-hairline bg-base-100"
        >
          <table class="table table-sm">
            <tbody>
              <tr :for={{i, n} <- Enum.with_index(@report.items)} id={"row-#{n}"}>
                <td class="font-medium" dir="auto">{i.name}</td>
                <td>
                  <.import_status status={i.status} />
                </td>
                <td class="text-sm" dir="ltr">
                  <p :for={note <- i.notes}>{note}</p>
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
