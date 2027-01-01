defmodule QPBX.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Boundary,
    top_level?: true,
    deps: [
      QPBX.Repo,
      QPBX.Core,
      QPBX.Directory,
      QPBX.Firewall,
      QPBX.Edge,
      QPBX.Telephony,
      QPBX.Fax,
      QPBX.Integrations,
      QPBX.Web
    ]

  use Application

  @impl true
  def start(_type, _args) do
    # Off in tests: their actions are tested directly, and they would react to every test.
    workers? = Application.get_env(:qpbx, :edge_workers, true)

    # Once per cell (QPBX.Core.Leader): call control, Kamailio's reloads, bans and presence,
    # the trunk monitor, outgoing webhooks, syslog and alert sources. A single server runs
    # them itself.
    once =
      if(workers?,
        do: [
          QPBX.Edge.Reloader,
          QPBX.Edge.Bans,
          QPBX.Edge.Presence,
          QPBX.Edge.TrunkMonitor,
          # Off in tests too: they call QPBX.Integrations.Webhooks.dispatch/1 directly.
          QPBX.Integrations.Webhooks.Dispatcher,
          QPBX.Integrations.Crm.Listener,
          # Call and fax records to syslog (off unless set in the platform settings).
          QPBX.Integrations.Syslog,
          QPBX.Notify.Sources
        ],
        else: []
      ) ++
        QPBX.Telephony.control_children() ++
        if(workers?,
          do: [QPBX.Directory.Heartbeat, QPBX.Directory.Watch, QPBX.Moves.Follow],
          else: []
        )

    children = [
      QPBX.Web.Telemetry,
      QPBX.Repo,
      QPBX.Core.Vault,
      {Oban, Application.fetch_env!(:qpbx, Oban)},
      {Phoenix.PubSub, name: QPBX.PubSub},
      QPBX.Core.Cluster,
      QPBX.Core.SessionSweeper,
      QPBX.Firewall.Sync,
      QPBX.Telephony,
      {Task.Supervisor, name: QPBX.Moves.Tasks},
      {QPBX.Core.Leader, once},
      if(workers?, do: {Task, &QPBX.Directory.tell_nginx/0}),
      QPBX.Notify.Push.Breaker,
      QPBX.Web.Health,
      QPBX.Web.SessionReaper,
      QPBX.Web.Captcha.PowStore,
      QPBX.Web.Api.RateLimit,
      # Faxes sent by email, where Postfix hands them over (nil without its port).
      QPBX.Fax.MailDoor.child_spec(queue: &QPBX.Telephony.send_fax/1),
      QPBX.Directory.children(),
      QPBX.Web.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: QPBX.Supervisor]
    Supervisor.start_link(children |> List.flatten() |> Enum.filter(& &1), opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    QPBX.Web.Endpoint.config_change(changed, removed)
    :ok
  end
end
