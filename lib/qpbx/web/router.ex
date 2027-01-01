defmodule QPBX.Web.Router do
  use QPBX.Web, :router

  import QPBX.Web.Auth,
    only: [
      fetch_current_account: 2,
      require_platform_admin: 2,
      require_reseller_admin: 2,
      require_tenant_user: 2
    ]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug QPBX.Web.Locale
    plug :put_root_layout, html: {QPBX.Web.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug QPBX.Web.CSP
    plug :fetch_current_account
    plug QPBX.Web.Brand
    plug QPBX.Web.AdminIP
    plug QPBX.Web.AddressRule
  end

  pipeline :api do
    # csv: the call records export.
    plug :accepts, ["json", "csv"]
  end

  # Every /v1 request but the document: API key, then its rate limit.
  pipeline :api_key do
    plug QPBX.Web.Api.Auth
  end

  pipeline :health do
    plug :accepts, ["json"]
  end

  # FreeSWITCH (this server only): no session, no CSRF; the controller checks the source and
  # FreeSWITCH's password.
  # The MCP server for AI agents: a company API key, no session, no CSRF.
  scope "/mcp", QPBX.Web do
    post "/", McpController, :handle
    get "/", McpController, :stream
    delete "/", McpController, :close
  end

  # A certificate authority asks for a token that is not here (nginx has ours).
  scope "/.well-known/acme-challenge", QPBX.Web do
    get "/:token", MoveController, :challenge
  end

  scope "/internal/freeswitch", QPBX.Web do
    post "/dialplan", FreeswitchController, :dialplan
  end

  # Kamailio (this server only): registration reports; the controller checks the source and
  # the shared secret.
  scope "/internal/kamailio", QPBX.Web do
    post "/registration", KamailioController, :registration
  end

  # A directory's own nginx, for every request it may pass to a cell; the controller checks the source.
  scope "/internal/directory", QPBX.Web do
    get "/cell", DirectoryController, :locate
  end

  # On the directory: its people open a cell.
  scope "/", QPBX.Web do
    pipe_through [:browser, :require_platform_admin, QPBX.Web.DirectoryOnly]
    post "/platform/cells/:name/open", CellController, :open
  end

  scope "/", QPBX.Web do
    pipe_through [:browser, :require_reseller_admin, QPBX.Web.DirectoryOnly]
    post "/reseller/cells/:name/open", CellController, :open
  end

  # A directory's cells (QPBX.Directory): the controller checks their certificate, and that this
  # installation is a directory (404 otherwise).
  scope "/directory", QPBX.Web do
    post "/join", DirectoryController, :join
    post "/heartbeat", DirectoryController, :heartbeat
    post "/settings", DirectoryController, :settings
    post "/moves", DirectoryController, :moves
    post "/moves/switch", DirectoryController, :switch
    post "/pass", DirectoryController, :pass
    post "/shares", DirectoryController, :shares
    post "/reseller", DirectoryController, :reseller
    post "/hand_up", DirectoryController, :hand_up
    post "/index/reserve", DirectoryController, :reserve
    post "/index/release", DirectoryController, :release
    post "/index/replace", DirectoryController, :replace
  end

  # What a cell answers its directory; the controller checks that it is the one asking.
  scope "/cell", QPBX.Web do
    post "/companies", CellAnswersController, :companies
    post "/calls", CellAnswersController, :calls
    post "/health", CellAnswersController, :health
    post "/days", CellAnswersController, :days
    post "/alerts", CellAnswersController, :alerts
    post "/audit", CellAnswersController, :audit
  end

  # What the cell a company goes to asks the one it leaves; the controller checks its certificate.
  scope "/move", QPBX.Web do
    post "/:question", MoveController, :answer
  end

  # Phones fetching their configuration (QPBX.Provisioning): no session, no CSRF; the
  # controller checks the MAC, the phone's password and the rate limits.
  scope "/prov", QPBX.Web do
    get "/pb/:mac/:file", ProvisioningController, :phonebook
    get "/:file", ProvisioningController, :show
  end

  # Unify phones' WPI exchange (#67): the phone posts its messages to its DLS address.
  scope "/DeploymentService", QPBX.Web do
    post "/LoginService", ProvisioningController, :workpoint
  end

  scope "/health", QPBX.Web do
    pipe_through :health

    get "/", HealthController, :show
    get "/details", HealthController, :details
  end

  # The API's OpenAPI document and its explorer, public.
  scope "/v1", QPBX.Web.Api do
    pipe_through :api
    get "/openapi.json", SpecController, :show
  end

  scope "/v1", QPBX.Web.Api do
    pipe_through :browser
    get "/docs", SpecController, :docs
  end

  # A company's directory (SCIM); the controller checks its token.
  scope "/scim/v2", QPBX.Web do
    get "/Users", ScimController, :index
    post "/Users", ScimController, :create
    get "/Users/:id", ScimController, :show
    put "/Users/:id", ScimController, :replace
    patch "/Users/:id", ScimController, :update
    delete "/Users/:id", ScimController, :delete
    get "/Groups", ScimController, :groups
    get "/ServiceProviderConfig", ScimController, :config
    get "/ResourceTypes", ScimController, :resource_types
    get "/Schemas", ScimController, :schemas
    match :*, "/*path", ScimController, :unknown
  end

  # A voicemail's audio for a short-lived signed link (the link is the permission).
  scope "/v1", QPBX.Web.Api do
    get "/voicemail-audio/:token", VoicemailAudioController, :show
  end

  # Every route here: API key and rate limit (pipeline), then scope and key kind from the
  # action's own description (QPBX.Web.Api.Authorize, in every API controller).
  scope "/v1", QPBX.Web.Api do
    pipe_through [:api, :api_key]

    get "/me", MeController, :show
    # Who may sign in or hold a key is a signed-in person's choice, never a key's: no route here
    # makes a key, a platform admin or a tenant admin, or clears someone's 2FA (the portal does).
    get "/api-keys", ApiKeyController, :index
    delete "/api-keys/:id", ApiKeyController, :delete
    get "/audit", AuditController, :index
    get "/alerts", AlertController, :index
    post "/alerts/test", AlertController, :test
    get "/alerts/:id", AlertController, :show
    post "/alerts/:id/acknowledge", AlertController, :acknowledge
    post "/alerts/:id/resolve", AlertController, :resolve
    get "/alerts/:id/notifications", AlertController, :deliveries
    post "/notifications/:id/resend", AlertController, :resend
    get "/alert-channels", AlertController, :channels
    post "/alert-channels", AlertController, :create_channel
    patch "/alert-channels/:id", AlertController, :update_channel
    delete "/alert-channels/:id", AlertController, :delete_channel
    get "/alert-rules", AlertController, :rules
    put "/alert-rules", AlertController, :put_rules

    # Platform
    get "/tenants", TenantController, :index
    post "/tenants", TenantController, :create
    get "/tenants/:id", TenantController, :show
    patch "/tenants/:id", TenantController, :update
    delete "/tenants/:id", TenantController, :delete
    post "/tenants/:id/suspend", TenantController, :suspend
    post "/tenants/:id/resume", TenantController, :resume
    post "/tenants/:id/freepbx-import", FreePBXImportController, :create
    post "/tenants/:id/fusionpbx-import", FreePBXImportController, :fusionpbx
    post "/tenants/:id/threecx-import", FreePBXImportController, :threecx
    get "/tenants/:tenant_id/number-format", NumberingController, :tenant_format
    put "/tenants/:tenant_id/number-format", NumberingController, :put_tenant_format
    delete "/tenants/:tenant_id/number-format", NumberingController, :reset_tenant_format
    get "/tenants/:tenant_id/users", TenantController, :users
    post "/tenants/:tenant_id/users/:id/setup-link", TenantController, :setup_link
    post "/tenants/:tenant_id/users/:id/sign-out", TenantController, :sign_out
    get "/resellers", ResellerController, :index
    post "/resellers", ResellerController, :create
    get "/resellers/:id", ResellerController, :show
    patch "/resellers/:id", ResellerController, :update
    delete "/resellers/:id", ResellerController, :delete
    post "/resellers/:id/suspend", ResellerController, :suspend
    post "/resellers/:id/resume", ResellerController, :resume
    get "/resellers/:id/admins", ResellerController, :admins
    get "/resellers/:id/cells", ResellerController, :cells
    put "/resellers/:id/cells", ResellerController, :put_cells
    patch "/resellers/:id/brand", ResellerController, :brand
    put "/resellers/:id/logos/:theme", ResellerController, :put_logo
    delete "/resellers/:id/logos/:theme", ResellerController, :delete_logo
    post "/resellers/:id/admins", ResellerController, :invite_admin
    delete "/resellers/:id/admins/:admin_id", ResellerController, :remove_admin
    get "/billing/prices", BillingController, :index
    put "/billing/prices/:plan_id", BillingController, :update
    delete "/billing/prices/:plan_id", BillingController, :delete
    get "/billing/statements", BillingController, :statements
    post "/billing/statements/draft", BillingController, :draft
    get "/billing/statements/:id", BillingController, :statement
    post "/billing/statements/:id/approve", BillingController, :approve
    get "/billing/discounts", BillingController, :discounts
    put "/billing/discounts/tenants/:id", BillingController, :tenant_discount
    put "/billing/discounts/resellers/:id", BillingController, :reseller_discount
    get "/billing/removed-cells", BillingController, :removed_cells
    delete "/billing/removed-cells/:id", BillingController, :drop_days
    get "/billing/claimed-months", BillingController, :claimed_months
    post "/billing/claimed-months/:id/accept", BillingController, :accept_months
    post "/billing/claimed-months/:id/refuse", BillingController, :refuse_months
    get "/plans", PlanController, :index
    post "/plans", PlanController, :create
    get "/plans/:id", PlanController, :show
    patch "/plans/:id", PlanController, :update
    get "/trunks", TrunkController, :index
    post "/trunks", TrunkController, :create
    get "/trunks/:id", TrunkController, :show
    patch "/trunks/:id", TrunkController, :update
    delete "/trunks/:id", TrunkController, :delete
    post "/numbers", NumberController, :create
    patch "/numbers/:id", NumberController, :update
    delete "/numbers/:id", NumberController, :delete
    get "/destination-classes", DestinationClassController, :index
    post "/destination-classes", DestinationClassController, :create
    patch "/destination-classes/:id", DestinationClassController, :update
    delete "/destination-classes/:id", DestinationClassController, :delete
    get "/number-classes", NumberingController, :classes
    post "/number-classes", NumberingController, :create_class
    delete "/number-classes/:id", NumberingController, :delete_class
    get "/special-numbers", NumberingController, :special
    put "/special-numbers", NumberingController, :put_special
    delete "/special-numbers/:id", NumberingController, :delete_special
    get "/emergency-routes", NumberingController, :emergency
    post "/emergency-routes", NumberingController, :create_emergency
    delete "/emergency-routes/:id", NumberingController, :delete_emergency
    get "/firewall", FirewallController, :index
    post "/firewall", FirewallController, :create
    delete "/firewall/:id", FirewallController, :delete
    get "/protection", ProtectionController, :show
    patch "/protection", ProtectionController, :update
    get "/protection/bans", ProtectionController, :bans
    delete "/protection/bans/:key", ProtectionController, :lift
    get "/fax-mail", ProtectionController, :fax_mail
    patch "/fax-mail", ProtectionController, :update_fax_mail
    get "/fraud", ProtectionController, :fraud
    patch "/fraud", ProtectionController, :update_fraud
    get "/fraud/blocks", ProtectionController, :blocks
    delete "/fraud/blocks/:id", ProtectionController, :unblock
    get "/platform-settings", SettingsController, :show
    patch "/platform-settings", SettingsController, :update
    get "/platform-limits", SettingsController, :limits
    patch "/platform-limits", SettingsController, :update_limits
    post "/platform-settings/test-email", SettingsController, :test_email
    post "/platform-settings/test-syslog", SettingsController, :test_syslog
    get "/backups/setup", BackupController, :setup_state
    post "/backups/setup", BackupController, :setup
    post "/backups/:kind/run", BackupController, :run
    get "/server-updates", ServerUpdateController, :index
    post "/server-updates/check", ServerUpdateController, :check
    get "/media-servers", MediaServerController, :index
    patch "/media-servers/:host", MediaServerController, :update
    get "/email-templates", EmailTemplateController, :index
    put "/email-templates/:kind/:locale", EmailTemplateController, :update
    delete "/email-templates/:kind/:locale", EmailTemplateController, :delete
    get "/platform-admins", AdminController, :index
    post "/platform-admins/:id/setup-link", AdminController, :setup_link
    post "/platform-admins/:id/sign-out", AdminController, :sign_out

    # Both kinds: a platform key sees the platform's, a tenant key its own
    get "/numbers", NumberController, :index
    get "/numbers/import-template", CSVImportController, :numbers_template
    post "/numbers/import", CSVImportController, :numbers
    get "/numbers/locations", NumberController, :locations
    get "/numbers/:id", NumberController, :show
    get "/numbers/:id/location", NumberController, :location
    get "/number-format", NumberingController, :format
    put "/number-format", NumberingController, :put_format

    # Tenant
    delete "/number-format", NumberingController, :reset_format
    put "/numbers/:id/destination", NumberController, :destination
    get "/extensions", ExtensionController, :index
    post "/extensions", ExtensionController, :create
    get "/extensions/import-template", CSVImportController, :extensions_template
    post "/extensions/import", CSVImportController, :extensions
    get "/extensions/:id", ExtensionController, :show
    get "/extensions/:id/registrations", ExtensionController, :registrations
    patch "/extensions/:id", ExtensionController, :update
    delete "/extensions/:id", ExtensionController, :delete
    post "/extensions/:extension_id/devices", ExtensionController, :add_device
    delete "/devices/:id", ExtensionController, :delete_device
    patch "/devices/:id", ExtensionController, :update_device
    post "/devices/:id/reset-password", ExtensionController, :reset_device
    post "/devices/:id/provision", ExtensionController, :provision_device
    put "/devices/:id/keys", ExtensionController, :device_keys
    put "/devices/:id/push", ExtensionController, :device_push
    delete "/devices/:id/push", ExtensionController, :delete_device_push
    get "/extensions/:extension_id/mailbox", VoicemailController, :mailbox
    put "/extensions/:extension_id/mailbox", VoicemailController, :put_mailbox
    delete "/extensions/:extension_id/mailbox", VoicemailController, :delete_mailbox
    get "/prompts", PromptController, :index
    get "/prompts/system", PromptController, :system
    put "/prompts/hold-music", PromptController, :hold_music
    post "/prompts", PromptController, :create
    get "/prompts/:id/audio", PromptController, :audio
    delete "/prompts/:id", PromptController, :delete
    get "/extensions/:extension_id/greetings", VoicemailController, :greetings
    put "/extensions/:extension_id/greetings/:kind", VoicemailController, :put_greeting
    delete "/extensions/:extension_id/greetings/:kind", VoicemailController, :delete_greeting
    get "/voicemails", VoicemailController, :index
    post "/voicemails/:id/save", VoicemailController, :save
    delete "/voicemails/:id", VoicemailController, :delete
    post "/voicemails/:id/audio-link", VoicemailController, :audio_link
    get "/users", UserController, :index
    post "/users", UserController, :create
    patch "/users/:id", UserController, :update
    delete "/users/:id", UserController, :delete
    post "/users/:id/setup-link", UserController, :setup_link
    post "/users/:id/sign-out", UserController, :sign_out
    get "/parking", ParkingController, :show
    patch "/parking", ParkingController, :update
    get "/parking/calls", ParkingController, :calls
    get "/call-settings", CallSettingsController, :show
    patch "/call-settings", CallSettingsController, :update
    get "/feature-codes", FeatureCodeController, :show
    put "/feature-codes", FeatureCodeController, :update
    get "/ivrs", IvrController, :index
    post "/ivrs", IvrController, :create
    get "/ivrs/:id", IvrController, :show
    patch "/ivrs/:id", IvrController, :update
    delete "/ivrs/:id", IvrController, :delete
    get "/contacts", ContactController, :index
    post "/contacts", ContactController, :create
    get "/contacts/import-template", CSVImportController, :contacts_template
    post "/contacts/import", CSVImportController, :contacts
    get "/contacts/:id", ContactController, :show
    get "/locations", LocationController, :index
    post "/locations", LocationController, :create
    get "/locations/:id", LocationController, :show
    patch "/locations/:id", LocationController, :update
    delete "/locations/:id", LocationController, :delete
    patch "/contacts/:id", ContactController, :update
    delete "/contacts/:id", ContactController, :delete
    get "/wakeups", WakeupController, :index
    post "/wakeups", WakeupController, :create
    delete "/wakeups/:id", WakeupController, :delete
    get "/announcements", AnnouncementController, :index
    post "/announcements", AnnouncementController, :create
    get "/announcements/:id", AnnouncementController, :show
    patch "/announcements/:id", AnnouncementController, :update
    delete "/announcements/:id", AnnouncementController, :delete
    get "/voice-agents", VoiceAgentController, :index
    post "/voice-agents", VoiceAgentController, :create
    get "/voice-agents/:id", VoiceAgentController, :show
    patch "/voice-agents/:id", VoiceAgentController, :update
    delete "/voice-agents/:id", VoiceAgentController, :delete
    get "/time-conditions", TimeConditionController, :index
    post "/time-conditions", TimeConditionController, :create
    get "/time-conditions/:id", TimeConditionController, :show
    patch "/time-conditions/:id", TimeConditionController, :update
    post "/time-conditions/:id/override", TimeConditionController, :override
    delete "/time-conditions/:id", TimeConditionController, :delete
    get "/holidays", TimeConditionController, :holidays
    post "/holidays", TimeConditionController, :create_holiday
    delete "/holidays/:id", TimeConditionController, :delete_holiday
    get "/fax-boxes", FaxController, :boxes
    post "/fax-boxes", FaxController, :create_box
    get "/fax-boxes/:id", FaxController, :box
    patch "/fax-boxes/:id", FaxController, :update_box
    delete "/fax-boxes/:id", FaxController, :delete_box
    get "/faxes", FaxController, :index
    post "/faxes", FaxController, :create
    get "/faxes/:id", FaxController, :show
    get "/faxes/:id/document", FaxController, :document
    delete "/faxes/:id", FaxController, :delete
    get "/dial-rules", DialRuleController, :index
    post "/dial-rules", DialRuleController, :create
    post "/dial-rules/check", DialRuleController, :check
    patch "/dial-rules/:id", DialRuleController, :update
    delete "/dial-rules/:id", DialRuleController, :delete
    get "/push-settings", PushSettingsController, :show
    patch "/push-settings", PushSettingsController, :update
    post "/push-settings/check", PushSettingsController, :check
    get "/mail-settings", MailSettingsController, :show
    patch "/mail-settings", MailSettingsController, :update
    post "/mail-settings/test", MailSettingsController, :test
    get "/domain", DomainController, :show
    put "/domain", DomainController, :update
    get "/brand", BrandSettingsController, :show
    patch "/brand", BrandSettingsController, :update
    put "/brand/logos/:theme", BrandSettingsController, :put_logo
    delete "/brand/logos/:theme", BrandSettingsController, :delete_logo
    get "/crm/hubspot", CrmController, :show
    put "/crm/hubspot", CrmController, :update
    delete "/crm/hubspot", CrmController, :delete
    post "/crm/hubspot/test", CrmController, :test
    get "/crm/hubspot/calls", CrmController, :calls
    get "/incoming-rules", IncomingRuleController, :index
    post "/incoming-rules", IncomingRuleController, :create
    post "/incoming-rules/check", IncomingRuleController, :check
    patch "/incoming-rules/:id", IncomingRuleController, :update
    delete "/incoming-rules/:id", IncomingRuleController, :delete
    get "/dial-groups", DialRuleController, :groups
    post "/dial-groups", DialRuleController, :create_group
    patch "/dial-groups/:id", DialRuleController, :update_group
    delete "/dial-groups/:id", DialRuleController, :delete_group
    get "/queues", QueueController, :index
    post "/queues", QueueController, :create
    get "/queues/report", QueueController, :report
    get "/queues/:id", QueueController, :show
    get "/queues/:id/live", QueueController, :live
    patch "/queues/:id", QueueController, :update
    delete "/queues/:id", QueueController, :delete
    get "/agents", AgentController, :index
    get "/agents/:id", AgentController, :show
    patch "/agents/:id", AgentController, :update
    get "/paging-groups", PagingGroupController, :index
    post "/paging-groups", PagingGroupController, :create
    get "/paging-groups/:id", PagingGroupController, :show
    patch "/paging-groups/:id", PagingGroupController, :update
    delete "/paging-groups/:id", PagingGroupController, :delete
    get "/conferences", ConferenceController, :index
    post "/conferences", ConferenceController, :create
    get "/conferences/:id", ConferenceController, :show
    patch "/conferences/:id", ConferenceController, :update
    delete "/conferences/:id", ConferenceController, :delete
    get "/conferences/:id/live", ConferenceController, :live
    post "/conferences/:id/actions", ConferenceController, :control
    get "/ring-groups", RingGroupController, :index
    post "/ring-groups", RingGroupController, :create
    get "/ring-groups/:id", RingGroupController, :show
    patch "/ring-groups/:id", RingGroupController, :update
    delete "/ring-groups/:id", RingGroupController, :delete
    get "/routes", RouteController, :index
    post "/routes", RouteController, :create
    get "/routes/:id", RouteController, :show
    patch "/routes/:id", RouteController, :update
    delete "/routes/:id", RouteController, :delete
    get "/office-ips", FirewallController, :office_ips
    post "/office-ips", FirewallController, :create_office_ip
    delete "/office-ips/:id", FirewallController, :delete_office_ip
    get "/calls", CallController, :index
    get "/calls/export", CallController, :export
    get "/calls/report", CallController, :report
    get "/history/export", CallController, :history
    post "/calls", LiveCallController, :create
    get "/reach/calls", ReachController, :index
    post "/reach/calls", ReachController, :create
    get "/reach/calls/:id", ReachController, :show
    post "/reach/calls/:id/cancel", ReachController, :cancel
    get "/reach/settings", ReachController, :settings
    patch "/reach/settings", ReachController, :put_settings
    get "/reach/opt-outs", ReachController, :opt_outs
    post "/reach/opt-outs", ReachController, :add_opt_out
    delete "/reach/opt-outs/:id", ReachController, :remove_opt_out
    post "/calls/listen", LiveCallController, :listen
    get "/calls/live", LiveCallController, :index
    post "/calls/:id/hangup", LiveCallController, :hangup
    post "/calls/:id/transfer", LiveCallController, :transfer
    post "/calls/:id/recording", RecordingController, :record
    get "/calls/:id/trace", CallController, :trace
    get "/recordings", RecordingController, :index
    get "/recordings/:id/audio", RecordingController, :audio
    delete "/recordings/:id", RecordingController, :delete
    get "/recording-rules", RecordingController, :rules
    put "/recording-rules", RecordingController, :set_rule
    get "/recording-retention", RecordingController, :retention
    put "/recording-retention", RecordingController, :set_retention
    get "/recording-storage", RecordingController, :storage
    get "/usage/daily", CallController, :usage
    get "/webhooks", WebhookController, :index
    post "/webhooks", WebhookController, :create
    get "/webhooks/:id", WebhookController, :show
    patch "/webhooks/:id", WebhookController, :update
    delete "/webhooks/:id", WebhookController, :delete
    post "/webhooks/:id/rotate-secret", WebhookController, :rotate
    get "/webhooks/:id/deliveries", WebhookController, :deliveries
    get "/webhook-deliveries/:id", WebhookController, :delivery
    post "/webhook-deliveries/:id/resend", WebhookController, :resend
  end

  scope "/", QPBX.Web do
    pipe_through :browser

    get "/", PageController, :home
    get "/locale/:locale", LocaleController, :update

    get "/login", SessionController, :new
    post "/login", SessionController, :create
    get "/platform/login", SessionController, :new
    post "/platform/login", SessionController, :create
    get "/reseller/login", SessionController, :new
    post "/reseller/login", SessionController, :create
    delete "/logout", SessionController, :delete

    # In a cell: someone signed in on the directory comes with a pass (404 in no directory).
    get "/enter", CellController, :enter
    post "/enter", CellController, :confirm

    get "/sso/callback", SsoController, :callback
    get "/sso/:org", SsoController, :start

    get "/2fa", TotpController, :show
    post "/2fa", TotpController, :verify
    post "/2fa/passkey", TotpController, :passkey
    get "/2fa/setup", TotpController, :setup
    post "/2fa/setup", TotpController, :enable
    post "/2fa/setup/passkey", TotpController, :enrol_passkey
    post "/2fa/recovery", TotpController, :recovered

    get "/setup/:token", SetupController, :show
    get "/brand/:id/:theme", BrandController, :show
    put "/setup/:token", SetupController, :update

    # The acknowledge link in alert emails (the token is the permission).
    get "/alerts/ack/:link", AlertAckController, :show
    post "/alerts/ack/:link", AlertAckController, :confirm
  end

  scope "/platform", QPBX.Web.Platform do
    pipe_through [:browser, :require_platform_admin]

    get "/calls/:id/trace", QPBX.Web.TraceController, :download, alias: false
    get "/numbers/addresses", QPBX.Web.NumberLocationsController, :export, alias: false
    get "/billing/statements/export", QPBX.Web.StatementsController, :export, alias: false
    get "/usage/export", QPBX.Web.ResellerController, :usage, alias: false

    live_session :platform_admin,
      on_mount: [{QPBX.Web.Auth, :platform_admin}, {QPBX.Web.Auth, :platform_welcome}] do
      live "/", DashboardLive, :index
      live "/welcome", WelcomeLive, :index
      live "/health", HealthLive, :index
      live "/health/backups", BackupsLive, :index
      live "/settings", SettingsLive, :index
      live "/limits", LimitsLive, :show
      live "/emails", EmailsLive, :index
      live "/tenants", TenantsLive, :index
      live "/tenants/new", TenantsLive, :new
      live "/tenants/:id", TenantLive, :show
      live "/resellers", ResellersLive, :index
      live "/resellers/new", ResellersLive, :new
      live "/resellers/:id", ResellersLive, :show
      live "/tenants/:id/import", TenantImportLive, :show
      live "/tenants/:id/number-format", TenantNumberFormatLive, :show
      live "/admins", AdminsLive, :index

      scope "/cells" do
        pipe_through QPBX.Web.DirectoryOnly
        live "/", CellsLive, :index

        scope "/", alias: false do
          live "/companies", QPBX.Web.Cells.CompaniesLive, :index, as: :platform_cells
          live "/companies/new", QPBX.Web.Cells.CompaniesLive, :new, as: :platform_cells
          live "/moves", QPBX.Web.Cells.MovesLive, :index, as: :platform_cells
          live "/moves/new/:organization", QPBX.Web.Cells.MovesLive, :new, as: :platform_cells
          live "/moves/:id", QPBX.Web.Cells.MoveLive, :show, as: :platform_cells
          live "/calls", QPBX.Web.Cells.CallsLive, :index, as: :platform_cells
          live "/alerts", QPBX.Web.Cells.AlertsLive, :index, as: :platform_cells
          live "/audit", QPBX.Web.Cells.AuditLive, :index, as: :platform_cells
        end
      end

      live "/audit", AuditLive, :index
      live "/billing", BillingLive, :index
      live "/billing/plans/:id", BillingLive, :edit
      live "/plans", PlansLive, :index
      live "/plans/new", PlansLive, :new
      live "/plans/:id", PlansLive, :edit
      live "/firewall", FirewallLive, :index
      live "/trunks", TrunksLive, :index
      live "/trunks/new", TrunksLive, :new
      live "/trunks/:id", TrunksLive, :edit
      live "/numbers", DidsLive, :index

      scope "/", alias: false do
        live "/numbers/import", QPBX.Web.CSVImportLive, :numbers, as: :platform_numbers_import
      end

      live "/numbering", NumberingLive, :index
      live "/calls", CallsLive, :index
      live "/protection", ProtectionLive, :index
      live "/fraud", FraudLive, :index

      # Shared page: full module name, not the surrounding scope's alias.
      scope "/", alias: false do
        live "/account", QPBX.Web.Account.AccountLive, :index, as: :platform_account
        live "/api-keys", QPBX.Web.Account.ApiKeysLive, :index, as: :platform_api_keys

        live "/usage", QPBX.Web.Account.UsageLive, :index, as: :platform_usage

        live "/billing/statements", QPBX.Web.Account.StatementsLive, :index,
          as: :platform_statements

        live "/billing/statements/:id", QPBX.Web.Account.StatementsLive, :show,
          as: :platform_statement

        live "/notifications", QPBX.Web.Account.NotificationsLive, :index,
          as: :platform_notifications

        live "/alerts", QPBX.Web.Account.AlertsLive, :index, as: :platform_alerts
        live "/alerts/:id", QPBX.Web.Account.AlertLive, :show, as: :platform_alert
        live "/calls/:id", QPBX.Web.CallTraceLive, :show, as: :platform_call
      end
    end
  end

  scope "/reseller", QPBX.Web.Reseller do
    pipe_through [:browser, :require_reseller_admin]

    post "/tenants/:id/open", QPBX.Web.ResellerController, :open, alias: false
    delete "/open", QPBX.Web.ResellerController, :leave, alias: false
    get "/usage/export", QPBX.Web.ResellerController, :usage, alias: false
    get "/statements/export", QPBX.Web.StatementsController, :export, alias: false

    live_session :reseller_admin, on_mount: {QPBX.Web.Auth, :reseller_admin} do
      live "/", DashboardLive, :index
      live "/welcome", WelcomeLive, :index
      live "/admins", AdminsLive, :index
      live "/audit", AuditLive, :index
      live "/calls", CallsLive, :index
      live "/numbers", NumbersLive, :index

      scope "/cells", alias: false do
        pipe_through QPBX.Web.DirectoryOnly
        live "/companies", QPBX.Web.Cells.CompaniesLive, :index, as: :reseller_cells
        live "/companies/new", QPBX.Web.Cells.CompaniesLive, :new, as: :reseller_cells
        live "/calls", QPBX.Web.Cells.CallsLive, :index, as: :reseller_cells
        live "/alerts", QPBX.Web.Cells.AlertsLive, :index, as: :reseller_cells
        live "/audit", QPBX.Web.Cells.AuditLive, :index, as: :reseller_cells
      end

      scope "/", alias: false do
        live "/account", QPBX.Web.Account.AccountLive, :index, as: :reseller_account
        live "/api-keys", QPBX.Web.Account.ApiKeysLive, :index, as: :reseller_api_keys
        live "/usage", QPBX.Web.Account.UsageLive, :index, as: :reseller_usage
        live "/statements", QPBX.Web.Account.StatementsLive, :index, as: :reseller_statements
        live "/statements/:id", QPBX.Web.Account.StatementsLive, :show, as: :reseller_statement

        live "/notifications", QPBX.Web.Account.NotificationsLive, :index,
          as: :reseller_notifications

        live "/alerts/:id", QPBX.Web.Account.AlertLive, :show, as: :reseller_alert
        live "/tenants", QPBX.Web.Platform.TenantsLive, :index, as: :reseller_tenants
        live "/tenants/new", QPBX.Web.Platform.TenantsLive, :new, as: :reseller_tenants
        live "/tenants/:id", QPBX.Web.Reseller.TenantLive, :show, as: :reseller_tenant
      end
    end
  end

  scope "/app", QPBX.Web.Tenant do
    pipe_through [:browser, :require_tenant_user]

    # Decrypted audio, for tenant admins of the message's tenant (checked in the controller).
    get "/voicemail/:id/audio", QPBX.Web.VoicemailController, :audio, alias: false
    # Prompt audio for the prompts page (tenant admins, checked in the controller).
    get "/prompts/system", QPBX.Web.PromptController, :system, alias: false
    get "/prompts/:id/audio", QPBX.Web.PromptController, :audio, alias: false
    get "/recordings/:id/audio", QPBX.Web.RecordingController, :audio, alias: false
    get "/faxes/:id/document", QPBX.Web.FaxController, :document, alias: false
    get "/calls/export", QPBX.Web.CallsController, :export, alias: false
    get "/calls/reports/export", QPBX.Web.CallReportsController, :export, alias: false
    get "/queues/reports/export", QPBX.Web.QueueReportsController, :export, alias: false
    get "/contacts/export", QPBX.Web.ContactsController, :export, alias: false
    get "/locations/numbers", QPBX.Web.NumberLocationsController, :export, alias: false
    get "/history/export", QPBX.Web.HistoryController, :export, alias: false
    get "/calls/:id/trace", QPBX.Web.TraceController, :download, alias: false

    live_session :tenant_admin, on_mount: {QPBX.Web.Auth, :tenant_admin} do
      live "/extensions", ExtensionsLive, :index

      scope "/", alias: false do
        live "/extensions/import", QPBX.Web.CSVImportLive, :extensions,
          as: :tenant_extensions_import

        live "/numbers/import", QPBX.Web.CSVImportLive, :numbers, as: :tenant_numbers_import
      end

      live "/extensions/:id", ExtensionLive, :show
      live "/extensions/:id/voicemail", MailboxLive, :show
      live "/extensions/:id/registrations", RegistrationsLive, :show
      live "/fax-boxes", FaxBoxesLive, :index
      live "/fax-boxes/new", FaxBoxesLive, :new
      live "/fax-boxes/:id", FaxBoxesLive, :edit
      live "/voicemail", VoicemailLive, :index
      live "/calls", CallsLive, :index
      live "/calls/reports", CallReportsLive, :show
      live "/live-calls", LiveCallsLive, :index

      scope "/", alias: false do
        live "/calls/:id", QPBX.Web.CallTraceLive, :show, as: :tenant_call
      end

      live "/users", UsersLive, :index
      live "/single-sign-on", SsoLive, :show
      live "/audit", AuditLive, :index
      live "/numbers", NumbersLive, :index
      live "/numbers/:id/flow", CallFlowLive, :show
      live "/dial-rules", DialRulesLive, :index
      live "/incoming-rules", IncomingRulesLive, :index
      live "/mobile-push", MobilePushLive, :index
      live "/email", MailSettingsLive, :index
      live "/brand", BrandLive, :index
      live "/domain", DomainLive, :index
      live "/crm", CrmLive, :index
      live "/prompts", PromptsLive, :index
      live "/feature-codes", FeatureCodesLive, :index
      live "/parking", ParkingLive, :index
      live "/call-settings", CallSettingsLive, :show
      live "/wakeups", WakeupsLive, :index
      live "/agent-changes", AgentChangesLive, :index
      live "/ivrs", IvrsLive, :index
      live "/ivrs/new", IvrsLive, :new
      live "/ivrs/:id", IvrsLive, :edit
      live "/reach", ReachLive, :index
      live "/reach/calls/:id", ReachCallLive, :show
      live "/reach/settings", ReachSettingsLive, :show
      live "/reach/opt-outs", ReachOptOutsLive, :index
      live "/contacts", ContactsLive, :index
      live "/contacts/new", ContactsLive, :new

      scope "/", alias: false do
        live "/contacts/import", QPBX.Web.CSVImportLive, :contacts, as: :tenant_contacts_import
      end

      live "/contacts/:id", ContactsLive, :edit
      live "/locations", LocationsLive, :index
      live "/locations/new", LocationsLive, :new
      live "/locations/:id", LocationsLive, :edit

      live "/announcements", AnnouncementsLive, :index
      live "/announcements/new", AnnouncementsLive, :new
      live "/announcements/:id", AnnouncementsLive, :edit
      live "/voice-agents", VoiceAgentsLive, :index
      live "/voice-agents/new", VoiceAgentsLive, :new
      live "/voice-agents/:id", VoiceAgentsLive, :edit
      live "/time-conditions", TimeConditionsLive, :index
      live "/time-conditions/new", TimeConditionsLive, :new
      live "/time-conditions/:id", TimeConditionsLive, :edit
      live "/holidays", HolidaysLive, :index
      live "/queues", QueuesLive, :index
      live "/queues/new", QueuesLive, :new
      live "/queues/reports", QueueReportsLive, :show
      live "/queues/:id", QueuesLive, :edit
      live "/queues/:id/live", QueueLive, :show
      live "/paging-groups", PagingGroupsLive, :index
      live "/paging-groups/new", PagingGroupsLive, :new
      live "/paging-groups/:id", PagingGroupsLive, :edit
      live "/conferences", ConferencesLive, :index
      live "/conferences/new", ConferencesLive, :new
      live "/conferences/:id", ConferencesLive, :edit
      live "/ring-groups", RingGroupsLive, :index
      live "/ring-groups/new", RingGroupsLive, :new
      live "/ring-groups/:id", RingGroupsLive, :edit
      live "/routes", RoutesLive, :index
      live "/office-ips", OfficeIpsLive, :index
      live "/number-format", NumberFormatLive, :index
      live "/webhooks", WebhooksLive, :index
      live "/webhooks/:id", WebhookLive, :show

      scope "/", alias: false do
        live "/api-keys", QPBX.Web.Account.ApiKeysLive, :index, as: :tenant_api_keys
        live "/alerts", QPBX.Web.Account.AlertsLive, :index, as: :tenant_alerts
      end
    end

    live_session :tenant_user, on_mount: {QPBX.Web.Auth, :tenant_user} do
      live "/", HomeLive, :index
      live "/me", MyExtensionLive, :index
      live "/recordings", RecordingsLive, :index
      live "/faxes", FaxesLive, :index

      # Shared page: full module name, not the surrounding scope's alias.
      scope "/", alias: false do
        live "/account", QPBX.Web.Account.AccountLive, :index, as: :tenant_account

        live "/notifications", QPBX.Web.Account.NotificationsLive, :index,
          as: :tenant_notifications
      end
    end
  end

  if Application.compile_env(:qpbx, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: QPBX.Web.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
