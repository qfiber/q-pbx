defmodule QPBX.Web do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use QPBX.Web, :controller
      use QPBX.Web, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  use Boundary,
    # Repo only for the health check's SELECT 1 and Oban backlog count; no area tables.
    deps: [
      QPBX.Core,
      QPBX.Billing,
      QPBX.Directory,
      QPBX.Notify,
      QPBX.Firewall,
      QPBX.Edge,
      QPBX.Telephony,
      QPBX.Fax,
      QPBX.Reach,
      QPBX.Integrations,
      QPBX.Migration,
      QPBX.Moves,
      QPBX.Provisioning,
      QPBX.Events,
      QPBX.Repo
    ],
    exports: [Endpoint, Telemetry, Health, Api.RateLimit]

  @doc """
  Absolute URL of an account's setup link, on its company's or reseller's own domain once that
  has its certificate (`QPBX.Core.portal_url/1`); usable without the web server (release CLI).
  """
  def setup_url(account, token), do: QPBX.Core.portal_url(account) <> "/setup/" <> token

  @doc "Emails `account` its setup link (token from `QPBX.Core.issue_setup_link/2`); returns the URL."
  def send_setup_link(account, token) do
    url = setup_url(account, token)
    {:ok, _job} = QPBX.Notify.deliver_setup_link(account, url, link_kind(account))
    url
  end

  # On the directory, of someone who goes on signing in at their cell until this is done.
  defp link_kind(%QPBX.Core.ResellerAdmin{handed_up: true}),
    do: if(QPBX.Directory.enabled?(), do: "setup_link_moved", else: "setup_link")

  defp link_kind(_account), do: "setup_link"

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt theme.js)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]

      use Gettext, backend: QPBX.Web.Gettext

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  @doc """
  A `/v1` controller: JSON only, its actions described by `operation/1` (scope, audience,
  OpenAPI), the key's scope checked before the action, idempotency keys on POST.
  """
  def api_controller do
    quote do
      use Phoenix.Controller, formats: [:json]
      import Plug.Conn

      import QPBX.Web.Api.Helpers
      alias QPBX.Web.Api.{Page, Schemas}

      plug QPBX.Web.Api.Authorize
      plug QPBX.Web.Api.Idempotency
      action_fallback QPBX.Web.Api.Fallback

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView
      import QPBX.Web.LiveHelpers

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      # Import convenience functions from controllers
      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      # Include general helpers for rendering HTML
      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      # Translation
      use Gettext, backend: QPBX.Web.Gettext

      # HTML escaping functionality
      import Phoenix.HTML
      # Core UI components
      import QPBX.Web.CoreComponents
      import QPBX.Web.UI

      # Common modules used in templates
      alias Phoenix.LiveView.JS
      alias QPBX.Web.{Layouts, PagedTable}

      # Routes generation with the ~p sigil
      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: QPBX.Web.Endpoint,
        router: QPBX.Web.Router,
        statics: QPBX.Web.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
