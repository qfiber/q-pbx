defmodule QPBX.Web.Platform.EmailsLive do
  @moduledoc """
  Platform admin: the emails the platform sends (`/platform/emails`), reworded per language.
  Pick an email and a language, change the subject and text (placeholders in braces), see the
  preview with example values, save, or go back to the built-in text. Tenant admins never see
  this page.
  """
  use QPBX.Web, :live_view
  alias QPBX.Notify
  alias QPBX.Web.Locale

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> managed(~w(save reset))
       |> assign(page_title: gettext("Emails"), templates: Notify.list_email_templates())}

  @impl true
  def handle_params(params, _uri, socket) do
    kinds = Notify.email_kinds()
    locales = Enum.map(Locale.options(), &elem(&1, 1))
    kind = if params["kind"] in kinds, do: params["kind"], else: hd(kinds)
    locale = if params["locale"] in locales, do: params["locale"], else: socket.assigns.locale
    {:noreply, socket |> assign(kind: kind, edit_locale: locale) |> editing(%{})}
  end

  defp editing(socket, attrs) do
    %{kind: kind, edit_locale: locale} = socket.assigns
    cs = Notify.change_email_template(kind, locale, attrs)
    cs = if attrs == %{}, do: cs, else: Map.put(cs, :action, :validate)

    assign(socket,
      form: to_form(cs, as: :template),
      preview: preview(kind, locale, cs),
      edited:
        Enum.any?(
          socket.assigns.templates,
          &(&1.kind == kind and &1.locale == locale and &1.edited)
        )
    )
  end

  # The preview renders what is typed, with example values, as the email will look.
  defp preview(kind, locale, cs) do
    template = %{
      subject: Ecto.Changeset.get_field(cs, :subject) || "",
      body: Ecto.Changeset.get_field(cs, :body) || ""
    }

    m =
      Notify.render_email(kind, locale, Notify.email_sample(kind),
        template: template,
        logo_src: ~p"/images/email-logo.png",
        tone: if(String.starts_with?(kind, "alert_") and kind != "alert_resolved", do: :warning),
        heading: if(String.starts_with?(kind, "alert_"), do: Notify.email_sample(kind)["title"]),
        badge: if(String.starts_with?(kind, "alert_"), do: Notify.email_sample(kind)["severity"])
      )

    %{
      subject: m.subject,
      html: m.html,
      dir: Enum.find_value(Locale.all(), "ltr", &(&1.code == locale && &1.dir))
    }
  end

  @impl true
  def handle_event("pick", %{"pick" => %{"locale" => locale}}, socket),
    do:
      {:noreply,
       push_patch(socket, to: ~p"/platform/emails?kind=#{socket.assigns.kind}&locale=#{locale}")}

  def handle_event("validate", %{"template" => attrs}, socket),
    do: {:noreply, editing(socket, attrs)}

  def handle_event("save", %{"template" => attrs}, socket) do
    %{kind: kind, edit_locale: locale, current_account: actor} = socket.assigns

    case Notify.save_email_template(kind, locale, attrs, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Saved. The next %{email} email uses it.", email: label(kind))
         )
         |> assign(templates: Notify.list_email_templates())
         |> editing(%{})}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate), as: :template))}
    end
  end

  def handle_event("reset", _params, socket) do
    %{kind: kind, edit_locale: locale, current_account: actor} = socket.assigns
    :ok = Notify.reset_email_template(kind, locale, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("Back to the built-in text."))
     |> assign(templates: Notify.list_email_templates())
     |> editing(%{})}
  end

  defp label("setup_link"), do: gettext("Account setup link")
  defp label("setup_link_moved"), do: gettext("Account setup link after a move")
  defp label("voicemail"), do: gettext("New voicemail")
  defp label("fax_received"), do: gettext("New fax")
  defp label("fax_report"), do: gettext("Fax sent or not")
  defp label("fax_refused_not_allowed"), do: gettext("Not faxed: sender not allowed")
  defp label("fax_refused_number"), do: gettext("Not faxed: no fax number")
  defp label("fax_refused_file_type"), do: gettext("Not faxed: wrong kind of file")
  defp label("fax_refused_no_file"), do: gettext("Not faxed: nothing attached")
  defp label("fax_refused_documents"), do: gettext("Not faxed: document cannot be read")
  defp label("fax_refused_too_large"), do: gettext("Not faxed: document too large")
  defp label("fax_refused_recipients"), do: gettext("Not faxed: too many numbers")
  defp label("alert_raised"), do: gettext("Alert raised")
  defp label("alert_repeated"), do: gettext("Alert repeated")
  defp label("alert_resolved"), do: gettext("Alert resolved")
  defp label("test"), do: gettext("Test email")

  defp hint("setup_link"), do: gettext("Sent to a new user to choose a password and set up 2FA.")

  defp hint("setup_link_moved"),
    do:
      gettext("Sent by a directory to a reseller's admin who has signed in at a cell until now.")

  defp hint("voicemail"), do: gettext("Sent when a mailbox with an email address gets a message.")

  defp hint("fax_report"),
    do: gettext("Sent to whoever sent a fax: whether it went, and why not.")

  defp hint("fax_refused_" <> _),
    do: gettext("Sent to whoever emailed a document to a fax address that could not be faxed.")

  defp hint("fax_received"), do: gettext("Sent to a fax box's recipients with each fax as a PDF.")
  defp hint("alert_raised"), do: gettext("Sent when an alert starts.")
  defp hint("alert_repeated"), do: gettext("Sent when an open alert happens again.")
  defp hint("alert_resolved"), do: gettext("Sent when an alert is back to normal.")
  defp hint("test"), do: gettext("Sent by “Send a test email” on the settings page.")

  defp edited_in(templates, kind),
    do: for(t <- templates, t.kind == kind and t.edited, do: Locale.name(t.locale))

  @impl true
  # sobelow_skip ["XSS.Raw"]
  # The preview is the email's HTML from QPBX.Notify.EmailLayout, which escapes every text.
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Emails")}
        <:subtitle>
          {gettext(
            "The words of the emails the platform sends, in each language. Untouched ones use the built-in text."
          )}
        </:subtitle>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <div class="grid lg:grid-cols-[18rem_1fr] gap-6 items-start">
        <nav
          class="rounded-[12px] border border-hairline bg-base-100 p-2"
          aria-label={gettext("Emails")}
        >
          <.link
            :for={kind <- Notify.email_kinds()}
            patch={~p"/platform/emails?kind=#{kind}&locale=#{@edit_locale}"}
            id={"email-#{kind}"}
            class={[
              "block rounded-[8px] px-3 py-2 hover:bg-base-200",
              kind == @kind && "bg-base-200 font-semibold"
            ]}
          >
            {label(kind)}
            <span :if={edited_in(@templates, kind) != []} class="block text-xs text-muted font-normal">
              {gettext("Reworded: %{languages}",
                languages: Enum.join(edited_in(@templates, kind), ", ")
              )}
            </span>
          </.link>
        </nav>

        <div class="space-y-6 min-w-0">
          <form id="pick-form" phx-change="pick" class="max-w-xs">
            <.input
              name="pick[locale]"
              id="pick_locale"
              value={@edit_locale}
              type="select"
              label={gettext("Language")}
              options={Locale.options()}
            />
          </form>

          <.form for={@form} id="template-form" phx-change="validate" phx-submit="save">
            <.section title={label(@kind)} icon="hero-envelope" hint={hint(@kind)}>
              <fieldset disabled={@managed_by != nil}>
                <.input field={@form[:subject]} label={gettext("Subject")} dir={@preview.dir} />
                <.input
                  field={@form[:body]}
                  type="textarea"
                  rows="10"
                  label={gettext("Text")}
                  dir={@preview.dir}
                  class="w-full textarea font-mono text-sm"
                />
              </fieldset>
              <p class="text-sm text-muted">
                {gettext("Placeholders:")}
                <code :for={p <- Notify.email_placeholders(@kind)} class="ms-1" dir="ltr">
                  {"{" <> p <> "}"}{if p in Notify.email_required(@kind), do: "*"}
                </code>
                <span :if={Notify.email_required(@kind) != []}>{gettext("(* must stay)")}</span>
              </p>
            </.section>
            <.form_actions :if={!@managed_by}>
              <.button
                :if={@edited}
                type="button"
                phx-click="reset"
                id="reset-template"
                data-confirm={gettext("Go back to the built-in text for this language?")}
              >
                {gettext("Back to the built-in text")}
              </.button>
              <.button variant="primary">{gettext("Save")}</.button>
            </.form_actions>
          </.form>

          <section class="space-y-2" id="preview">
            <h3 class="text-sm font-semibold text-muted">
              {gettext("Preview, with example values")}
            </h3>
            <p class="text-sm" dir={@preview.dir}>
              <span class="text-muted">{gettext("Subject")}:</span>
              <span class="font-semibold">{@preview.subject}</span>
            </p>
            <div class="rounded-[12px] overflow-hidden border border-hairline">
              {raw(@preview.html)}
            </div>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
