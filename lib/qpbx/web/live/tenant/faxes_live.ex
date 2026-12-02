defmodule QPBX.Web.Tenant.FaxesLive do
  @moduledoc """
  The fax inbox (`/app/faxes`, `QPBX.Fax`): received faxes newest first, with the sender (its
  number and its machine's station id), the box, the pages and the result; a failed fax says
  why. Each opens as a PDF or downloads (`QPBX.Web.FaxController`). Admins see every box and
  remove faxes; users see the boxes that name them. New faxes appear as they arrive.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      QPBX.Events.subscribe(QPBX.Events.FaxReceived)
      QPBX.Events.subscribe(QPBX.Events.FaxSent)
    end

    %{current_scope: scope, current_account: user} = socket.assigns

    {:ok,
     socket
     |> allow_upload(:document,
       accept: ~w(.pdf .tif .tiff .jpg .jpeg .png),
       max_entries: 20,
       max_file_size: 20_000_000
     )
     |> assign(
       sending: false,
       page_title: gettext("Faxes"),
       boxes: Core.visible_fax_boxes(scope, user),
       admin: Core.User.role(user) == "tenant_admin",
       filters: %{},
       tz: user.tenant.timezone
     )
     |> load()}
  end

  defp load(socket) do
    %{current_scope: scope, current_account: user, filters: f} = socket.assigns
    assign(socket, faxes: QPBX.Fax.list(scope, user, f, limit: 200))
  end

  @impl true
  def handle_event("compose", _, socket),
    do: {:noreply, assign(socket, sending: !socket.assigns.sending)}

  def handle_event("validate_send", _, socket), do: {:noreply, socket}

  # The document goes to the fax area (checked and stored), the call to call control. The path
  # is LiveView's own upload file.
  # sobelow_skip ["Traversal.FileModule"]
  def handle_event("send", %{"send" => p}, socket) do
    %{current_scope: scope, current_account: user} = socket.assigns

    # One document, or several images that become one fax (a page each, in the order chosen).
    files =
      consume_uploaded_entries(socket, :document, fn %{path: path}, entry ->
        {:ok, {File.read!(path), entry.client_name}}
      end)

    result =
      if files != [] do
        attrs = %{
          "to" => p["to"],
          "fax_box_id" => p["box"],
          "documents" => Enum.map(files, &elem(&1, 0)),
          "filename" => files |> hd() |> elem(1)
        }

        QPBX.Fax.submit(scope, attrs, user, sent_by: user.name, report_email: user.email)
      end

    case result do
      {:ok, f} ->
        QPBX.Telephony.send_fax(f.id)

        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Fax to %{to} queued. You get an email when it is sent.", to: f.remote_number)
         )
         |> assign(sending: false)
         |> load()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      nil ->
        {:noreply,
         put_flash(socket, :error, gettext("Choose a document (PDF or TIFF) or images to send."))}
    end
  end

  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, socket |> assign(filters: Map.take(f, ~w(box status))) |> load()}

  def handle_event("delete", %{"id" => id}, %{assigns: %{admin: true}} = socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case QPBX.Fax.delete(scope, id, actor) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Fax removed.")) |> load()}
      _ -> {:noreply, put_flash(socket, :error, gettext("That fax could not be removed."))}
    end
  end

  def handle_event("delete", _, socket), do: {:noreply, socket}

  defp refusal(:fax_box), do: gettext("Choose a fax box to send from.")
  defp refusal(:number), do: gettext("That is not a number this company can dial.")

  defp refusal(:document_type),
    do:
      gettext(
        "Send one PDF or TIFF document, or up to 20 JPEG or PNG images (a page each), that can be read."
      )

  defp refusal(:too_large), do: gettext("The document is larger than 20 MB.")
  defp refusal(:no_fax), do: gettext("Your plan does not include fax.")
  defp refusal(_), do: gettext("The fax could not be queued.")

  @impl true
  def handle_info({:event, %QPBX.Events.FaxReceived{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info({:event, %QPBX.Events.FaxSent{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp status_tone(s) when s in ["received", "sent"], do: :ok
  defp status_tone("queued"), do: :warm
  defp status_tone(_), do: :danger

  defp status_label(%{status: "received"}), do: gettext("Received")
  defp status_label(%{status: "sent"}), do: gettext("Sent")
  defp status_label(%{status: "queued", attempts: 0}), do: gettext("Waiting to send")

  defp status_label(%{status: "queued", attempts: n}),
    do: gettext("Trying again (%{n} tries)", n: n)

  defp status_label(_), do: gettext("Failed")

  defp box_name(boxes, id) do
    case Enum.find(boxes, &(&1.id == id)) do
      nil -> "—"
      b -> b.name
    end
  end

  defp local(dt, tz) do
    case DateTime.shift_zone(dt, tz || "Etc/UTC") do
      {:ok, l} -> Calendar.strftime(l, "%Y-%m-%d %H:%M")
      _ -> Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Faxes")}
        <:subtitle>
          {gettext("Faxes your fax boxes received. Each one is also emailed to the box's recipients.")}
        </:subtitle>
        <:actions>
          <button
            :if={@boxes != []}
            type="button"
            phx-click="compose"
            class="btn btn-primary btn-sm"
            id="compose"
          >
            <.icon name="hero-paper-airplane" class="size-4" /> {gettext("Send a fax")}
          </button>
          <.link :if={@admin} navigate={~p"/app/fax-boxes"} class="btn btn-ghost btn-sm">
            <.icon name="hero-printer" class="size-4" /> {gettext("Fax boxes")}
          </.link>
        </:actions>
      </.header>

      <.form
        :if={@sending}
        for={%{}}
        as={:send}
        id="send-form"
        phx-change="validate_send"
        phx-submit="send"
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 mb-6 max-w-2xl space-y-3"
      >
        <div class="grid sm:grid-cols-2 gap-3">
          <label class="text-sm">
            <span class="block mb-1 text-muted">{gettext("From the fax box")}</span>
            <select name="send[box]" class="select w-full">
              <option :for={b <- @boxes} value={b.id}>{b.name}</option>
            </select>
          </label>
          <label class="text-sm">
            <span class="block mb-1 text-muted">{gettext("To the number")}</span>
            <input
              type="tel"
              name="send[to]"
              class="input w-full"
              dir="ltr"
              placeholder="036123456"
              required
            />
          </label>
        </div>
        <div>
          <span class="block mb-1 text-sm text-muted">
            {gettext("Document (PDF or TIFF), or images (JPEG or PNG, a page each); up to 20 MB")}
          </span>
          <.live_file_input upload={@uploads.document} class="file-input w-full" />
          <p :for={e <- @uploads.document.entries} class="text-xs text-muted mt-1">{e.client_name}</p>
        </div>
        <div class="flex gap-2">
          <.button variant="primary">{gettext("Send")}</.button>
          <button type="button" phx-click="compose" class="btn btn-ghost">{gettext("Cancel")}</button>
        </div>
      </.form>

      <.form for={%{}} as={:f} id="fax-filter" phx-change="filter" class="flex flex-wrap gap-3 mb-4">
        <select name="f[box]" class="select select-sm">
          <option value="">{gettext("All fax boxes")}</option>
          <option :for={b <- @boxes} value={b.id} selected={@filters["box"] == b.id}>{b.name}</option>
        </select>
        <select name="f[status]" class="select select-sm">
          <option value="">{gettext("Every fax")}</option>
          <option value="received" selected={@filters["status"] == "received"}>
            {gettext("Received")}
          </option>
          <option value="failed" selected={@filters["status"] == "failed"}>
            {gettext("Failed")}
          </option>
        </select>
      </.form>

      <p :if={@faxes == []} class="text-sm text-muted" id="no-faxes">{gettext("No faxes yet.")}</p>

      <div
        :if={@faxes != []}
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card overflow-x-auto"
      >
        <table class="table" id="faxes">
          <thead>
            <tr>
              <th>{gettext("When")}</th>
              <th>{gettext("Number")}</th>
              <th>{gettext("Fax box")}</th>
              <th>{gettext("Pages")}</th>
              <th>{gettext("Result")}</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={f <- @faxes} id={"fax-#{f.id}"}>
              <td class="whitespace-nowrap tabular-nums">
                <.icon
                  name={
                    if f.direction == "out", do: "hero-arrow-up-right", else: "hero-arrow-down-left"
                  }
                  class="size-4 text-muted"
                />
                {local(f.received_at, @tz)}
              </td>
              <td>
                <span dir="ltr">{f.remote_number || "—"}</span>
                <span :if={f.remote_station} class="block text-xs text-muted" dir="ltr">
                  {f.remote_station}
                </span>
              </td>
              <td>{box_name(@boxes, f.fax_box_id)}</td>
              <td class="tabular-nums">{f.pages}</td>
              <td>
                <.chip tone={status_tone(f.status)}>{status_label(f)}</.chip>
                <span
                  :if={f.status in ["failed", "queued"] and f.result_text}
                  class="block text-xs text-muted"
                >
                  {f.result_text}
                </span>
              </td>
              <td class="whitespace-nowrap text-end">
                <a
                  :if={f.storage_key}
                  href={~p"/app/faxes/#{f.id}/document"}
                  target="_blank"
                  rel="noopener"
                  class="btn btn-ghost btn-xs"
                  id={"view-#{f.id}"}
                >
                  <.icon name="hero-eye" class="size-4" /> {gettext("View")}
                </a>
                <a
                  :if={f.storage_key}
                  href={~p"/app/faxes/#{f.id}/document?#{%{download: 1}}"}
                  class="btn btn-ghost btn-xs"
                >
                  <.icon name="hero-arrow-down-tray" class="size-4" /> PDF
                </a>
                <button
                  :if={@admin}
                  type="button"
                  phx-click="delete"
                  phx-value-id={f.id}
                  class="btn btn-ghost btn-xs text-error"
                  data-confirm={gettext("Remove this fax?")}
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end
end
