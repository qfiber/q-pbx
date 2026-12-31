defmodule QPBX.Web.Layouts.Nav do
  @moduledoc """
  The navigation pieces of `QPBX.Web.Layouts`: the signed-in sidebar and its page groups, and
  the top tools (language menu, theme toggle).
  """
  use QPBX.Web, :html

  attr :groups, :list, required: true
  attr :current_account, :map, required: true
  attr :brand, :map, required: true

  @doc "The sidebar: the logo, the pages by group, the account and logout links, the credit."
  def sidebar(assigns) do
    ~H"""
    <a
      href={home(@current_account)}
      class="block px-6 pt-6 pb-5"
      id="home-logo"
      aria-label={@brand.name}
    >
      <QPBX.Web.Logo.logo brand={@brand} class="h-8 w-auto" />
    </a>
    <nav
      id="side-nav"
      class="flex-1 overflow-y-auto px-3 pb-6 space-y-5"
      aria-label={gettext("Main")}
    >
      <div :for={{title, links} <- @groups}>
        <p class="px-3 mb-1.5 text-[0.7rem] font-semibold uppercase tracking-wider text-on-night-muted/70">
          {title}
        </p>
        <.link
          :for={{label, path, id, icon} <- links}
          navigate={path}
          id={id}
          class="side-link"
          data-exact={path in [~p"/app", ~p"/platform", ~p"/reseller"]}
        >
          <.icon name={icon} class="side-icon" />
          <span>{label}</span>
        </.link>
      </div>
    </nav>
    <div class="border-t border-white/10 p-3 space-y-1">
      <div class="flex items-center gap-3 px-3 py-2">
        <div class="size-9 shrink-0 rounded-full bg-accent-bright/20 text-accent-bright grid place-items-center font-semibold">
          {initial(@current_account)}
        </div>
        <div class="min-w-0">
          <p class="text-sm font-semibold truncate">{@current_account.name}</p>
          <p class="text-xs text-on-night-muted truncate" dir="ltr">{@current_account.email}</p>
        </div>
      </div>
      <.link navigate={account_path(@current_account)} class="side-link" id="account">
        <.icon name="hero-user-circle" class="side-icon" />
        <span>{gettext("My account")}</span>
      </.link>
      <%!-- A user's are under Me; a platform admin's are their own, not the platform's. --%>
      <.link
        :if={match?(%QPBX.Core.PlatformAdmin{}, @current_account)}
        navigate={~p"/platform/notifications"}
        class="side-link"
        id="nav-notifications"
      >
        <.icon name="hero-bell" class="side-icon" />
        <span>{gettext("Notifications")}</span>
      </.link>
      <.link href={~p"/logout"} method="delete" class="side-link" id="logout">
        <.icon name="hero-arrow-right-start-on-rectangle" class="side-icon rtl:rotate-180" />
        <span>{gettext("Log out")}</span>
      </.link>
      <Layouts.support brand={@brand} class="side-link" />
      <Layouts.credit brand={@brand} stacked class="px-3 pt-3 text-on-night-muted" />
    </div>
    """
  end

  @doc "Is this a reseller admin working inside a company (R-3)?"
  def acting?(account),
    do: match?(%QPBX.Core.ResellerAdmin{tenant_id: id} when id != nil, account)

  attr :tenant, :map, required: true

  @doc "Across the top of a company's pages for its reseller's admin: whose they are, and the way back."
  def acting_bar(assigns) do
    ~H"""
    <div
      id="acting-bar"
      class="flex items-center gap-3 px-4 sm:px-6 lg:px-10 py-2 bg-warning text-warning-content text-sm"
    >
      <p class="flex-1 min-w-0 truncate">
        {gettext("You are managing %{name} as its provider.", name: @tenant.name)}
      </p>
      <.link href={~p"/reseller/open"} method="delete" id="leave-tenant" class="btn btn-sm shrink-0">
        {gettext("Leave")}
      </.link>
    </div>
    """
  end

  attr :locale, :string, default: "en"

  @doc "The language menu and theme toggle at the top of every page."
  def top_tools(assigns) do
    ~H"""
    <.language_menu locale={@locale} />
    <Layouts.theme_toggle />
    """
  end

  attr :locale, :string, default: "en"

  # Every installed language, each in its own script: a menu that opens on focus (click, tap or
  # keyboard) and closes when focus leaves, with no script.
  defp language_menu(assigns) do
    ~H"""
    <div :if={length(QPBX.Web.Locale.options()) > 1} class="dropdown dropdown-end" id="language-menu">
      <div
        tabindex="0"
        role="button"
        class="btn btn-ghost btn-sm gap-1"
        aria-label={gettext("Language")}
        aria-haspopup="menu"
      >
        <.icon name="hero-language" class="size-4" />
        <span lang={@locale} class="hidden sm:inline">{QPBX.Web.Locale.name(@locale)}</span>
        <.icon name="hero-chevron-down" class="size-3 opacity-60" />
      </div>
      <ul
        tabindex="0"
        role="menu"
        class="dropdown-content menu z-50 mt-1 w-48 max-h-80 overflow-y-auto flex-nowrap rounded-[10px] border border-hairline bg-base-100 p-1 shadow-card"
      >
        <li :for={{name, code} <- QPBX.Web.Locale.options()} role="none">
          <a
            href={~p"/locale/#{code}"}
            lang={code}
            role="menuitem"
            id={"locale-#{code}"}
            aria-current={code == @locale && "true"}
            class={["justify-between", code == @locale && "font-semibold"]}
          >
            {name}
            <.icon :if={code == @locale} name="hero-check" class="size-4 text-primary" />
          </a>
        </li>
      </ul>
    </div>
    """
  end

  @doc "The sidebar's pages, grouped by what people come to do: `{title, [{label, path, id, icon}]}`."
  @spec nav_groups(struct()) :: [{String.t(), [{String.t(), String.t(), String.t(), String.t()}]}]
  def nav_groups(%QPBX.Core.PlatformAdmin{}) do
    # On the directory these are of all its cells.
    {tenants, calls, alerts, audit} =
      if QPBX.Directory.enabled?(),
        do:
          {~p"/platform/cells/companies", ~p"/platform/cells/calls", ~p"/platform/cells/alerts",
           ~p"/platform/cells/audit"},
        else:
          {~p"/platform/tenants", ~p"/platform/calls", ~p"/platform/alerts", ~p"/platform/audit"}

    [
      {gettext("Overview"),
       [{gettext("Dashboard"), ~p"/platform", "nav-dashboard", "hero-squares-2x2"} | cells()]},
      {gettext("Customers"),
       [
         {gettext("Organizations"), tenants, "nav-tenants", "hero-building-office-2"},
         {gettext("Plans"), ~p"/platform/plans", "nav-plans", "hero-rectangle-stack"},
         {gettext("Resellers"), ~p"/platform/resellers", "nav-resellers", "hero-briefcase"},
         {gettext("Billing"), ~p"/platform/billing", "nav-billing", "hero-banknotes"}
         | usage()
       ]},
      {gettext("Telephony"),
       [
         {gettext("Trunks"), ~p"/platform/trunks", "nav-trunks", "hero-server-stack"},
         {gettext("Numbers"), ~p"/platform/numbers", "nav-dids", "hero-hashtag"},
         {gettext("Numbering"), ~p"/platform/numbering", "nav-numbering", "hero-globe-alt"}
       ]},
      {gettext("Security"),
       [
         {gettext("SIP and fax email protection"), ~p"/platform/protection", "nav-protection",
          "hero-shield-check"},
         {gettext("Fraud protection"), ~p"/platform/fraud", "nav-fraud",
          "hero-shield-exclamation"},
         {gettext("Firewall"), ~p"/platform/firewall", "nav-firewall", "hero-fire"}
       ]},
      {gettext("Monitoring"),
       [
         {gettext("Server health"), ~p"/platform/health", "nav-health", "hero-heart"},
         {gettext("Calls"), calls, "nav-calls", "hero-signal"},
         {gettext("Alerts"), alerts, "nav-alerts", "hero-bell-alert"},
         {gettext("Audit log"), audit, "nav-audit", "hero-document-text"}
       ]},
      {gettext("Administration"),
       [
         {gettext("Settings"), ~p"/platform/settings", "nav-settings", "hero-cog-6-tooth"},
         {gettext("Limits"), ~p"/platform/limits", "nav-limits", "hero-adjustments-horizontal"},
         {gettext("Emails"), ~p"/platform/emails", "nav-emails", "hero-envelope"},
         {gettext("Platform admins"), ~p"/platform/admins", "nav-admins", "hero-user-group"},
         {gettext("API keys"), ~p"/platform/api-keys", "nav-api-keys", "hero-key"}
       ]}
    ]
  end

  def nav_groups(%QPBX.Core.ResellerAdmin{tenant_id: nil}) do
    numbers = {gettext("Numbers"), ~p"/reseller/numbers", "nav-dids", "hero-hashtag"}

    # Its numbers are in the cells too, with no page over all of them. The bell here rings for none of a cell's alerts.
    alerts = {gettext("Alerts"), ~p"/reseller/cells/alerts", "nav-alerts", "hero-bell-alert"}

    {tenants, numbers, calls, alerts, audit} =
      if QPBX.Directory.enabled?(),
        do:
          {~p"/reseller/cells/companies", [], ~p"/reseller/cells/calls", [alerts],
           ~p"/reseller/cells/audit"},
        else: {~p"/reseller/tenants", [numbers], ~p"/reseller/calls", [], ~p"/reseller/audit"}

    [
      {gettext("Overview"),
       [
         {gettext("Dashboard"), ~p"/reseller", "nav-dashboard", "hero-squares-2x2"},
         {gettext("Organizations"), tenants, "nav-tenants", "hero-building-office-2"}
       ] ++
         numbers ++
         [{gettext("Live calls"), calls, "nav-calls", "hero-signal"}] ++
         alerts ++
         [
           {gettext("Usage"), ~p"/reseller/usage", "nav-usage", "hero-chart-bar"},
           {gettext("Statements"), ~p"/reseller/statements", "nav-statements", "hero-banknotes"}
         ]},
      {gettext("Your company"),
       [
         {gettext("Brand and setup"), ~p"/reseller/welcome", "nav-brand", "hero-sparkles"},
         {gettext("Admins"), ~p"/reseller/admins", "nav-admins", "hero-user-group"},
         {gettext("Audit log"), audit, "nav-audit", "hero-document-text"},
         {gettext("API keys"), ~p"/reseller/api-keys", "nav-api-keys", "hero-key"}
       ]}
    ]
  end

  def nav_groups(user) do
    dashboard = {gettext("Dashboard"), ~p"/app", "nav-home", "hero-squares-2x2"}

    mine =
      if acting?(user),
        do: {gettext("Overview"), [dashboard]},
        else:
          {gettext("Me"),
           [
             dashboard,
             {gettext("My extension"), ~p"/app/me", "nav-me", "hero-phone"},
             {gettext("Notifications"), ~p"/app/notifications", "nav-notifications", "hero-bell"}
           ]}

    if tenant_admin?(user) do
      [
        mine,
        {gettext("Team"),
         [
           {gettext("Extensions"), ~p"/app/extensions", "nav-extensions",
            "hero-phone-arrow-up-right"},
           {gettext("Users"), ~p"/app/users", "nav-users", "hero-users"},
           {gettext("Single sign-on"), ~p"/app/single-sign-on", "nav-sso", "hero-finger-print"},
           {gettext("Phonebook"), ~p"/app/contacts", "nav-contacts", "hero-book-open"},
           {gettext("Locations"), ~p"/app/locations", "nav-locations", "hero-map-pin"},
           {gettext("Wake-up calls"), ~p"/app/wakeups", "nav-wakeups", "hero-bell-alert"},
           {gettext("Voicemail"), ~p"/app/voicemail", "nav-voicemail", "hero-inbox"},
           {gettext("Live calls"), ~p"/app/live-calls", "nav-live-calls", "hero-signal"},
           {gettext("Calls"), ~p"/app/calls", "nav-calls", "hero-clock"},
           {gettext("Recordings"), ~p"/app/recordings", "nav-recordings", "hero-microphone"},
           {gettext("Faxes"), ~p"/app/faxes", "nav-faxes", "hero-document-text"}
         ]},
        {gettext("Routing"),
         [
           {gettext("Numbers"), ~p"/app/numbers", "nav-numbers", "hero-hashtag"},
           {gettext("IVR menus"), ~p"/app/ivrs", "nav-ivrs", "hero-squares-2x2"},
           {gettext("Announcements"), ~p"/app/announcements", "nav-announcements",
            "hero-play-circle"},
           {gettext("AI voice agents"), ~p"/app/voice-agents", "nav-voice-agents",
            "hero-sparkles"},
           {gettext("Reach"), ~p"/app/reach", "nav-reach", "hero-phone-arrow-up-right"},
           {gettext("Fax boxes"), ~p"/app/fax-boxes", "nav-fax-boxes", "hero-printer"},
           {gettext("Ring groups"), ~p"/app/ring-groups", "nav-ring-groups", "hero-user-group"},
           {gettext("Queues"), ~p"/app/queues", "nav-queues", "hero-queue-list"},
           {gettext("Paging groups"), ~p"/app/paging-groups", "nav-paging-groups",
            "hero-megaphone"},
           {gettext("Conference rooms"), ~p"/app/conferences", "nav-conferences",
            "hero-chat-bubble-left-right"},
           {gettext("Time conditions"), ~p"/app/time-conditions", "nav-time-conditions",
            "hero-clock"},
           {gettext("Prompts"), ~p"/app/prompts", "nav-prompts", "hero-speaker-wave"},
           {gettext("Call parking"), ~p"/app/parking", "nav-parking", "hero-pause-circle"},
           {gettext("Call settings"), ~p"/app/call-settings", "nav-call-settings",
            "hero-cog-6-tooth"},
           {gettext("Feature codes"), ~p"/app/feature-codes", "nav-feature-codes",
            "hero-hashtag"},
           {gettext("Outbound routes"), ~p"/app/routes", "nav-routes", "hero-arrows-right-left"},
           {gettext("Who can call what"), ~p"/app/dial-rules", "nav-dial-rules",
            "hero-no-symbol"},
           {gettext("Who can call in"), ~p"/app/incoming-rules", "nav-incoming-rules",
            "hero-shield-check"},
           {gettext("Mobile app"), ~p"/app/mobile-push", "nav-mobile-push",
            "hero-device-phone-mobile"},
           {gettext("Number format"), ~p"/app/number-format", "nav-number-format",
            "hero-adjustments-horizontal"}
         ]},
        {gettext("Security"),
         [
           {gettext("Alerts"), ~p"/app/alerts", "nav-alerts", "hero-bell-alert"},
           {gettext("Office IPs"), ~p"/app/office-ips", "nav-office-ips", "hero-building-office"},
           {gettext("Audit log"), ~p"/app/audit", "nav-tenant-audit", "hero-document-text"}
         ]},
        {gettext("Integrations"),
         [
           {gettext("Webhooks"), ~p"/app/webhooks", "nav-webhooks", "hero-bolt"},
           {gettext("HubSpot"), ~p"/app/crm", "nav-crm", "hero-link"},
           {gettext("Brand"), ~p"/app/brand", "nav-brand", "hero-swatch"},
           {gettext("Domain"), ~p"/app/domain", "nav-domain", "hero-globe-alt"},
           {gettext("Email server"), ~p"/app/email", "nav-email", "hero-envelope"},
           {gettext("API keys"), ~p"/app/api-keys", "nav-api-keys", "hero-key"},
           {gettext("Agent changes"), ~p"/app/agent-changes", "nav-agent-changes",
            "hero-sparkles"},
           {gettext("API explorer"), ~p"/v1/docs?for=tenant", "nav-api-docs", "hero-code-bracket"}
         ]}
      ]
    else
      # A user: their own recordings too.
      {title, links} = mine

      [
        {title,
         links ++
           [
             {gettext("Recordings"), ~p"/app/recordings", "nav-recordings", "hero-microphone"},
             {gettext("Faxes"), ~p"/app/faxes", "nav-faxes", "hero-document-text"}
           ]}
      ]
    end
  end

  defp initial(%{name: name}) when is_binary(name) and name != "",
    do: name |> String.first() |> String.upcase()

  defp initial(_), do: "?"

  defp tenant_admin?(user), do: QPBX.Core.User.role(user) == "tenant_admin"

  @doc "The notifications page for this account."
  @spec notifications_path(struct()) :: String.t()
  def notifications_path(%QPBX.Core.PlatformAdmin{}), do: ~p"/platform/notifications"
  def notifications_path(%QPBX.Core.ResellerAdmin{}), do: ~p"/reseller/notifications"
  def notifications_path(_), do: ~p"/app/notifications"

  defp account_path(%QPBX.Core.PlatformAdmin{}), do: ~p"/platform/account"
  defp account_path(%QPBX.Core.ResellerAdmin{}), do: ~p"/reseller/account"
  defp account_path(_), do: ~p"/app/account"

  @doc "Where the logo leads for this account (the login page without one)."
  @spec home(struct() | nil) :: String.t()
  def home(%QPBX.Core.PlatformAdmin{}), do: ~p"/platform"
  def home(%QPBX.Core.ResellerAdmin{tenant_id: nil}), do: ~p"/reseller"
  def home(%QPBX.Core.ResellerAdmin{}), do: ~p"/app"
  def home(%QPBX.Core.User{}), do: ~p"/app"
  def home(_), do: ~p"/login"

  # A directory has no calls of its own.
  defp usage do
    if QPBX.Directory.enabled?(),
      do: [],
      else: [{gettext("Usage"), ~p"/platform/usage", "nav-usage", "hero-chart-bar"}]
  end

  # The directory's only.
  defp cells do
    if QPBX.Directory.enabled?(),
      do: [{gettext("Cells"), ~p"/platform/cells", "nav-cells", "hero-cube-transparent"}],
      else: []
  end
end
