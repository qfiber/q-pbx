defmodule QPBX.Web.Platform.BackupsLive do
  @moduledoc """
  The backups in detail, from the files the backup jobs leave (`QPBX.Web.Health.Backups`): for
  the database and the files, the recent runs with how long each took and why one failed, the
  output of the last failed run and of the last run, and the backups the repository holds.
  """
  use QPBX.Web, :live_view
  alias QPBX.Web.Health.Backups

  @impl true
  def mount(_params, _session, socket) do
    dir = Backups.status_dir()

    {:ok,
     assign(socket,
       page_title: gettext("Backups"),
       configured: dir != nil and Backups.setup(dir) != nil,
       setup: dir && Backups.setup(dir),
       kinds: if(dir, do: Backups.details(dir), else: [])
     )}
  end

  @impl true
  def handle_event("run", %{"kind" => kind}, socket) do
    dir = Backups.status_dir()

    case dir && Backups.request(dir, kind, socket.assigns.current_account) do
      :ok ->
        {:noreply,
         socket
         |> assign(kinds: Backups.details(dir))
         |> put_flash(
           :info,
           gettext("Started. It takes a few minutes; reload this page to see the result.")
         )}

      {:error, :running} ->
        {:noreply, put_flash(socket, :error, gettext("That backup is already running."))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Backups are not set up on this server."))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Backups")}
        <:subtitle>
          {gettext("The database and the files are backed up every night; either can run now too.")}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/platform/health"} class="btn btn-ghost">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Server health")}
          </.link>
        </:actions>
      </.header>

      <div :if={!@configured} id="not-configured" class="card bg-base-100 p-5">
        <.section title={gettext("Turn backups on")} icon="hero-circle-stack">
          <.live_component
            module={QPBX.Web.Platform.BackupSetup}
            id="backup-setup"
            account={@current_account}
          />
        </.section>
      </div>

      <div :if={@setup} id="setup" class="card bg-base-100 p-5">
        <.section title={gettext("Setup")} icon="hero-cog-6-tooth">
          <dl class="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[auto_1fr]">
            <dt class="text-muted">{gettext("Target")}</dt>
            <dd dir="ltr" class="break-all">{@setup["target"]}</dd>
            <dt class="text-muted">{gettext("Schedule (server time)")}</dt>
            <dd>
              {gettext("Database %{db}, files %{files}",
                db: clock(@setup["db_time"]),
                files: clock(@setup["files_time"])
              )}
            </dd>
            <dt class="text-muted">{gettext("Kept")}</dt>
            <dd>
              {gettext(
                "Database: the last %{full} weekly full backups with everything since. Files: %{daily} daily, %{weekly} weekly, %{monthly} monthly copies.",
                full: @setup["keep_full"],
                daily: @setup["keep_daily"],
                weekly: @setup["keep_weekly"],
                monthly: @setup["keep_monthly"]
              )}
            </dd>
            <dt class="text-muted">{gettext("Lock")}</dt>
            <dd id="lock">
              {if to_string(@setup["lock_days"]) in ["", "0"],
                do: gettext("None: this server's key could delete its backups."),
                else:
                  gettext("The storage refuses to delete backups younger than %{days} days.",
                    days: @setup["lock_days"]
                  )}
            </dd>
          </dl>
        </.section>
      </div>

      <div :for={k <- @kinds} id={"backup-#{k.kind}"} class="card bg-base-100 p-5 space-y-4">
        <.section title={kind_title(k.kind)} icon={kind_icon(k.kind)} hint={kind_hint(k.kind)}>
          <div class="mb-3 flex flex-wrap items-center gap-3">
            <.button
              :if={!k.running}
              id={"run-#{k.kind}"}
              phx-click="run"
              phx-value-kind={k.kind}
              data-confirm={gettext("Start this backup now?")}
            >
              <.icon name="hero-play" class="size-4" /> {gettext("Back up now")}
            </.button>
            <span :if={k.running} id={"running-#{k.kind}"} class="text-sm">
              <.chip tone={:accent}>{gettext("Running")}</.chip>
              <span class="ms-2 text-muted" dir="ltr">
                {gettext("since %{time}", time: local_time(k.running, nil, :clock))}
              </span>
            </span>
          </div>
          <p :if={k.runs == []} class="text-sm text-muted">{gettext("No backup has run yet.")}</p>

          <.table
            :if={k.runs != []}
            id={"runs-#{k.kind}"}
            rows={Enum.with_index(k.runs)}
            row_id={fn {_, i} -> "run-#{k.kind}-#{i}" end}
          >
            <:col :let={{run, _}} label={gettext("Started")}>
              <span dir="ltr">{local_time(run.at, nil, :datetime)}</span>
            </:col>
            <:col :let={{run, _}} label={gettext("Result")}>
              <.chip tone={if run.ok, do: :ok, else: :danger}>
                {if run.ok, do: gettext("Succeeded"), else: gettext("Failed")}
              </.chip>
            </:col>
            <:col :let={{run, _}} label={gettext("Took")}>
              <span :if={is_integer(run.seconds)} dir="ltr">{duration(run.seconds)}</span>
            </:col>
            <:col :let={{run, _}} label={gettext("Last line")}>
              <span class="text-xs text-muted break-all" dir="ltr">{run.detail}</span>
            </:col>
          </.table>
        </.section>

        <.output
          :if={k.failed_log}
          id={"failed-log-#{k.kind}"}
          title={gettext("Output of the last failed run")}
          body={k.failed_log}
          open={match?([%{ok: false} | _], k.runs)}
        />
        <.output
          :if={k.log}
          id={"log-#{k.kind}"}
          title={gettext("Output of the last run")}
          body={k.log}
        />
        <.output :if={k.info} id={"info-#{k.kind}"} title={gettext("Backups held")} body={k.info} />
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :body, :string, required: true
  attr :open, :boolean, default: false

  defp output(assigns) do
    ~H"""
    <details id={@id} open={@open}>
      <summary class="cursor-pointer text-sm font-medium">{@title}</summary>
      <pre class="mt-2 bg-base-200 p-3 text-xs overflow-auto max-h-96" dir="ltr">{@body}</pre>
    </details>
    """
  end

  # systemd's "*-*-* 01:30:00" as 01:30; anything else as written.
  defp clock(calendar) do
    case Regex.run(~r/^\*-\*-\* (\d\d:\d\d)(:00)?$/, to_string(calendar)) do
      [_, hm | _] -> hm
      _ -> calendar
    end
  end

  defp kind_title("db"), do: gettext("Database")
  defp kind_title(_), do: gettext("Files")

  defp kind_icon("db"), do: "hero-circle-stack"
  defp kind_icon(_), do: "hero-folder"

  defp kind_hint("db"),
    do:
      gettext(
        "pgBackRest: a full backup on Sundays, the changes since then on other nights; the database's changes are archived all day, so a restore reaches any moment."
      )

  defp kind_hint(_),
    do:
      gettext(
        "restic: the settings (/etc/qpbx) and the data folder (recordings, voicemail, faxes)."
      )
end
