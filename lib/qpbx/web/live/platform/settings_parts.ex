defmodule QPBX.Web.Platform.SettingsParts do
  @moduledoc """
  Forms of the platform settings page (`QPBX.Web.Platform.SettingsLive`), one per area: the
  sign-in check, updates, call records to syslog and mobile push. Their events go to the
  LiveView.
  """
  use QPBX.Web, :html
  alias QPBX.Core.PlatformSettings

  # Average times on a computer doing about 250,000 tries a second (measured in Chrome on a
  # desktop, 2026-12-08); the number is anywhere up to the strength, so twice that at most.
  @strengths [
    {100_000, :light},
    {250_000, :medium},
    {1_000_000, :strong},
    {2_000_000, :maximum}
  ]

  ## Sign-in protection

  attr :captcha_form, Phoenix.HTML.Form, required: true
  attr :captcha_default, :atom, required: true
  attr :settings, :any, required: true

  def captcha_form(assigns) do
    ~H"""
    <.form
      for={@captcha_form}
      id="captcha-form"
      phx-change="validate_captcha"
      phx-submit="save_captcha"
    >
      <.section
        title={gettext("Sign-in protection")}
        icon="hero-shield-check"
        hint={
          gettext(
            "The human check on the login and account setup pages. Proof of work runs in the browser with no outside service."
          )
        }
      >
        <div class="max-w-md">
          <.input
            field={@captcha_form[:captcha_provider]}
            type="select"
            label={gettext("Check")}
            prompt={gettext("As installed: %{name}", name: provider_label(@captcha_default))}
            options={Enum.map(PlatformSettings.captcha_providers(), &{provider_label(&1), &1})}
          />
        </div>
        <.input
          :if={outside?(@captcha_form, @captcha_default)}
          field={@captcha_form[:pow_with_captcha]}
          type="checkbox"
          label={gettext("Also require proof of work (both checks must pass)")}
        />
        <details
          :if={
            pow?(@captcha_form, @captcha_default) or
              (outside?(@captcha_form, @captcha_default) and
                 Phoenix.HTML.Form.normalize_value("checkbox", @captcha_form[:pow_with_captcha].value))
          }
          class="max-w-md mb-3"
          id="pow-strength"
          open={to_string(@captcha_form[:pow_max_number].value) not in ["", "nil"]}
        >
          <summary class="cursor-pointer text-sm font-medium mb-2">{gettext("Advanced")}</summary>
          <.input
            field={@captcha_form[:pow_max_number]}
            type="select"
            label={gettext("Proof-of-work strength")}
            prompt={gettext("Normal, about 1 s (the default)")}
            options={for {n, level} <- strengths(), do: {strength_label(level), n}}
          />
          <p class="text-xs text-muted -mt-1 mb-2">
            {gettext(
              "Stronger costs bots more on every attempt, and makes people wait longer on the sign-in pages (they see \"Checking security\" meanwhile). Average times on a computer; phones take a few times longer."
            )}
          </p>
        </details>
        <div :if={outside?(@captcha_form, @captcha_default)} class="grid sm:grid-cols-2 gap-x-4">
          <.input
            field={@captcha_form[:captcha_site_key]}
            label={gettext("Site key (outside services)")}
            dir="ltr"
          />
          <.input
            field={@captcha_form[:captcha_secret]}
            type="password"
            value=""
            label={
              if @settings.captcha_secret,
                do: gettext("Secret (saved; empty keeps it)"),
                else: gettext("Secret (outside services)")
            }
            autocomplete="new-password"
            dir="ltr"
          />
        </div>
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-captcha">{gettext("Save")}</.button>
        <.button
          type="button"
          phx-click="reset_captcha"
          id="reset-captcha"
          class="btn btn-ghost"
          data-confirm={gettext("Go back to the installation's sign-in check?")}
        >
          {gettext("Use the installation's settings")}
        </.button>
      </.form_actions>
    </.form>
    """
  end

  ## Emergency calls

  attr :recording_form, Phoenix.HTML.Form, required: true

  def recording_form(assigns) do
    ~H"""
    <.form for={@recording_form} id="recording-form" phx-submit="save_recording">
      <.section
        title={gettext("Emergency calls")}
        icon="hero-lifebuoy"
        hint={
          gettext(
            "Off, emergency calls are never recorded, whatever the companies' recording rules say. On, those rules apply to them too, and a company's admins can play the recordings."
          )
        }
      >
        <.input
          field={@recording_form[:record_emergency_calls]}
          type="checkbox"
          label={gettext("Record emergency calls")}
        />
        <p id="recording-warning" class="alert alert-warning text-sm">
          <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
          {gettext(
            "Recording emergency calls may break the law in some countries. Check the law where your customers are before you turn it on."
          )}
        </p>
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-recording">{gettext("Save")}</.button>
      </.form_actions>
    </.form>
    """
  end

  ## Updates

  attr :update_form, Phoenix.HTML.Form, required: true
  attr :release, :map, default: nil, doc: "`QPBX.Web.ServerInfo.release/0`; nil: not known"

  def update_form(assigns) do
    ~H"""
    <.form for={@update_form} id="update-form" phx-change="validate_update" phx-submit="save_update">
      <.section
        title={gettext("Updates")}
        icon="hero-arrow-path"
        hint={
          gettext(
            "New releases are installed by qpbx upgrade on the server: it checks the server and the release first, waits for calls to end, and puts the previous version back (and the database, if it changed) when anything fails after it, with an alert. Automatic updates run it at the chosen hour."
          )
        }
      >
        <.release_facts release={@release} />
        <div class="grid gap-4 sm:grid-cols-2 max-w-xl">
          <.input
            field={@update_form[:auto_update]}
            type="select"
            label={gettext("Automatic updates")}
            options={[
              {gettext("Off"), "off"},
              {gettext("Only tell me (an alert)"), "notify"},
              {gettext("Security releases only"), "security"},
              {gettext("Every release"), "all"}
            ]}
          />
          <.input
            field={@update_form[:auto_update_hour]}
            type="select"
            label={gettext("At (server time)")}
            options={for h <- 0..23, do: {String.pad_leading("#{h}", 2, "0") <> ":00", h}}
          />
        </div>
      </.section>
      <.section
        title={gettext("Operating system updates")}
        icon="hero-server-stack"
        hint={
          gettext(
            "Debian installs its updates by itself every day. Platform pages always say when some wait or a server needs a restart; notifications come once a week, and at once for a security update or a restart."
          )
        }
      >
        <div class="max-w-xs">
          <.input
            field={@update_form[:os_update_checks]}
            type="number"
            min="1"
            max="28"
            label={gettext("Checks a week")}
          />
        </div>
        <.input
          field={@update_form[:os_update_alerts]}
          type="checkbox"
          label={gettext("Notify the platform's admins")}
        />
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-update">{gettext("Save")}</.button>
      </.form_actions>
    </.form>
    """
  end

  ## Logs to an outside server (docs/LOGS.md)

  attr :syslog_form, Phoenix.HTML.Form, required: true
  attr :syslog_result, :any, default: nil
  attr :log_export, :map, required: true

  def syslog_form(assigns) do
    ~H"""
    <.form for={@syslog_form} id="syslog-form" phx-change="validate_syslog" phx-submit="save_syslog">
      <.section
        title={gettext("Logs to an outside server (syslog)")}
        icon="hero-document-text"
        hint={
          gettext(
            "A copy on your log server or SIEM, where nobody with access to this server can change or delete it. One line each (RFC 5424, records as JSON). Lines wait here while it cannot be reached; use TLS so none is read or lost on the way."
          )
        }
      >
        <.input
          field={@syslog_form[:syslog_enabled]}
          type="checkbox"
          label={gettext("Send call and fax records")}
        />
        <.input
          field={@syslog_form[:syslog_audit]}
          type="checkbox"
          label={gettext("Send the audit log (sign-ins, and every change with who made it)")}
        />
        <p
          :if={@syslog_form.data.syslog_audit}
          id="audit-export-state"
          class="text-xs text-muted mb-3"
        >
          <%= if @log_export.sent_at do %>
            {gettext("Last sent: %{at}. Waiting: %{count}.",
              at: local_time(@log_export.sent_at, nil),
              count: @log_export.waiting
            )}
          <% else %>
            {gettext("None sent yet. Waiting: %{count}.", count: @log_export.waiting)}
          <% end %>
        </p>
        <.input
          field={@syslog_form[:syslog_server_logs]}
          type="checkbox"
          label={gettext("Send this server's own logs (its services, SSH sign-ins, sudo)")}
        />
        <p
          :if={@syslog_form.data.syslog_server_logs}
          id="server-logs-state"
          class="text-xs text-muted mb-3"
        >
          <%= case @log_export.server do %>
            <% %{"error" => error} when is_binary(error) -> %>
              <span class="text-error">{gettext("Not running: %{reason}", reason: error)}</span>
            <% %{"on" => true} -> %>
              {gettext("The service that sends them is running.")}
            <% _ -> %>
              {gettext("Starting. If this stays, update the server.")}
          <% end %>
        </p>
        <div class="grid gap-4 sm:grid-cols-3 max-w-2xl">
          <.input field={@syslog_form[:syslog_host]} label={gettext("Server")} dir="ltr" />
          <.input
            field={@syslog_form[:syslog_transport]}
            type="select"
            label={gettext("Transport")}
            options={[{"UDP", "udp"}, {"TCP", "tcp"}, {gettext("TLS (encrypted)"), "tls"}]}
          />
          <.input
            field={@syslog_form[:syslog_port]}
            type="number"
            label={gettext("Port (empty: 514, or 6514 for TLS)")}
            dir="ltr"
          />
        </div>
        <.input
          field={@syslog_form[:syslog_ca_pem]}
          type="textarea"
          rows="3"
          label={
            gettext("Its certificate authority (PEM), when TLS uses a certificate you made yourself")
          }
          dir="ltr"
        />
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-syslog">{gettext("Save")}</.button>
        <.button type="button" id="test-syslog" phx-click="test_syslog">
          {gettext("Send a test line")}
        </.button>
      </.form_actions>
      <p :if={@syslog_result == :ok} id="syslog-ok" class="mt-4 text-sm text-success">
        <.icon name="hero-check-circle" class="size-4" />
        {gettext("Sent. Look for a line with message id test from qpbx.")}
      </p>
      <p :if={match?({:error, _}, @syslog_result)} id="syslog-error" class="mt-4 text-sm text-error">
        <.icon name="hero-exclamation-triangle" class="size-4" />
        {gettext("Not sent: %{reason}", reason: elem(@syslog_result, 1))}
      </p>
    </.form>
    """
  end

  ## Time, dates and language

  attr :defaults_form, Phoenix.HTML.Form, required: true
  attr :managed_by, :string, required: true

  def defaults_form(assigns) do
    ~H"""
    <.form for={@defaults_form} id="defaults-form" phx-submit="save_defaults">
      <.section
        title={gettext("Time, dates and language")}
        icon="hero-calendar-days"
        hint={
          gettext(
            "The time zone and language a new organization starts with; platform pages show times in this zone. Dates and the clock are for everyone, unless an organization has its own."
          )
        }
      >
        <div class="grid sm:grid-cols-2 gap-x-4">
          <.input field={@defaults_form[:default_timezone]} label={gettext("Time zone")} dir="ltr" />
          <.input
            field={@defaults_form[:default_locale]}
            type="select"
            label={gettext("Language")}
            options={QPBX.Web.Locale.options()}
          />
          <.input
            field={@defaults_form[:date_format]}
            type="select"
            label={gettext("Dates")}
            options={date_formats()}
            disabled={@managed_by != nil}
          />
          <.input
            field={@defaults_form[:clock]}
            type="select"
            label={gettext("Clock")}
            options={clocks()}
            disabled={@managed_by != nil}
          />
        </div>
        <p :if={@managed_by} id="clock-by-directory" class="text-sm text-muted">
          {gettext("Dates and clock are set for all cells on their directory:")}
          <a href={@managed_by <> "/platform/settings"} class="link" dir="ltr">{@managed_by}</a>
        </p>
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-defaults">{gettext("Save")}</.button>
      </.form_actions>
    </.form>
    """
  end

  ## Mobile push

  attr :push_form, Phoenix.HTML.Form, required: true

  def push_form(assigns) do
    ~H"""
    <.form for={@push_form} id="push-form" phx-change="validate_push" phx-submit="save_push">
      <.section
        title={gettext("Mobile push")}
        icon="hero-device-phone-mobile"
        hint={
          gettext(
            "Wakes a sleeping mobile app for an incoming call, through a push gateway that holds the app's push keys."
          )
        }
      >
        <div class="max-w-md">
          <.input
            field={@push_form[:push_provider]}
            type="select"
            label={gettext("Push")}
            options={[{gettext("Off"), "none"}, {gettext("Push gateway"), "gateway"}]}
          />
        </div>
        <div :if={to_string(@push_form[:push_provider].value) == "gateway"} id="push-gateway">
          <div class="max-w-xl">
            <.input
              field={@push_form[:push_url]}
              label={gettext("Gateway address")}
              dir="ltr"
              required
            />
          </div>
          <p class="text-xs text-muted -mt-1 mb-2">
            {gettext(
              "Each organization pastes its own token (made for its SIP domain) on its Mobile app page. A token is sent only to the gateway it was saved for: changing the address to another server makes every organization paste theirs again."
            )}
          </p>
          <.input
            field={@push_form[:push_notifications]}
            type="checkbox"
            label={gettext("Also push notifications (missed calls, voicemail, warnings)")}
          />
          <p class="text-xs text-muted -mt-1 mb-2">
            {gettext("Switch this on only when the gateway delivers notification pushes.")}
          </p>
        </div>
      </.section>
      <.form_actions>
        <.button variant="primary" id="save-push">{gettext("Save")}</.button>
      </.form_actions>
    </.form>
    """
  end

  defp strengths, do: @strengths

  # The check chosen here, or the installation's when nothing is chosen.
  defp chosen(form, default) do
    case Phoenix.HTML.Form.input_value(form, :captcha_provider) do
      v when v in [nil, ""] -> to_string(default)
      v -> to_string(v)
    end
  end

  defp pow?(form, default), do: chosen(form, default) == "pow"
  defp outside?(form, default), do: chosen(form, default) not in ["pow", "none"]

  defp strength_label(:light), do: gettext("Light (about 0.2 s)")
  defp strength_label(:medium), do: gettext("Medium (about 0.5 s)")
  defp strength_label(:strong), do: gettext("Strong (about 2 s)")
  defp strength_label(:maximum), do: gettext("Maximum (about 4 s)")

  defp provider_label(p) when is_atom(p), do: provider_label(Atom.to_string(p))
  defp provider_label("pow"), do: gettext("Proof of work (built in)")
  defp provider_label("turnstile"), do: "Cloudflare Turnstile"
  defp provider_label("friendly_captcha"), do: "Friendly Captcha"
  defp provider_label("captcha_eu"), do: "Captcha.eu"
  defp provider_label("none"), do: gettext("None")
  defp provider_label(other), do: other

  attr :release, :map, default: nil

  # What `qpbx status` shows on the server.
  defp release_facts(assigns) do
    ~H"""
    <dl :if={@release} id="release" class="mb-5 grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[auto_1fr]">
      <dt class="text-muted">{gettext("Installed")}</dt>
      <dd class="font-medium" dir="ltr">{@release.version}</dd>
      <dt class="text-muted">{gettext("Newest release")}</dt>
      <dd id="newest">
        <span :if={!@release.newest} class="text-muted">{gettext("Could not be checked")}</span>
        <span :if={@release.newest} dir="ltr">{@release.newest}</span>
        <span :if={QPBX.Web.ServerInfo.newer?(@release.newest, @release.version)} class="ms-2">
          <.chip tone={:warm}>{gettext("Run qpbx upgrade on the server")}</.chip>
        </span>
        <span
          :if={@release.newest && !QPBX.Web.ServerInfo.newer?(@release.newest, @release.version)}
          class="ms-2 text-muted"
        >
          {gettext("(installed)")}
        </span>
      </dd>
      <dt class="text-muted">{gettext("Last upgrade")}</dt>
      <dd id="last-upgrade">
        <span :if={!@release.last} class="text-muted">{gettext("None yet")}</span>
        <span :if={@release.last} dir="ltr">
          {@release.last.from} → {@release.last.to}, {@release.last.at}
        </span>
        <span :if={@release.last} class="ms-2">
          <.chip tone={upgrade_tone(@release.last.result)}>
            {upgrade_result(@release.last.result)}
          </.chip>
        </span>
        <span
          :if={@release.last && @release.last.reason not in [nil, ""]}
          class="block text-xs text-muted"
        >
          {@release.last.reason}
        </span>
      </dd>
    </dl>
    <p :if={!@release} id="release-unknown" class="mb-5 text-sm text-muted">
      {gettext(
        "This server was not set up by the installer: its version is the package Ansible installed."
      )}
    </p>
    """
  end

  defp upgrade_tone("upgraded"), do: :ok
  defp upgrade_tone("rolled back by hand"), do: :plain
  defp upgrade_tone(_), do: :danger

  defp upgrade_result("upgraded"), do: gettext("Upgraded")
  defp upgrade_result("rolled back"), do: gettext("Failed, rolled back")
  defp upgrade_result("rollback failed"), do: gettext("Failed, rollback failed")
  defp upgrade_result("rolled back by hand"), do: gettext("Rolled back by hand")
  defp upgrade_result(other), do: other
end
