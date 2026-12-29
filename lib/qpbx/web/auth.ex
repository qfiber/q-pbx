defmodule QPBX.Web.Auth do
  @moduledoc """
  Portal sessions for platform admins and tenant users.

  A login is two steps when 2FA applies: the password puts a short-lived "pending" account in
  the cookie, and only a valid TOTP code starts a real session. Real sessions live in the
  database (`QPBX.Core.Sessions`): the cookie holds only a random token, every request and
  every LiveView event checks it, and revoking it disconnects the browser's live pages
  (their socket id is `sessions:<session id>`).
  """
  use QPBX.Web, :verified_routes
  use Gettext, backend: QPBX.Web.Gettext
  import Plug.Conn
  import Phoenix.Controller
  alias QPBX.Core
  alias QPBX.Core.{IP, PlatformAdmin, ResellerAdmin, User}
  alias QPBX.Web.{CellPage, Locale}

  @pending_max_age 300

  ## Session lifecycle

  @doc """
  Password accepted: the account waits for its second step. Every account has one: without it
  yet, it is set up before any session starts.
  """
  def after_password(conn, account) do
    conn = conn |> restart(account) |> put_pending(account)

    if Core.two_factor?(account),
      do: redirect(conn, to: ~p"/2fa"),
      else: redirect(conn, to: ~p"/2fa/setup")
  end

  @doc "Signed in through the company's single sign-on: its provider did the second factor."
  def after_sso(conn, %User{} = user), do: conn |> restart(user) |> log_in(user, "sso")

  @doc "Writes a single sign-on that failed, and why, into the company's audit log."
  def sso_failed(conn, tenant, reason) do
    meta = %{ip: IP.to_string(conn.remote_ip), user_agent: user_agent(conn), kind: :sso}
    reason = if is_atom(reason), do: reason, else: inspect(reason)

    {:ok, _} =
      Core.audit({:system, "login"}, "account.sso_failed", tenant, Map.put(meta, :reason, reason))

    conn
  end

  @doc "Password just set through a setup link: go to 2FA enrolment."
  def start_enrolment(conn, account) do
    conn
    |> restart(account)
    |> put_pending(account)
    |> redirect(to: ~p"/2fa/setup")
  end

  @doc """
  Starts the account's session and writes the audit entry `account.login` (IP, browser and
  `method`, the second step used: `"totp"`, `"passkey"`, `"recovery"`, `"none"`, or `"sso"`).
  """
  def log_in(conn, account, method \\ "none") do
    meta = %{ip: IP.to_string(conn.remote_ip), user_agent: user_agent(conn)}
    {token, session} = Core.create_session(account, meta)
    {:ok, _} = Core.audit(account, "account.login", account, Map.put(meta, :method, method))
    signed_in(conn, account, token, session)
  end

  @doc """
  In a cell: someone the directory vouched for (`QPBX.Directory.take_pass/1`), signed in: the second factor was
  asked for there. `{:ok, conn}` or `{:error, reason}` as `QPBX.Directory.enter/2`.
  """
  def enter(conn, person) do
    meta = %{ip: IP.to_string(conn.remote_ip), user_agent: user_agent(conn)}

    with {:ok, account, token, session} <- QPBX.Directory.enter(person, meta),
         do: {:ok, conn |> restart(account) |> signed_in(account, token, session, page(person))}
  end

  # The page the directory asked for, if it is one of those it may.
  defp page(%{kind: kind, page: page}), do: if(CellPage.known?(kind, page), do: page)

  defp signed_in(conn, account, token, session, page \\ nil) do
    conn
    |> delete_session(:pending)
    |> configure_session(renew: true)
    |> put_session(:session_token, token)
    |> put_session(:live_socket_id, socket_id(session.id))
    |> redirect(to: page || home_path(account))
  end

  def log_out(conn) do
    if token = get_session(conn, :session_token), do: Core.end_session(token)
    locale = get_session(conn, :locale)
    path = login_path(conn.assigns.current_account)
    conn |> renew_session() |> put_session(:locale, locale) |> redirect(to: path)
  end

  @doc "Topic every LiveView of one session listens on; a broadcast there disconnects them."
  def socket_id(session_id), do: "sessions:" <> session_id

  @doc """
  Writes the audit entry `account.login_failed` for a wrong password or code (`kind`
  `:password` or `:totp`); `account` is nil when the email matched none. What was typed is
  never written.
  """
  def login_failed(conn, account, kind) do
    meta = %{ip: IP.to_string(conn.remote_ip), user_agent: user_agent(conn), kind: kind}
    {:ok, _} = Core.audit({:system, "login"}, "account.login_failed", account, meta)
    conn
  end

  defp user_agent(conn),
    do:
      conn
      |> get_req_header("user-agent")
      |> List.first()
      |> then(&(&1 && String.slice(&1, 0, 255)))

  # New session id; keep a language chosen in this browser, else the account's or tenant's.
  defp restart(conn, account) do
    locale = get_session(conn, :locale) || account.locale || locale_of(account)
    conn |> renew_session() |> put_session(:locale, locale)
  end

  defp renew_session(conn), do: conn |> configure_session(renew: true) |> clear_session()

  defp put_pending(conn, account),
    do: put_session(conn, :pending, {kind(account), account.id, System.os_time(:second)})

  @doc "The account waiting for its TOTP step, if still fresh."
  def pending_account(conn) do
    with {kind, id, at} <- get_session(conn, :pending),
         true <- System.os_time(:second) - at <= @pending_max_age do
      load(kind, id)
    else
      _ -> nil
    end
  end

  @doc "The sign-in page of the account whose TOTP step this was, also when it took too long."
  def pending_login_path(conn) do
    case get_session(conn, :pending) do
      {kind, _id, _at} -> login_path(kind)
      nil -> login_path(nil)
    end
  end

  ## Plugs and LiveView hooks

  def fetch_current_account(conn, _opts) do
    case Core.fetch_session(get_session(conn, :session_token)) do
      {:ok, account, session} ->
        conn
        |> assign(:current_account, account)
        |> assign(:current_session, session)
        |> assign(:current_scope, Core.scope_for(account))

      :error ->
        conn |> delete_session(:session_token) |> assign(:current_account, nil)
    end
  end

  def require_platform_admin(conn, _opts),
    do: require_kind(conn, PlatformAdmin, ~p"/platform/login")

  def require_reseller_admin(conn, _opts),
    do: require_kind(conn, ResellerAdmin, ~p"/reseller/login")

  @doc "A company's user, or its reseller's admin who opened its portal (`open_tenant/2`)."
  def require_tenant_user(%{assigns: %{current_account: %ResellerAdmin{} = admin}} = conn, _) do
    case Core.act_in_tenant(admin, get_session(conn, :acting_tenant)) do
      {:ok, acting} ->
        assign(conn, current_account: acting, current_scope: Core.scope_for(acting))

      :error ->
        conn |> redirect(to: ~p"/reseller") |> halt()
    end
  end

  def require_tenant_user(conn, _opts), do: require_kind(conn, User, ~p"/login")

  @doc "Opens the portal of one of the reseller admin's companies as its admin (audited), or `:error`."
  def open_tenant(conn, id) do
    admin = conn.assigns.current_account

    with {:ok, %{tenant: t}} <- Core.act_in_tenant(admin, id) do
      {:ok, _} = Core.audit(admin, "tenant.open", t, %{})
      {:ok, conn |> put_session(:acting_tenant, t.id) |> reload_live_pages()}
    end
  end

  def leave_tenant(conn), do: conn |> delete_session(:acting_tenant) |> reload_live_pages()

  # Other tabs of this session reconnect with the new cookie: none keeps showing the last company.
  defp reload_live_pages(conn) do
    QPBX.Web.Endpoint.broadcast(socket_id(conn.assigns.current_session.id), "disconnect", %{})
    conn
  end

  defp require_kind(conn, struct, login_path) do
    case conn.assigns[:current_account] do
      %{__struct__: ^struct} -> conn
      _ -> conn |> redirect(to: login_path) |> halt()
    end
  end

  @check_every 30_000

  # :tenant_admin pages change the tenant's telephony configuration: tenant admins only.
  def on_mount(:tenant_admin, params, session, socket) do
    case on_mount(:tenant_user, params, session, socket) do
      {:cont, %{assigns: %{current_account: user}} = socket} ->
        if User.role(user) == "tenant_admin",
          do: {:cont, socket},
          else:
            {:halt,
             socket
             |> Phoenix.LiveView.put_flash(
               :error,
               gettext("Only organization admins can open this page.")
             )
             |> Phoenix.LiveView.redirect(to: ~p"/app")}

      halt ->
        halt
    end
  end

  def on_mount(kind, _params, session, socket)
      when kind in [:platform_admin, :reseller_admin, :tenant_user] do
    locale = session["locale"] || Locale.default()
    Gettext.put_locale(QPBX.Web.Gettext, locale)
    expected = expected(kind)
    token = session["session_token"]

    case Core.fetch_session(token) do
      {:ok, %ResellerAdmin{} = admin, current} when kind == :tenant_user ->
        mount_acting(
          socket,
          Core.act_in_tenant(admin, session["acting_tenant"]),
          current,
          token,
          locale
        )

      {:ok, %{__struct__: ^expected} = account, current} ->
        if admin_ip_ok?(kind, socket),
          do: {:cont, mount_account(socket, account, current, token, locale)},
          else: {:halt, Phoenix.LiveView.redirect(socket, to: "/")}

      _ ->
        {:halt, Phoenix.LiveView.redirect(socket, to: login_path(kind))}
    end
  end

  # A platform admin who has not accepted the current terms sees only the welcome page; the
  # dashboard opens it too until its steps are finished.
  def on_mount(:platform_welcome, _params, _session, socket) do
    view = socket.view

    cond do
      view == QPBX.Web.Platform.WelcomeLive ->
        {:cont, socket}

      not Core.terms_accepted?(socket.assigns.current_account) ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/platform/welcome")}

      view == QPBX.Web.Platform.DashboardLive and
          is_nil(Core.platform_settings().welcome_finished_at) ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/platform/welcome?step=region")}

      true ->
        {:cont, socket}
    end
  end

  # A person's own pages: a reseller admin has none in a company.
  @personal [
    QPBX.Web.Account.AccountLive,
    QPBX.Web.Account.NotificationsLive,
    QPBX.Web.Tenant.MyExtensionLive
  ]

  defp mount_acting(%{view: view} = socket, {:ok, acting}, current, token, locale)
       when view not in @personal,
       do: {:cont, mount_account(socket, acting, current, token, locale)}

  defp mount_acting(socket, _, _, _, _),
    do: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/reseller")}

  defp expected(:platform_admin), do: PlatformAdmin
  defp expected(:reseller_admin), do: ResellerAdmin
  defp expected(:tenant_user), do: User

  # Live pages of platform admins: the page's request passed QPBX.Web.AdminIP; the socket's own
  # connection is checked here (a copied cookie must not reach them from elsewhere).
  # shortcut: an open page keeps working when the admin list changes, until it reconnects.
  defp admin_ip_ok?(:platform_admin, socket) do
    if Phoenix.LiveView.connected?(socket) do
      %{address: peer} = Phoenix.LiveView.get_connect_info(socket, :peer_data)
      headers = Phoenix.LiveView.get_connect_info(socket, :x_headers) || []
      QPBX.Firewall.admin_allowed?(QPBX.Web.RealIP.client_ip(peer, headers))
    else
      true
    end
  end

  defp admin_ip_ok?(_kind, _socket), do: true

  defp mount_account(socket, account, current, token, locale) do
    Core.DateStyle.put(Core.DateStyle.of(Map.get(account, :tenant)))

    if Phoenix.LiveView.connected?(socket),
      do: Process.send_after(self(), :check_session, @check_every)

    socket
    |> Phoenix.Component.assign(
      current_account: account,
      current_session: current,
      current_scope: Core.scope_for(account),
      locale: locale,
      brand: Core.brand(account)
    )
    |> Phoenix.Component.assign(
      session_token: token,
      idle_timeout: Core.session_idle_timeout()
    )
    |> Phoenix.LiveView.attach_hook(:session_events, :handle_event, &check_on_event/3)
    |> Phoenix.LiveView.attach_hook(:session_timer, :handle_info, &check_on_timer/2)
    |> bell(account)
    |> Phoenix.Component.assign(server_updates: server_updates(account))
    |> put_shell()
  end

  # The message on every platform page while updates or a restart wait; never a company's.
  defp server_updates(%Core.PlatformAdmin{}), do: Core.waiting_server_updates()
  defp server_updates(_account), do: []

  # What every signed-in page hands the layout, in one assign: `<Layouts.app flash={@flash} {@shell}>`.
  defp put_shell(socket) do
    shell =
      Map.take(socket.assigns, [
        :brand,
        :locale,
        :current_account,
        :unread,
        :idle_timeout,
        :server_updates
      ])

    Phoenix.Component.assign(socket, :shell, shell)
  end

  # The notification bell: the unread count, kept current while the page is open.
  # A reseller admin inside a company: their own bell stays on their pages.
  defp bell(socket, %ResellerAdmin{tenant_id: id}) when is_binary(id),
    do: Phoenix.Component.assign(socket, unread: nil)

  defp bell(socket, account) do
    if Phoenix.LiveView.connected?(socket),
      do: QPBX.Events.subscribe(QPBX.Events.NotificationsChanged)

    socket
    |> Phoenix.Component.assign(unread: QPBX.Notify.unread_count(account))
    |> Phoenix.LiveView.attach_hook(:bell, :handle_info, &bell_update/2)
  end

  defp bell_update({:event, %QPBX.Events.NotificationsChanged{account_id: id}}, socket) do
    if id == socket.assigns.current_account.id,
      do:
        {:halt,
         socket
         |> Phoenix.Component.assign(
           unread: QPBX.Notify.unread_count(socket.assigns.current_account)
         )
         |> put_shell()},
      else: {:halt, socket}
  end

  defp bell_update(_msg, socket), do: {:cont, socket}

  # Every user action re-checks the session (and counts as activity).
  defp check_on_event(event, _params, socket) do
    cond do
      not signed_in?(socket) -> {:halt, expired(socket)}
      event == "keepalive" -> {:halt, socket}
      true -> {:cont, socket}
    end
  end

  # A reseller admin inside a company also loses the page when the company is no longer theirs.
  defp signed_in?(%{assigns: %{session_token: token, current_account: account}}, opts \\ []) do
    case {Core.fetch_session(token, opts), account} do
      {{:ok, admin, _}, %ResellerAdmin{tenant_id: id}} when is_binary(id) ->
        match?({:ok, _}, Core.act_in_tenant(admin, id))

      {{:ok, _, _}, _} ->
        true

      _ ->
        false
    end
  end

  # A periodic check catches revocations made where no broadcast reaches this node (the CLI).
  defp check_on_timer(:check_session, socket) do
    if signed_in?(socket, touch: false) do
      Process.send_after(self(), :check_session, @check_every)
      {:halt, socket}
    else
      {:halt, expired(socket)}
    end
  end

  defp check_on_timer(_msg, socket), do: {:cont, socket}

  defp expired(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:error, gettext("Your session has ended. Please log in again."))
    |> Phoenix.LiveView.redirect(to: login_path(socket.assigns.current_account))
  end

  defp login_path(kind) when kind in [:platform_admin, "platform_admin"], do: ~p"/platform/login"
  defp login_path(%PlatformAdmin{}), do: ~p"/platform/login"
  defp login_path(kind) when kind in [:reseller_admin, "reseller_admin"], do: ~p"/reseller/login"
  defp login_path(%ResellerAdmin{}), do: ~p"/reseller/login"
  defp login_path(_), do: ~p"/login"

  ## Helpers

  def home_path(%PlatformAdmin{}), do: ~p"/platform"
  def home_path(%ResellerAdmin{}), do: ~p"/reseller"
  def home_path(%User{}), do: ~p"/app"

  defp kind(%PlatformAdmin{}), do: "platform_admin"
  defp kind(%ResellerAdmin{}), do: "reseller_admin"
  defp kind(%User{}), do: "user"
  defp load("platform_admin", id), do: Core.get_platform_admin(id)
  defp load("reseller_admin", id), do: Core.get_reseller_admin(id)
  defp load("user", id), do: Core.get_user(id)

  defp locale_of(%User{tenant: %{locale: locale}}), do: locale
  defp locale_of(_), do: Locale.default()
end
