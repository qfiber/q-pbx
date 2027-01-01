defmodule QPBX.Core do
  @moduledoc """
  Public API of the core area: tenants, plans, limits, users, roles and the audit log.
  See `lib/qpbx/core/README.md`.

  Every function that changes data takes an `actor` (a `PlatformAdmin`, a `User`, or
  `{:system, name}`) and writes an audit entry in the same transaction.
  """
  use Boundary,
    deps: [QPBX.Repo, QPBX.Events],
    exports: [
      BackupSettings,
      Countries,
      CountrySpecialNumbers,
      DestinationClass,
      Plan,
      Reseller,
      Tenant,
      AgentChange,
      PlatformAdmin,
      ResellerAdmin,
      User,
      AuditLog,
      Vault,
      UserSession,
      SessionSweeper,
      Scope,
      KeyProvider,
      TLS,
      Leader,
      Reservations,
      LocalDay,
      WholeList,
      Cluster,
      SipCredential,
      Extension,
      Device,
      DeviceKey,
      Trunk,
      TrunkAddress,
      Did,
      OutboundRoute,
      EmergencyRoute,
      NumberRule,
      NumberClass,
      Numbers,
      Formats,
      IP,
      Pin,
      ApiKey,
      MailSettings,
      SsoSettings,
      PlatformSettings,
      RingGroup,
      RingGroup.Member,
      Conference,
      Queue,
      Queue.Member,
      PagingGroup,
      TimeCondition,
      TimeCondition.Rule,
      Ivr,
      Ivr.Option,
      Announcement,
      VoiceAgent,
      Contact,
      Location,
      ParkingLot,
      TenantCertificate,
      CallSettings,
      PlatformLimits,
      SharedSettings,
      SharedResellers,
      HandedUp,
      DateStyle,
      CellSSH,
      ServerUpdate,
      Holiday,
      DialRule,
      InboundRule,
      PushSettings,
      DialGroup,
      FaxBox,
      DialPattern,
      Encrypted.Binary
    ]

  import Ecto.Query
  alias Ecto.Multi

  alias QPBX.Core.{
    Accounts,
    Audit,
    AuditLog,
    BackupSettings,
    Changes,
    Plan,
    PlatformSettings,
    Reseller,
    Resellers,
    Reservations,
    SharedSettings,
    Tenant,
    User
  }

  alias QPBX.Repo

  ## Plans

  def list_plans, do: Repo.all(from p in Plan, order_by: p.name)
  def get_plan!(id), do: Repo.get!(Plan, id)
  def change_plan(%Plan{} = plan \\ %Plan{}, attrs \\ %{}), do: Plan.changeset(plan, attrs)

  @doc "An unsaved plan, allowing the destination classes new plans allow."
  def new_plan do
    classes = for %{in_new_plans: true, key: k} <- list_destination_classes(), do: k
    %Plan{allowed_destination_classes: classes}
  end

  @doc """
  The `plans` offered for a new company: in a cell of a directory the directory's, once there are any
  among them; its own stay for the companies on them.
  """
  @spec offered_plans([Plan.t()]) :: [Plan.t()]
  def offered_plans(plans) do
    theirs = Enum.filter(plans, & &1.from_directory)
    if theirs == [] or SharedSettings.changeable() == :ok, do: plans, else: theirs
  end

  def create_plan(attrs, actor) do
    with :ok <- SharedSettings.changeable(),
         do: save(:insert, Plan.changeset(new_plan(), attrs), "plan.create", actor)
  end

  @doc "Updates a plan; call control picks up the new limits of its tenants at once."
  def update_plan(%Plan{} = plan, attrs, actor) do
    with :ok <- SharedSettings.changeable() do
      save(:update, Plan.changeset(plan, attrs), "plan.update", actor)
      |> Changes.announce(nil, "plans")
    end
  end

  ## Call queues (QPBX.Core.Queues)

  defdelegate list_queues(scope), to: QPBX.Core.Queues, as: :list
  defdelegate get_queue!(scope, id), to: QPBX.Core.Queues, as: :get!

  defdelegate change_queue(queue \\ %QPBX.Core.Queue{}, attrs \\ %{}),
    to: QPBX.Core.Queues,
    as: :change

  defdelegate create_queue(scope, attrs, actor), to: QPBX.Core.Queues, as: :create
  defdelegate update_queue(scope, queue, attrs, actor), to: QPBX.Core.Queues, as: :update
  defdelegate delete_queue(scope, queue, actor), to: QPBX.Core.Queues, as: :delete

  ## Queue agents (QPBX.Core.Agents; an agent's id is its extension's)

  defdelegate list_agents(scope), to: QPBX.Core.Agents, as: :list
  defdelegate get_agent(scope, ext_id), to: QPBX.Core.Agents, as: :get

  defdelegate set_agent_status(scope, ext_id, attrs, actor),
    to: QPBX.Core.Agents,
    as: :set_status

  defdelegate toggle_agent(scope, ext_id, what, actor), to: QPBX.Core.Agents, as: :toggle
  defdelegate agent_pauses(scope, range), to: QPBX.Core.Agents, as: :pauses
  defdelegate agent_lamps(tenant_id), to: QPBX.Core.Agents, as: :lamps
  defdelegate agent_tenant_ids(), to: QPBX.Core.Agents, as: :tenant_ids
  defdelegate agent_statuses(), to: QPBX.Core.AgentSession, as: :statuses

  ## Paging groups (QPBX.Core.PagingGroups)

  defdelegate list_paging_groups(scope), to: QPBX.Core.PagingGroups, as: :list
  defdelegate get_paging_group!(scope, id), to: QPBX.Core.PagingGroups, as: :get!

  defdelegate change_paging_group(group \\ %QPBX.Core.PagingGroup{}, attrs \\ %{}),
    to: QPBX.Core.PagingGroups,
    as: :change

  defdelegate create_paging_group(scope, attrs, actor), to: QPBX.Core.PagingGroups, as: :create

  defdelegate update_paging_group(scope, group, attrs, actor),
    to: QPBX.Core.PagingGroups,
    as: :update

  defdelegate delete_paging_group(scope, group, actor), to: QPBX.Core.PagingGroups, as: :delete

  ## Conference rooms (QPBX.Core.Conferences)

  defdelegate list_conferences(scope), to: QPBX.Core.Conferences, as: :list
  defdelegate get_conference!(scope, id), to: QPBX.Core.Conferences, as: :get!
  defdelegate get_conference_any(id), to: QPBX.Core.Conferences, as: :get_any

  defdelegate change_conference(room \\ %QPBX.Core.Conference{}, attrs \\ %{}),
    to: QPBX.Core.Conferences,
    as: :change

  defdelegate create_conference(scope, attrs, actor), to: QPBX.Core.Conferences, as: :create
  defdelegate update_conference(scope, room, attrs, actor), to: QPBX.Core.Conferences, as: :update
  defdelegate delete_conference(scope, room, actor), to: QPBX.Core.Conferences, as: :delete

  ## Ring groups (QPBX.Core.RingGroups)

  defdelegate list_ring_groups(scope), to: QPBX.Core.RingGroups, as: :list
  defdelegate get_ring_group!(scope, id), to: QPBX.Core.RingGroups, as: :get!

  defdelegate change_ring_group(group \\ %QPBX.Core.RingGroup{}, attrs \\ %{}),
    to: QPBX.Core.RingGroups,
    as: :change

  defdelegate create_ring_group(scope, attrs, actor), to: QPBX.Core.RingGroups, as: :create
  defdelegate update_ring_group(scope, group, attrs, actor), to: QPBX.Core.RingGroups, as: :update
  defdelegate delete_ring_group(scope, group, actor), to: QPBX.Core.RingGroups, as: :delete

  @doc "Whether a tenant's plan includes a feature (`QPBX.Core.Plan.features/0`); needs the plan loaded."
  def plan_feature?(%Tenant{plan: %Plan{features: f}}, name), do: (f || %{})[name] == true
  def plan_feature?(_, _), do: false

  ## Recording rules (QPBX.Core.RecordingPolicies)

  ## Fax boxes

  alias QPBX.Core.FaxBoxes
  defdelegate list_fax_boxes(scope), to: FaxBoxes, as: :list
  defdelegate get_fax_box!(scope, id), to: FaxBoxes, as: :get!
  defdelegate change_fax_box(box \\ %QPBX.Core.FaxBox{}, attrs \\ %{}), to: FaxBoxes, as: :change
  defdelegate create_fax_box(scope, attrs, actor), to: FaxBoxes, as: :create
  defdelegate update_fax_box(scope, box, attrs, actor), to: FaxBoxes, as: :update
  defdelegate delete_fax_box(scope, box, actor), to: FaxBoxes, as: :delete
  defdelegate visible_fax_boxes(scope, user), to: FaxBoxes, as: :visible
  defdelegate fax_box_number(scope, box_id), to: FaxBoxes, as: :number
  defdelegate fax_box_of(tenant_id, id), to: FaxBoxes, as: :of

  ## Dial rules (who can call what)

  alias QPBX.Core.DialRules
  defdelegate list_dial_rules(scope), to: DialRules, as: :list_rules
  defdelegate list_dial_groups(scope), to: DialRules, as: :list_groups
  defdelegate get_dial_rule!(scope, id), to: DialRules, as: :get_rule!
  defdelegate get_dial_group!(scope, id), to: DialRules, as: :get_group!
  defdelegate change_dial_rule(rule, attrs, number_rule), to: DialRules, as: :change_rule
  defdelegate change_dial_group(group, attrs \\ %{}), to: DialRules, as: :change_group
  defdelegate create_dial_rule(scope, attrs, actor), to: DialRules, as: :create_rule
  defdelegate update_dial_rule(scope, rule, attrs, actor), to: DialRules, as: :update_rule
  defdelegate delete_dial_rule(scope, rule, actor), to: DialRules, as: :delete_rule
  defdelegate create_dial_group(scope, attrs, actor), to: DialRules, as: :create_group
  defdelegate update_dial_group(scope, group, attrs, actor), to: DialRules, as: :update_group
  defdelegate delete_dial_group(scope, group, actor), to: DialRules, as: :delete_group
  defdelegate dial_presets(number_rule), to: DialRules, as: :presets

  defdelegate apply_dial_preset(scope, key, target_type, target_id, names, actor),
    to: DialRules,
    as: :apply_preset

  defdelegate dial_decision(compiled, ext_id, e164, now \\ DateTime.utc_now()),
    to: DialRules,
    as: :decide

  # Who may call in (QPBX.Core.InboundRules).
  alias QPBX.Core.InboundRules
  defdelegate list_inbound_rules(scope), to: InboundRules, as: :list
  defdelegate get_inbound_rule!(scope, id), to: InboundRules, as: :get!
  defdelegate change_inbound_rule(rule, attrs, number_rule), to: InboundRules, as: :change
  defdelegate create_inbound_rule(scope, attrs, actor), to: InboundRules, as: :create
  defdelegate update_inbound_rule(scope, rule, attrs, actor), to: InboundRules, as: :update
  defdelegate delete_inbound_rule(scope, rule, actor), to: InboundRules, as: :delete
  defdelegate inbound_decision(rules, did_id, caller), to: InboundRules, as: :decide

  ## A tenant's own email server (QPBX.Core.TenantMail, #17)

  alias QPBX.Core.TenantMail
  @doc "The tenant's email server settings (empty when none are saved)."
  defdelegate mail_settings(scope), to: TenantMail, as: :get
  defdelegate change_mail_settings(settings, attrs \\ %{}), to: TenantMail, as: :change

  @doc "Saves them, audited without the password; `{:error, :not_in_plan}` without the plan's `smtp`."
  defdelegate put_mail_settings(scope, attrs, actor), to: TenantMail, as: :put
  @doc "The tenant's server when its emails go through it, else nil (the platform's)."
  defdelegate tenant_mail(tenant_id), to: TenantMail, as: :in_use

  ## Single sign-on of a company's users (QPBX.Core.Sso, #92)

  alias QPBX.Core.Sso
  @doc "The company's single sign-on settings (new ones when it is off)."
  defdelegate sso_settings(scope), to: Sso, as: :get
  defdelegate change_sso(settings, attrs \\ %{}), to: Sso, as: :change

  @doc "Saves them with the provider's endpoints; `{:error, :not_allowed}` unless by the company's own user."
  defdelegate put_sso(scope, changeset, found, actor), to: Sso, as: :put
  defdelegate delete_sso(scope, actor), to: Sso, as: :delete
  @doc "`{tenant, settings}` of the company with this slug and single sign-on, or nil."
  defdelegate sso_of(slug), to: Sso, as: :of_slug
  @doc "Whether this account signs in through single sign-on only."
  defdelegate sso_only?(account), to: Sso, as: :only?
  @doc "The account of a person the provider proved: `{:ok, user}` or `{:error, reason}`."
  defdelegate sso_sign_in(settings, claims), to: Sso, as: :sign_in

  ## Users kept by the company's directory (QPBX.Core.Scim)

  @doc "A new token for the company's directory: `{:ok, token}`, shown once; only by the company's own user."
  defdelegate new_scim_token(scope, actor), to: QPBX.Core.Scim, as: :new_token
  defdelegate revoke_scim_token(scope, actor), to: QPBX.Core.Scim, as: :revoke_token
  @doc "The settings of the company behind a directory's token."
  defdelegate authenticate_scim(token), to: QPBX.Core.Scim, as: :authenticate
  @doc "Users the directory sees: `{total, users}`."
  defdelegate scim_users(settings, filter, offset, limit), to: QPBX.Core.Scim, as: :list
  defdelegate scim_user(settings, id), to: QPBX.Core.Scim, as: :fetch
  defdelegate create_scim_user(settings, attrs), to: QPBX.Core.Scim, as: :create
  defdelegate update_scim_user(settings, user, attrs), to: QPBX.Core.Scim, as: :update
  defdelegate delete_scim_user(settings, user), to: QPBX.Core.Scim, as: :delete

  ## Mobile wake-up (QPBX.Core.MobilePush)

  alias QPBX.Core.MobilePush
  defdelegate push_settings(scope), to: MobilePush, as: :get
  defdelegate push_settings_of(tenant_id), to: MobilePush, as: :of
  defdelegate change_push_settings(settings, attrs \\ %{}), to: MobilePush, as: :change
  defdelegate put_push_settings(scope, attrs, actor), to: MobilePush, as: :put

  defdelegate recording_policies(scope), to: QPBX.Core.RecordingPolicies, as: :get
  defdelegate recording_modes(), to: QPBX.Core.RecordingPolicies, as: :modes
  defdelegate recording_retention(scope), to: QPBX.Core.RecordingRetention, as: :get

  defdelegate set_recording_retention(scope, attrs, actor),
    to: QPBX.Core.RecordingRetention,
    as: :set

  @doc false
  # The days in force for a tenant (Telephony's daily prune).
  def recording_retention_days(%Tenant{} = t), do: QPBX.Core.RecordingRetention.of(t).in_force

  defdelegate set_recording_policy(scope, type, target_id, mode, actor),
    to: QPBX.Core.RecordingPolicies,
    as: :set

  defdelegate recording_mode_for(policies, called_ext, calling_ext, route_id),
    to: QPBX.Core.RecordingPolicies,
    as: :mode_for

  ## Call parking (QPBX.Core.Parking)

  defdelegate parking(scope), to: QPBX.Core.Parking, as: :get
  defdelegate change_parking(lot, attrs \\ %{}), to: QPBX.Core.Parking, as: :change
  defdelegate save_parking(scope, attrs, actor), to: QPBX.Core.Parking, as: :save
  defdelegate parking_slots(lot), to: QPBX.Core.ParkingLot, as: :slot_numbers

  ## How the company's calls behave (QPBX.Core.CallSettings)

  defdelegate call_settings(scope), to: QPBX.Core.CallSettings, as: :get

  defdelegate change_call_settings(settings, attrs \\ %{}),
    to: QPBX.Core.CallSettings,
    as: :changeset

  defdelegate save_call_settings(scope, attrs, actor), to: QPBX.Core.CallSettings, as: :save

  ## Feature codes (QPBX.Core.FeatureCodes)

  defdelegate feature_codes(scope), to: QPBX.Core.FeatureCodes, as: :codes
  defdelegate feature_code_defaults(), to: QPBX.Core.FeatureCodes, as: :defaults
  defdelegate feature_code_names(), to: QPBX.Core.FeatureCodes, as: :names
  defdelegate feature_code_suffix?(name), to: QPBX.Core.FeatureCodes, as: :suffix?
  defdelegate save_feature_codes(scope, codes, actor), to: QPBX.Core.FeatureCodes, as: :save

  ## IVR menus (QPBX.Core.Ivrs)

  defdelegate list_ivrs(scope), to: QPBX.Core.Ivrs, as: :list
  defdelegate get_ivr!(scope, id), to: QPBX.Core.Ivrs, as: :get!
  defdelegate change_ivr(ivr \\ %QPBX.Core.Ivr{}, attrs \\ %{}), to: QPBX.Core.Ivrs, as: :change
  defdelegate create_ivr(scope, attrs, actor), to: QPBX.Core.Ivrs, as: :create
  defdelegate update_ivr(scope, ivr, attrs, actor), to: QPBX.Core.Ivrs, as: :update
  defdelegate delete_ivr(scope, ivr, actor), to: QPBX.Core.Ivrs, as: :delete

  ## Announcements (QPBX.Core.Announcements)

  alias QPBX.Core.Announcements, as: Ann
  defdelegate list_announcements(scope), to: Ann, as: :list
  defdelegate get_announcement!(scope, id), to: Ann, as: :get!

  defdelegate change_announcement(a \\ %QPBX.Core.Announcement{}, attrs \\ %{}),
    to: Ann,
    as: :change

  defdelegate create_announcement(scope, attrs, actor), to: Ann, as: :create
  defdelegate update_announcement(scope, a, attrs, actor), to: Ann, as: :update
  defdelegate delete_announcement(scope, a, actor), to: Ann, as: :delete

  ## AI voice agents (QPBX.Core.VoiceAgents); made and changed through QPBX.Telephony, which checks
  ## their address first

  alias QPBX.Core.VoiceAgents
  defdelegate list_voice_agents(scope), to: VoiceAgents, as: :list
  defdelegate get_voice_agent!(scope, id), to: VoiceAgents, as: :get!

  defdelegate change_voice_agent(a \\ %QPBX.Core.VoiceAgent{}, attrs \\ %{}),
    to: VoiceAgents,
    as: :change

  defdelegate create_voice_agent(scope, attrs, actor), to: VoiceAgents, as: :create
  defdelegate update_voice_agent(scope, a, attrs, actor), to: VoiceAgents, as: :update
  defdelegate delete_voice_agent(scope, a, actor), to: VoiceAgents, as: :delete

  ## The company phonebook (QPBX.Core.Contacts)

  defdelegate list_contacts(scope), to: QPBX.Core.Contacts, as: :list
  defdelegate get_contact!(scope, id), to: QPBX.Core.Contacts, as: :get!

  defdelegate change_contact(c \\ %QPBX.Core.Contact{}, attrs \\ %{}),
    to: QPBX.Core.Contacts,
    as: :change

  defdelegate create_contact(scope, attrs, actor), to: QPBX.Core.Contacts, as: :create
  defdelegate update_contact(scope, c, attrs, actor), to: QPBX.Core.Contacts, as: :update
  defdelegate delete_contact(scope, c, actor), to: QPBX.Core.Contacts, as: :delete

  ## Locations, for emergency calls (QPBX.Core.Locations, #58)

  alias QPBX.Core.{Locations, NumberLocations}
  defdelegate list_locations(scope), to: Locations, as: :list
  defdelegate get_location!(scope, id), to: Locations, as: :get!

  defdelegate change_location(l \\ %QPBX.Core.Location{}, attrs \\ %{}),
    to: Locations,
    as: :change

  defdelegate create_location(scope, attrs, actor), to: Locations, as: :create
  defdelegate update_location(scope, l, attrs, actor), to: Locations, as: :update
  defdelegate delete_location(scope, l, actor), to: Locations, as: :delete

  defdelegate set_device_location(scope, device_id, location_id, actor),
    to: Locations,
    as: :set_device

  defdelegate device_location(device), to: Locations, as: :of_device
  defdelegate device_registered(tid, login, address), to: Locations, as: :registered
  defdelegate login_location(tid, login), to: Locations, as: :of_login
  defdelegate unlocated(scope), to: Locations
  defdelegate number_locations(scope), to: NumberLocations, as: :list
  defdelegate number_location(scope, id), to: NumberLocations, as: :get
  defdelegate set_my_device_location(scope, device_id, location_id, actor), to: QPBX.Core.Users

  ## Time conditions and holidays (QPBX.Core.TimeConditions)

  alias QPBX.Core.TimeConditions, as: TC
  defdelegate list_time_conditions(scope), to: TC, as: :list
  defdelegate get_time_condition!(scope, id), to: TC, as: :get!

  defdelegate change_time_condition(tc \\ %QPBX.Core.TimeCondition{}, attrs \\ %{}),
    to: TC,
    as: :change

  defdelegate create_time_condition(scope, attrs, actor), to: TC, as: :create
  defdelegate update_time_condition(scope, tc, attrs, actor), to: TC, as: :update
  defdelegate set_time_condition_override(scope, tc, override, actor), to: TC, as: :set_override
  defdelegate toggle_time_condition(scope, code, actor), to: TC, as: :toggle
  defdelegate delete_time_condition(scope, tc, actor), to: TC, as: :delete
  defdelegate list_holidays(scope), to: TC
  defdelegate change_holiday(attrs \\ %{}), to: TC
  defdelegate create_holiday(scope, attrs, actor), to: TC
  defdelegate delete_holiday(scope, id, actor), to: TC

  @doc "Whether a time condition is open at `now` (UTC) in `tz`, given the tenant's holidays."
  defdelegate time_condition_open?(tc, holidays, now, tz), to: QPBX.Core.TimeCondition, as: :open?

  ## Platform settings (outgoing email, the sign-in human check)

  @doc "The platform's settings row; empty fields fall back to the installation's values."
  def platform_settings, do: Repo.get!(PlatformSettings, true)

  def change_platform_settings(settings \\ platform_settings(), attrs \\ %{}),
    do: PlatformSettings.changeset(settings, attrs)

  @doc "Backups set up in the portal, or a new unsaved one with its defaults."
  def backup_settings,
    do: Repo.get(BackupSettings, true) || %BackupSettings{id: true}

  def change_backup_settings(attrs \\ %{}),
    do: BackupSettings.changeset(backup_settings(), attrs)

  @doc """
  Saves where backups go and their password (audited, without keys); the caller then asks the
  server to apply them (`QPBX.Web.Health.Backups.setup/2`).
  """
  def save_backup_settings(attrs, actor) do
    cs = change_backup_settings(attrs)

    Repo.transaction(fn ->
      with {:ok, s} <- Repo.insert_or_update(cs),
           {:ok, _} <-
             audit(actor, "backup.setup", nil, %{
               type: s.type,
               target: BackupSettings.target(s)
             }) do
        s
      else
        {:error, e} -> Repo.rollback(e)
      end
    end)
  end

  @doc "The welcome steps are done (or skipped): the dashboard no longer opens them (audited)."
  def finish_welcome(actor) do
    Repo.transaction(fn ->
      with {:ok, s} <-
             platform_settings()
             |> Ecto.Changeset.change(welcome_finished_at: DateTime.utc_now(:second))
             |> Repo.update(),
           {:ok, _} <- audit(actor, "platform_settings.welcome_finished", nil, %{}) do
        s
      else
        {:error, e} -> Repo.rollback(e)
      end
    end)
  end

  @log_server ~w(syslog_server_logs syslog_host syslog_port syslog_transport syslog_ca_pem)a

  @doc "Saves platform settings (audited, passwords and secrets left out of the audit)."
  def update_platform_settings(attrs, actor) do
    cs = change_platform_settings(platform_settings(), attrs)
    with :ok <- SharedSettings.changeable(cs), do: save_platform_settings(cs, actor)
  end

  defp save_platform_settings(cs, actor) do
    Repo.transaction(fn ->
      with {:ok, s} <- Repo.update(cs),
           {:ok, _} <- audit(actor, "platform_settings.update", nil, cs.changes) do
        s
      else
        {:error, e} -> Repo.rollback(e)
      end
    end)
    |> announce_recording(cs)
    |> request_log_export(cs)
  end

  # Root's job on this server reads where its logs go again.
  defp request_log_export({:ok, _} = ok, cs) do
    if Enum.any?(@log_server, &is_map_key(cs.changes, &1)), do: QPBX.Core.LogExport.request()
    ok
  end

  defp request_log_export(error, _cs), do: error

  # Call control keeps this one in memory.
  defp announce_recording(result, %{changes: %{record_emergency_calls: _}}),
    do: Changes.announce(result, nil, "platform_settings")

  defp announce_recording(result, _cs), do: result

  ## Logs to an outside server (see QPBX.Core.LogExport and docs/LOGS.md)

  @doc "Audit entries the log server has not taken yet, oldest first, as `{entry, place}`."
  defdelegate next_audit_exports(limit), to: QPBX.Core.LogExport, as: :next
  @doc "The log server took this one and all before it."
  defdelegate audit_exported(entry), to: QPBX.Core.LogExport, as: :sent
  @doc "How the export is doing: `%{sent_at, waiting, server}`."
  defdelegate log_export_state(), to: QPBX.Core.LogExport, as: :state

  ## Operating system updates on the servers (see QPBX.Core.ServerUpdates)

  defdelegate list_server_updates(), to: QPBX.Core.ServerUpdates, as: :list
  defdelegate waiting_server_updates(), to: QPBX.Core.ServerUpdates, as: :waiting
  defdelegate check_server_updates(actor), to: QPBX.Core.ServerUpdates, as: :check

  ## Platform limits (see QPBX.Core.PlatformLimits)

  defdelegate platform_limits(), to: QPBX.Core.PlatformLimits, as: :get

  defdelegate change_platform_limits(limits, attrs \\ %{}),
    to: QPBX.Core.PlatformLimits,
    as: :changeset

  defdelegate update_platform_limits(attrs, actor), to: QPBX.Core.PlatformLimits, as: :update

  @doc "The largest upload of a kind (`:fax`, `:audio`, `:csv`, `:backup`), in bytes."
  defdelegate max_upload(kind), to: QPBX.Core.PlatformLimits, as: :max_bytes

  ## Resellers (platform; see QPBX.Core.Resellers and docs/RESELLERS.md)

  @doc "Every reseller with its number of companies, by name: `[{reseller, count}]`."
  defdelegate list_resellers(), to: Resellers, as: :list
  defdelegate get_reseller!(id), to: Resellers, as: :get!
  @doc "A reseller's companies, by name."
  defdelegate reseller_tenants(reseller), to: Resellers, as: :tenants
  defdelegate change_reseller(reseller \\ %Reseller{}, attrs \\ %{}), to: Resellers, as: :change
  defdelegate create_reseller(attrs, actor), to: Resellers, as: :create
  @doc "Changes a reseller; a plan one of its companies is on cannot be taken away."
  defdelegate update_reseller(reseller, attrs, actor), to: Resellers, as: :update
  @doc "Deletes a reseller: `{:error, :has_tenants}` while it has companies."
  defdelegate delete_reseller(reseller, actor), to: Resellers, as: :delete

  ## A reseller's brand, address and mail server (QPBX.Core.ResellerBrands, QPBX.Core.Brand)

  defdelegate change_reseller_brand(reseller, attrs \\ %{}),
    to: QPBX.Core.ResellerBrands,
    as: :change

  defdelegate update_reseller_brand(reseller, attrs, actor),
    to: QPBX.Core.ResellerBrands,
    as: :update

  defdelegate finish_reseller_onboarding(reseller, actor),
    to: QPBX.Core.ResellerBrands,
    as: :finish

  defdelegate reseller_mail(tenant_id), to: QPBX.Core.ResellerBrands, as: :mail
  defdelegate check_logo(binary), to: QPBX.Core.Brand, as: :logo
  defdelegate brand_fields(), to: QPBX.Core.Brand, as: :fields
  def get_reseller(id), do: QPBX.Repo.get(Reseller, id)
  defdelegate reseller_default_address(reseller), to: QPBX.Core.Brand, as: :default_address

  ## Addresses of companies and resellers (QPBX.Core.Addresses)

  alias QPBX.Core.Addresses
  defdelegate address_owner(host), to: Addresses, as: :owner
  defdelegate free_address?(host, tenant_id), to: Addresses, as: :free_for?
  defdelegate custom_domain?(host), to: Addresses, as: :custom?
  defdelegate default_host(account), to: Addresses
  defdelegate certificate_domains(), to: Addresses, as: :all
  defdelegate portal_url(account_or_company), to: Addresses
  defdelegate change_tenant_domain(tenant, attrs \\ %{}), to: Addresses, as: :change
  defdelegate update_tenant_domain(tenant, attrs, actor), to: Addresses, as: :update

  ## A reseller's own companies (QPBX.Core.ResellerTenants), in its scope

  alias QPBX.Core.ResellerTenants
  defdelegate list_reseller_tenants(scope), to: ResellerTenants, as: :list
  defdelegate get_reseller_tenant!(scope, id), to: ResellerTenants, as: :get!
  defdelegate list_reseller_plans(scope), to: ResellerTenants, as: :plans
  defdelegate act_in_tenant(reseller_admin, tenant_id), to: ResellerTenants, as: :act_in
  defdelegate reseller_names(ids), to: ResellerTenants

  defdelegate create_reseller_tenant(scope, attrs, admin_attrs, actor),
    to: ResellerTenants,
    as: :create

  defdelegate update_reseller_tenant(scope, id, attrs, actor), to: ResellerTenants, as: :update

  defdelegate list_reseller_audit_logs(scope, limit \\ 300, before \\ nil),
    to: ResellerTenants,
    as: :audit_logs

  defdelegate reseller_account_emails(scope, ids), to: ResellerTenants, as: :account_emails

  ## How much of its limits a reseller uses (QPBX.Core.ResellerUse)

  alias QPBX.Core.ResellerUse
  @doc "Companies, extensions and numbers of these resellers in this installation, by id."
  defdelegate reseller_use_here(ids), to: ResellerUse, as: :here
  @doc "And of one in the other cells of a directory, as it said last."
  defdelegate reseller_use_elsewhere(reseller), to: ResellerUse, as: :elsewhere
  defdelegate copied_reseller_ids(), to: ResellerUse, as: :copied
  defdelegate put_reseller_use_elsewhere(uses), to: ResellerUse, as: :put_elsewhere

  @doc "Every reseller with its limit of calls at once and its share of it in a directory's cell (`QPBX.Directory.CallShares`)."
  defdelegate reseller_call_shares(), to: ResellerUse, as: :call_shares
  @doc "Keeps a new share, unless another server did meanwhile (false)."
  defdelegate put_reseller_call_share(had, now), to: ResellerUse, as: :put_call_share
  @doc "After joining a directory: its numbers of the shares it gave start again."
  defdelegate reseller_shares_joined(), to: ResellerUse, as: :joined

  @doc "`[{id, limit of calls at once}]` of these resellers, their rows held until the transaction ends."
  defdelegate lock_reseller_limits(ids), to: Resellers, as: :lock_limits

  ## The brand people see, and a company's own (QPBX.Core.Brands)

  alias QPBX.Core.Brands
  defdelegate brand(account_or_owner), to: Brands, as: :of
  defdelegate brand_of_host(host), to: Brands, as: :of_host
  defdelegate brand_owner(id), to: Brands, as: :owner
  defdelegate change_tenant_brand(tenant, attrs \\ %{}), to: Brands, as: :change
  defdelegate update_tenant_brand(tenant, attrs, actor), to: Brands, as: :update
  defdelegate put_brand_logo(owner, theme, key, actor), to: Brands, as: :put_logo
  defdelegate brand_look_fields(), to: QPBX.Core.Brand, as: :look_fields

  @doc "Suspends a company, or a reseller with all its companies (`QPBX.Core.Suspension`)."
  defdelegate suspend(tenant_or_reseller, actor), to: QPBX.Core.Suspension
  @doc "Lifts a suspension."
  defdelegate resume(tenant_or_reseller, actor), to: QPBX.Core.Suspension
  @doc "Whether a company is suspended, by itself or with its reseller."
  defdelegate suspended?(tenant), to: QPBX.Core.Suspension

  ## Tenants

  def list_tenants, do: Repo.all(from t in Tenant, order_by: t.name, preload: [:plan, :reseller])

  @doc "The free part of the disk that `path` is on, in percent: `{:ok, percent}` or `{:error, text}`."
  defdelegate free_percent(path), to: QPBX.Core.Disk

  @doc "Pauses a company for its move to another cell, resumes it, or notes that it is there now (`QPBX.Core.Moving`)."
  defdelegate hold_tenant(id), to: QPBX.Core.Moving, as: :hold
  defdelegate resume_tenant_here(id), to: QPBX.Core.Moving, as: :resume
  defdelegate tenant_gone(id, cell, address), to: QPBX.Core.Moving, as: :gone

  @doc "In the old cell, once it is gone: its rows. `QPBX.Telephony.remove_moved_tenant/1` takes its files too."
  defdelegate remove_moved_tenant(tenant), to: QPBX.Core.Moving, as: :remove

  @doc "In the new cell, in the transaction that wrote it: whether its addresses and trunks are as this cell would take them; its names as the directory compares them."
  defdelegate check_arrival(id), to: QPBX.Core.ArrivalCheck, as: :run
  defdelegate tenant_name_digests(id), to: QPBX.Core.Reservations, as: :digests
  defdelegate name_digest(name), to: QPBX.Core.Reservations, as: :digest

  @doc "As `check_arrival/1`, only the texts that reach a command: for records that come later."
  @spec check_arrival_texts(String.t()) :: :ok | {:error, String.t()}
  defdelegate check_arrival_texts(id), to: QPBX.Core.ArrivalCheck, as: :texts

  @doc "In the new cell: in the transaction that wrote it, and after the commit."
  defdelegate tenant_arrived(id), to: QPBX.Core.Moving, as: :arrived
  defdelegate announce_arrival(id), to: QPBX.Core.Moving, as: :announce

  @doc "The companies paused to move or gone, whose own calls and faxes nobody places; and those only paused."
  defdelegate moving_tenants(), to: QPBX.Core.Moving, as: :ids
  defdelegate paused_tenants(), to: QPBX.Core.Moving, as: :paused

  @doc "How many extensions and numbers each company has: `%{tenant_id => %{extensions: n, numbers: n}}`; one with neither is left out, and the copy of one that moved to another cell."
  @spec count_by_tenant() :: %{String.t() => %{extensions: integer(), numbers: integer()}}
  def count_by_tenant do
    count = fn schema ->
      Map.new(
        Repo.all(
          from r in schema,
            join: t in Tenant,
            on: t.id == r.tenant_id and is_nil(t.moved_to),
            group_by: r.tenant_id,
            select: {r.tenant_id, count()}
        )
      )
    end

    {extensions, numbers} = {count.(QPBX.Core.Extension), count.(QPBX.Core.Did)}

    for id <- Enum.uniq(Map.keys(extensions) ++ Map.keys(numbers)), into: %{} do
      {id, %{extensions: extensions[id] || 0, numbers: numbers[id] || 0}}
    end
  end

  @doc "Whether any company has an extension yet (the platform's view)."
  @spec any_extension?() :: boolean()
  def any_extension?, do: Repo.exists?(QPBX.Core.Extension)

  @doc "Names of these companies by id; with a reseller's id only of its own."
  @spec tenant_names([String.t()], String.t() | nil) :: %{String.t() => String.t()}
  def tenant_names(ids, reseller_id \\ nil) do
    names = from t in Tenant, where: t.id in ^ids, select: {t.id, t.name}
    names = if reseller_id, do: where(names, reseller_id: ^reseller_id), else: names
    Map.new(Repo.all(names))
  end

  def get_tenant!(id), do: Tenant |> Repo.get!(id) |> Repo.preload(:plan)

  @doc "A tenant with its plan, or nil (background jobs: it may have been removed)."
  def get_tenant(id), do: Tenant |> Repo.get(id) |> Repo.preload(:plan)

  def change_tenant(%Tenant{} = tenant \\ %Tenant{}, attrs \\ %{}),
    do: Tenant.changeset(tenant, attrs, sip_base_domain())

  def create_tenant(attrs, actor) do
    id = Ecto.UUID.generate()

    Reservations.write(fn -> id |> new_tenant(attrs) |> refers() end, actor, fn ->
      insert_tenant(id, attrs, actor)
    end)
  end

  defp insert_tenant(id, attrs, actor),
    do: save(:insert, new_tenant(id, attrs), "tenant.create", actor) |> tenant_changed()

  defp new_tenant(id, attrs) do
    cs = checked_tenant(%Tenant{}, attrs)

    cs =
      if QPBX.Core.Numbering.platform_rule().country_code,
        do: cs,
        else: Ecto.Changeset.add_error(cs, :base, "set the platform's number format first")

    Reservations.with_id(cs, id)
  end

  defp refers(cs), do: Reservations.refers(cs, plan_id: Plan, reseller_id: Reseller)

  defp checked_tenant(tenant, attrs),
    do: tenant |> Tenant.changeset(attrs, sip_base_domain()) |> Resellers.validate_tenant()

  def update_tenant(%Tenant{} = tenant, attrs, actor) do
    Reservations.write(fn -> tenant |> checked_tenant(attrs) |> refers() end, actor, fn ->
      Repo.transaction(fn ->
        tenant
        |> checked_tenant(attrs)
        |> save_tenant(actor)
        |> QPBX.Core.Dids.follow_tenant(tenant)
      end)
    end)
    |> tenant_changed()
  end

  defp save_tenant(cs, actor) do
    case save(:update, cs, "tenant.update", actor) do
      {:ok, saved} -> saved
      {:error, cs} -> Repo.rollback(cs)
    end
  end

  @doc """
  Deletes a tenant and everything of it (its rows cascade; its numbers go back to the
  platform or its reseller's pool, unassigned; its audit entries stay, without the tenant). Audited as a platform
  action; Kamailio and the call cache drop its domain and logins at once. Its stored files are
  not touched here: `QPBX.Telephony.delete_tenant/2` takes them too.
  """
  def delete_tenant(%Tenant{suspended_by: "platform"}, %{reseller_id: r}) when is_binary(r),
    do: {:error, :suspended_by_platform}

  # Its files would go before anything else notices.
  def delete_tenant(%Tenant{moving_at: %DateTime{}}, _actor), do: {:error, :moving}

  def delete_tenant(%Tenant{} = tenant, actor) do
    Reservations.delete({:organization, tenant.id}, fn ->
      # The entry first: it names the tenant, and the delete then clears that link as for the
      # tenant's other entries.
      Multi.new()
      |> Multi.insert(
        :audit,
        Audit.entry(actor, "tenant.delete", tenant, %{name: tenant.name, slug: tenant.slug})
      )
      |> Multi.delete(:record, tenant)
      |> Audit.commit(:record)
    end)
    |> case do
      {:ok, t} ->
        announce_tenant(t.id)
        QPBX.Core.SipCredentials.announce(t.id)
        {:ok, t}

      error ->
        error
    end
  end

  # Kamailio learns new tenant domains through this event (QPBX.Edge). Inside an outer
  # transaction the row is not visible yet, so the caller announces after its commit.
  defp tenant_changed({:ok, %Tenant{id: id}} = ok) do
    unless Repo.in_transaction?(), do: announce_tenant(id)
    ok
  end

  defp tenant_changed(error), do: error

  defp announce_tenant(id),
    do: QPBX.Events.publish(%QPBX.Events.TenantsChanged{tenant_id: id, at: DateTime.utc_now()})

  @doc """
  Creates a tenant and its first tenant admin in one transaction, so a tenant never exists
  without an admin. Returns `{:ok, %{tenant: t, admin: u}}` or `{:error, :tenant | :admin, changeset}`.
  """
  def create_tenant_with_admin(tenant_attrs, admin_attrs, actor) do
    id = Ecto.UUID.generate()

    Reservations.write(
      fn ->
        [
          id |> new_tenant(tenant_attrs) |> refers(),
          User.changeset(%User{tenant_id: id}, admin_attrs)
        ]
      end,
      actor,
      fn -> insert_tenant_with_admin(id, tenant_attrs, admin_attrs, actor) end
    )
    |> case do
      {:error, %{data: %User{}} = cs} -> {:error, :admin, cs}
      {:error, cs} -> {:error, :tenant, cs}
      result -> result
    end
  end

  defp insert_tenant_with_admin(id, tenant_attrs, admin_attrs, actor) do
    Repo.transaction(fn ->
      with {:ok, tenant} <- insert_tenant(id, tenant_attrs, actor) |> tag(:tenant),
           {:ok, admin} <-
             Accounts.insert_user(tenant, admin_attrs, "tenant_admin", actor) |> tag(:admin) do
        %{tenant: Repo.preload(tenant, :plan), admin: admin}
      else
        {:error, step, cs} -> Repo.rollback({step, cs})
      end
    end)
    |> case do
      {:ok, result} ->
        announce_tenant(result.tenant.id)
        {:ok, result}

      {:error, {step, cs}} ->
        {:error, step, cs}
    end
  end

  defp tag({:ok, v}, _step), do: {:ok, v}
  defp tag({:error, cs}, step), do: {:error, step, cs}

  @doc """
  The limits in force for a tenant: the plan's limits with the tenant's overrides on top.
  Returns a map of limit name (atom; text for the minutes per destination class) to integer,
  or nil for unlimited.
  """
  def effective_limits(%Tenant{} = tenant) do
    tenant = Repo.preload(tenant, :plan)
    overrides = Map.new(tenant.limit_overrides, fn {k, v} -> {to_limit(k), v} end)

    tenant.plan
    |> Map.take(Plan.limits())
    |> Map.merge(tenant.plan.class_minutes)
    |> Map.merge(overrides)
  end

  defp to_limit(k) when is_atom(k), do: k
  # Minutes per destination class are named by text: the classes are data.
  defp to_limit(k), do: Enum.find(Plan.limits(), k, &(Atom.to_string(&1) == k))

  @doc "Language codes the installation offers (config `:qpbx, :locales`)."
  def locales, do: Enum.map(Application.fetch_env!(:qpbx, :locales), & &1.code)

  @doc "Language codes with voice prompts (config `:qpbx, :voice_languages`)."
  def voice_languages,
    do: Enum.map(Application.fetch_env!(:qpbx, :voice_languages), & &1.code)

  def sip_base_domain, do: Application.fetch_env!(:qpbx, :sip_base_domain)

  ## Accounts

  defdelegate create_platform_admin(attrs, actor), to: Accounts
  defdelegate create_user(tenant, attrs, role, actor), to: Accounts
  defdelegate change_user(attrs \\ %{}), to: Accounts
  defdelegate change_platform_admin(attrs \\ %{}), to: Accounts
  defdelegate get_platform_admin(id), to: Accounts
  defdelegate terms_version(), to: Accounts
  defdelegate terms_accepted?(admin), to: Accounts
  defdelegate accept_terms(admin), to: Accounts
  defdelegate get_user(id), to: Accounts
  defdelegate find_account_by_email(email), to: Accounts
  defdelegate find_account_by_email(email, kind), to: Accounts
  defdelegate authenticate_platform_admin(email, password), to: Accounts
  defdelegate authenticate_reseller_admin(email, password), to: Accounts
  defdelegate create_reseller_admin(reseller, attrs, actor), to: Accounts
  defdelegate delete_reseller_admin(admin, actor), to: Accounts
  defdelegate list_reseller_admins(reseller), to: Accounts
  defdelegate change_reseller_admin(attrs \\ %{}), to: Accounts
  defdelegate get_reseller_admin(id), to: Accounts
  defdelegate authenticate_user(email, password), to: Accounts
  defdelegate setup_token(account), to: Accounts
  defdelegate issue_setup_link(account, actor), to: Accounts
  defdelegate list_platform_admins(), to: Accounts
  defdelegate account_emails(ids, tenant_id \\ nil), to: Accounts
  defdelegate account_from_setup_token(token), to: Accounts
  defdelegate change_password(account, attrs \\ %{}), to: Accounts
  defdelegate complete_setup(account, attrs), to: Accounts
  defdelegate new_totp_secret(), to: Accounts
  defdelegate totp_uri(account, secret), to: Accounts
  defdelegate totp_enabled?(account), to: Accounts
  defdelegate enable_totp(account, secret, code), to: Accounts
  defdelegate verify_totp(account, code), to: Accounts
  defdelegate two_factor?(account), to: Accounts

  ## Accounts of a directory's people in its cells (QPBX.Core.DirectoryAccounts)

  defdelegate enter(person, meta), to: QPBX.Core.DirectoryAccounts
  defdelegate leave_directory_accounts(), to: QPBX.Core.DirectoryAccounts, as: :leave
  defdelegate directory_accounts(), to: QPBX.Core.DirectoryAccounts, as: :list
  defdelegate remove_directory_accounts(listed), to: QPBX.Core.DirectoryAccounts, as: :remove
  defdelegate finish_directory_accounts(finished), to: QPBX.Core.DirectoryAccounts, as: :finish
  defdelegate admins(ids), to: QPBX.Core.DirectoryAccounts
  defdelegate admins_only_here(), to: QPBX.Core.HandedUp, as: :only_here

  @doc "In a cell: whether its directory tells these people of the alerts of no company."
  @spec directory_tells_alerts?() :: boolean()
  def directory_tells_alerts?,
    do: Application.fetch_env!(:qpbx, QPBX.Core.Reservations).tells_alerts?()

  ## Passkeys and security keys (QPBX.Core.Passkeys)

  alias QPBX.Core.Passkeys
  defdelegate list_passkeys(account), to: Passkeys, as: :list
  defdelegate passkeys?(account), to: Passkeys, as: :any?
  defdelegate passkeys_here?(account, host), to: Passkeys, as: :here?
  defdelegate passkey_registration(account), to: Passkeys, as: :registration_options
  defdelegate add_passkey(account, proof, challenge, params, keep), to: Passkeys, as: :add
  defdelegate enrol_passkey(account, challenge, params), to: Passkeys, as: :enrol
  defdelegate passkey_sign_in(account), to: Passkeys, as: :authentication_options
  defdelegate verify_passkey(account, challenge, params), to: Passkeys, as: :authenticate
  defdelegate remove_passkey(account, id, proof, keep), to: Passkeys, as: :remove

  @doc "True for text shaped like a recovery code (not a 6-digit code)."
  defdelegate recovery_code?(text), to: QPBX.Core.RecoveryCodes, as: :shaped?

  ## My account (QPBX.Core.OwnAccount)

  alias QPBX.Core.OwnAccount
  defdelegate update_my_profile(account, attrs, actor), to: OwnAccount, as: :update_profile

  defdelegate change_my_password(account, current, attrs, keep),
    to: OwnAccount,
    as: :change_password

  defdelegate set_my_totp(account, proof, secret, code, keep), to: OwnAccount, as: :set_totp
  defdelegate confirm_identity(account, proof), to: QPBX.Core.Accounts, as: :confirm
  defdelegate disable_my_totp(account, proof, keep), to: OwnAccount, as: :disable_totp
  defdelegate new_recovery_codes(account, proof), to: OwnAccount
  defdelegate first_recovery_codes(account), to: OwnAccount
  defdelegate recovery_codes_left(account), to: OwnAccount
  defdelegate reset_totp(account, actor), to: OwnAccount

  ## A tenant's users (tenant admins; see QPBX.Core.Users)

  defdelegate list_tenant_users(scope), to: QPBX.Core.Users, as: :list
  defdelegate invite_user(scope, attrs, actor), to: QPBX.Core.Users, as: :invite

  defdelegate set_user_extension(scope, user_id, ext_id, actor),
    to: QPBX.Core.Users,
    as: :set_extension

  defdelegate set_user_role(scope, user_id, role, actor), to: QPBX.Core.Users, as: :set_role
  @doc "Lets a user sign in (true) or no longer (false: their sessions end at once)."
  defdelegate set_user_active(scope, user_id, active, actor),
    to: QPBX.Core.Users,
    as: :set_active

  defdelegate delete_user(scope, user_id, actor), to: QPBX.Core.Users, as: :delete

  @doc "A tenant admin issues a new setup link for one of the tenant's users: `{:ok, user, token}`."
  defdelegate user_setup_link(scope, user_id, actor), to: QPBX.Core.Users, as: :setup_link
  defdelegate reset_user_totp(scope, user_id, actor), to: QPBX.Core.Users, as: :reset_totp

  @doc "A tenant admin ends every session of one of the tenant's users: `{:ok, count}`."
  defdelegate sign_out_user(scope, user_id, actor), to: QPBX.Core.Users, as: :sign_out

  @doc "The signed-in tenant user's own extension (with devices), or nil."
  defdelegate my_extension(scope), to: QPBX.Core.Users

  @doc "A tenant user changes their own extension's call features (forwarding, DND, follow-me)."
  defdelegate update_my_extension(scope, attrs, actor), to: QPBX.Core.Users

  ## API keys (see QPBX.Core.ApiKeys and QPBX.Core.Idempotency)

  defdelegate list_api_keys(scope), to: QPBX.Core.ApiKeys, as: :list
  defdelegate change_api_key(attrs \\ %{}), to: QPBX.Core.ApiKeys, as: :change

  @doc "Creates a key in the scope (tenant or platform): `{:ok, key, token}`, the token shown once."
  defdelegate create_api_key(scope, attrs, actor), to: QPBX.Core.ApiKeys, as: :create
  defdelegate revoke_api_key(scope, id, actor), to: QPBX.Core.ApiKeys, as: :revoke
  defdelegate authenticate_api_key(token), to: QPBX.Core.ApiKeys, as: :authenticate
  defdelegate api_key_by_id(id, tenant_id), to: QPBX.Core.ApiKeys, as: :authenticate_id
  defdelegate api_key_in_tenant(reseller_key, tenant_id), to: QPBX.Core.ApiKeys, as: :act_in

  # Changes AI agents asked for that wait for an admin (#66).
  defdelegate propose_agent_change(scope, key, attrs), to: QPBX.Core.AgentChanges, as: :propose
  defdelegate list_agent_changes(scope), to: QPBX.Core.AgentChanges, as: :list
  defdelegate get_agent_change(scope, id), to: QPBX.Core.AgentChanges, as: :get
  defdelegate pending_agent_changes(scope), to: QPBX.Core.AgentChanges, as: :pending_count

  defdelegate approve_agent_change(scope, id, admin, run),
    to: QPBX.Core.AgentChanges,
    as: :approve

  defdelegate reject_agent_change(scope, id, admin), to: QPBX.Core.AgentChanges, as: :reject
  defdelegate prune_agent_changes(), to: QPBX.Core.AgentChanges, as: :prune
  defdelegate agent_changes_approval?(scope), to: QPBX.Core.AgentChanges, as: :approval_always?

  defdelegate set_agent_changes_approval(scope, on, actor),
    to: QPBX.Core.AgentChanges,
    as: :set_approval_always

  defdelegate api_rate_limit(key), to: QPBX.Core.ApiKeys, as: :rate_limit
  defdelegate idempotency_claim(key, idem_key, fingerprint), to: QPBX.Core.Idempotency, as: :claim

  defdelegate idempotency_finish(key, idem_key, status, body),
    to: QPBX.Core.Idempotency,
    as: :finish

  ## Sessions (see QPBX.Core.Sessions)

  defdelegate create_session(account, meta \\ %{}), to: QPBX.Core.Sessions, as: :create
  defdelegate fetch_session(token, opts \\ []), to: QPBX.Core.Sessions, as: :fetch
  defdelegate fetch_session_by_id(id, opts), to: QPBX.Core.Sessions, as: :fetch_by_id
  defdelegate pass_sessions(), to: QPBX.Core.Sessions, as: :passes
  defdelegate end_pass_sessions(ids), to: QPBX.Core.Sessions, as: :end_passes
  defdelegate list_sessions(account), to: QPBX.Core.Sessions, as: :list
  defdelegate revoke_session(account, session_id, actor), to: QPBX.Core.Sessions, as: :revoke
  defdelegate revoke_sessions(account, actor, opts \\ []), to: QPBX.Core.Sessions, as: :revoke_all
  defdelegate end_session(token), to: QPBX.Core.Sessions, as: :delete_by_token
  defdelegate session_idle_timeout(), to: QPBX.Core.Sessions, as: :idle_timeout

  ## Login limits (see QPBX.Core.LoginGuard)

  defdelegate login_check(ip), to: QPBX.Core.LoginGuard, as: :check

  defdelegate login_failed(ip, account \\ nil, kind \\ :password, count_ip? \\ true),
    to: QPBX.Core.LoginGuard,
    as: :failure

  defdelegate login_succeeded(ip, account \\ nil), to: QPBX.Core.LoginGuard, as: :success
  defdelegate login_totp_check(account), to: QPBX.Core.LoginGuard, as: :totp_check
  defdelegate login_unblock(ip), to: QPBX.Core.LoginGuard, as: :unblock

  ## Audit log

  @doc "Records an audit entry for a change made outside `QPBX.Core` (for example the firewall)."
  def audit(actor, action, target, changes),
    do: actor |> Audit.entry(action, target, changes) |> Repo.insert()

  @doc """
  The tenant's own audit log, newest first (tenant admins; row-level security in force);
  `before: {inserted_at, id}` pages on from that entry. The people behind its reseller and the
  platform are not named: `actor_label` is the reseller's name or "Platform admin".
  """
  def list_my_audit_logs(
        %QPBX.Core.Scope{kind: :tenant, tenant_id: tid} = scope,
        limit \\ 200,
        before \\ nil
      ) do
    QPBX.Core.Scope.run(scope, fn ->
      Repo.all(from a in audit_query(limit, before), where: a.tenant_id == ^tid)
    end)
    |> outsiders_unnamed()
  end

  defp outsiders_unnamed(entries) do
    ids = for %{actor_type: "reseller_admin", reseller_id: id} when id != nil <- entries, do: id
    resellers = reseller_names(Enum.uniq(ids))

    Enum.map(entries, fn
      %{actor_type: "platform_admin"} = e -> %{e | actor_label: "Platform admin"}
      %{actor_type: "reseller_admin"} = e -> %{e | actor_label: resellers[e.reseller_id]}
      e -> e
    end)
  end

  @doc "Audit entries, newest first. Options: `limit`, `tenant_id`, `before: {inserted_at, id}`."
  def list_audit_logs(opts \\ []) do
    query = audit_query(Keyword.get(opts, :limit, 100), opts[:before])

    case Keyword.fetch(opts, :tenant_id) do
      {:ok, id} -> Repo.all(from a in query, where: a.tenant_id == ^id)
      :error -> Repo.all(query)
    end
  end

  # Keyset paging for the API: entries after `{inserted_at, id}`.
  @doc false
  def audit_query(limit, before) do
    q = from a in AuditLog, order_by: [desc: a.inserted_at, desc: a.id], limit: ^limit

    case before do
      {at, id} ->
        where(
          q,
          [a],
          fragment("(?, ?) < (?, ?)", a.inserted_at, a.id, ^at, type(^id, :binary_id))
        )

      nil ->
        q
    end
  end

  ## Scoped reads (row-level security in force for tenant scopes)

  alias QPBX.Core.Scope

  @doc "The scope a signed-in account acts in."
  defdelegate scope_for(account), to: Scope, as: :for_account

  @doc "The users of the scope's tenant (a platform scope must name the tenant)."
  # Explicit tenant filter and, on top, row-level security from the scope.
  def list_users(%Scope{kind: :tenant, tenant_id: id} = scope),
    do: Scope.run(scope, fn -> Accounts.list_users(%Tenant{id: id}) end)

  def list_users(%Scope{kind: :platform}, %Tenant{} = tenant), do: Accounts.list_users(tenant)

  @doc "The scope's own tenant."
  def my_tenant(%Scope{kind: :tenant, tenant_id: id} = scope),
    do: Scope.run(scope, fn -> Tenant |> Repo.get!(id) |> Repo.preload(:plan) end)

  @doc "The signed-in account's sessions, read in its scope."
  def list_my_sessions(%Scope{account: account} = scope),
    do: Scope.run(scope, fn -> QPBX.Core.Sessions.list(account) end)

  ## Telephony configuration (every write announces ConfigChanged after its commit)

  alias QPBX.Core.{Dids, Extensions, Numbering, Routes, Trunks}

  defdelegate list_extensions(scope), to: Extensions, as: :list
  defdelegate extension_counts(), to: Extensions, as: :counts
  defdelegate get_extension!(scope, id), to: Extensions, as: :get!
  defdelegate extension_names(scope, ids), to: Extensions, as: :names

  defdelegate change_extension(ext \\ %QPBX.Core.Extension{}, attrs \\ %{}),
    to: Extensions,
    as: :change

  defdelegate create_extension(scope, attrs, actor), to: Extensions, as: :create
  defdelegate update_extension(scope, ext, attrs, actor), to: Extensions, as: :update
  defdelegate delete_extension(scope, ext, actor), to: Extensions, as: :delete
  defdelegate change_device(attrs \\ %{}), to: Extensions
  defdelegate add_device(scope, ext, attrs, actor), to: Extensions
  defdelegate delete_device(scope, device_id, actor), to: Extensions
  defdelegate reset_device_password(scope, device_id, actor), to: Extensions
  defdelegate get_device(scope, device_id), to: Extensions
  defdelegate save_device_keys(scope, device_id, keys, actor), to: Extensions
  defdelegate set_device_kind(scope, device_id, kind, actor), to: Extensions

  # A device's UnifiedPush address (QPBX.Core.DevicePush, #28).
  defdelegate put_device_push(scope, device_id, text, actor), to: QPBX.Core.DevicePush, as: :put
  defdelegate device_push?(device), to: QPBX.Core.DevicePush, as: :set?
  defdelegate device_push_any?(tenant_id), to: QPBX.Core.DevicePush, as: :any?
  defdelegate device_push_targets(tenant_id, number), to: QPBX.Core.DevicePush, as: :targets
  defdelegate device_push_gone(device_id, actor), to: QPBX.Core.DevicePush, as: :gone

  @doc "The device fetching its config as `mac`, with what the config needs (`QPBX.Provisioning`)."
  defdelegate provisioning_device(mac), to: QPBX.Core.Provisioned, as: :for_mac

  @doc "The device fetched with its own password: its first-fetch window closes."
  defdelegate provisioning_confirmed(device), to: QPBX.Core.Provisioned, as: :confirmed

  @doc "A Unify phone's first exchange: the window closes; a device without a model takes `model`."
  defdelegate provisioning_confirmed(device, model), to: QPBX.Core.Provisioned, as: :confirmed

  @doc "Fetched without its password: the first-fetch window ends within minutes."
  defdelegate provisioning_fetched_open(device), to: QPBX.Core.Provisioned, as: :fetched_open

  @doc "Whether the device may still fetch its config without its password."
  defdelegate provisioning_first_fetch?(device), to: QPBX.Core.Provisioned, as: :first_fetch_open?

  defdelegate list_trunks(scope), to: Trunks, as: :list
  defdelegate trunk_choices(scope), to: Trunks, as: :choices
  defdelegate registration_trunks(), to: Trunks
  defdelegate trunk_address_taken?(hosts), to: Trunks, as: :address_taken?
  defdelegate get_trunk!(scope, id), to: Trunks, as: :get!

  defdelegate change_trunk(trunk \\ %QPBX.Core.Trunk{addresses: []}, attrs \\ %{}),
    to: Trunks,
    as: :change

  defdelegate create_trunk(scope, attrs, actor), to: Trunks, as: :create
  defdelegate update_trunk(scope, trunk, attrs, actor), to: Trunks, as: :update
  defdelegate delete_trunk(scope, trunk, actor), to: Trunks, as: :delete

  defdelegate list_dids(scope), to: Dids, as: :list
  defdelegate get_did!(scope, id), to: Dids, as: :get!
  defdelegate assign_reseller_did(reseller_scope, id, tenant_id, actor), to: Dids, as: :assign
  defdelegate change_did(did \\ %QPBX.Core.Did{}, attrs \\ %{}), to: Dids, as: :change
  defdelegate change_did_destination(did, attrs \\ %{}), to: Dids, as: :change_destination
  defdelegate create_did(scope, attrs, actor), to: Dids, as: :create
  defdelegate update_did(scope, did, attrs, actor), to: Dids, as: :update
  defdelegate delete_did(scope, did, actor), to: Dids, as: :delete
  defdelegate set_did_destination(scope, did, attrs, actor), to: Dids, as: :set_destination

  defdelegate list_routes(scope), to: Routes, as: :list
  defdelegate get_route!(scope, id), to: Routes, as: :get!

  defdelegate change_route(route \\ %QPBX.Core.OutboundRoute{}, attrs \\ %{}),
    to: Routes,
    as: :change

  defdelegate create_route(scope, attrs, actor), to: Routes, as: :create
  defdelegate update_route(scope, route, attrs, actor), to: Routes, as: :update
  defdelegate delete_route(scope, route, actor), to: Routes, as: :delete

  defdelegate number_rule(scope), to: Numbering, as: :rule
  @doc "Countries offered as a starting point: `QPBX.Core.Countries`."
  defdelegate number_format_of(country), to: QPBX.Core.Countries, as: :number_format
  defdelegate ring_tone(number_rule), to: QPBX.Core.Countries
  defdelegate change_number_rule(rule, attrs \\ %{}), to: Numbering, as: :change_rule
  defdelegate put_number_rule(scope, attrs, actor), to: Numbering, as: :put_rule
  defdelegate reset_number_rule(scope, actor), to: Numbering, as: :reset_rule

  defdelegate put_tenant_number_rule(scope, tenant_id, attrs, actor),
    to: Numbering,
    as: :put_tenant_rule

  defdelegate reset_tenant_number_rule(scope, tenant_id, actor),
    to: Numbering,
    as: :reset_tenant_rule

  ## Kinds of numbers (QPBX.Core.DestinationClasses)

  alias QPBX.Core.DestinationClasses
  defdelegate list_destination_classes(), to: DestinationClasses, as: :list
  defdelegate get_destination_class!(id), to: DestinationClasses, as: :get!

  defdelegate change_destination_class(class \\ %QPBX.Core.DestinationClass{}, attrs \\ %{}),
    to: DestinationClasses,
    as: :change

  defdelegate create_destination_class(scope, attrs, actor), to: DestinationClasses, as: :create

  defdelegate update_destination_class(scope, class, attrs, actor),
    to: DestinationClasses,
    as: :update

  defdelegate delete_destination_class(scope, class, actor), to: DestinationClasses, as: :delete

  defdelegate list_special_numbers(), to: Numbering, as: :list_special
  defdelegate change_special_numbers(attrs \\ %{}), to: Numbering, as: :change_special
  defdelegate put_special_numbers(scope, attrs, actor), to: Numbering, as: :put_special
  defdelegate delete_special_numbers(scope, id, actor), to: Numbering, as: :delete_special
  defdelegate list_number_classes(), to: Numbering, as: :list_classes
  defdelegate change_number_class(attrs \\ %{}), to: Numbering, as: :change_class
  defdelegate create_number_class(scope, attrs, actor), to: Numbering, as: :create_class
  defdelegate delete_number_class(scope, id, actor), to: Numbering, as: :delete_class
  defdelegate list_emergency_routes(), to: Numbering, as: :list_emergency
  defdelegate change_emergency_route(attrs \\ %{}), to: Numbering, as: :change_emergency
  defdelegate create_emergency_route(scope, attrs, actor), to: Numbering, as: :create_emergency
  defdelegate delete_emergency_route(scope, id, actor), to: Numbering, as: :delete_emergency
  defdelegate emergency_callers(), to: Numbering
  defdelegate emergency_coverage(), to: Numbering

  @doc "Whether an emergency call of a company in this country (calling code; nil: the platform's) has a route here."
  defdelegate emergency_route?(country_code), to: Numbering
  defdelegate emergency_numbers(tid), to: Numbering
  defdelegate emergency_clashes(), to: Numbering

  ## Call control snapshots (internal: QPBX.Telephony caches them)

  defdelegate telephony_tenant(tenant_id), to: QPBX.Core.TelephonySnapshot, as: :tenant
  defdelegate telephony_platform(), to: QPBX.Core.TelephonySnapshot, as: :platform
  defdelegate telephony_dids(), to: QPBX.Core.TelephonySnapshot, as: :dids

  defdelegate extension_addresses(tenant_id \\ nil),
    to: QPBX.Core.TelephonySnapshot

  @doc "The tenant user an extension belongs to (`users.extension_id`), or nil."
  def extension_user(ext_id) when is_binary(ext_id),
    do: Repo.one(from u in QPBX.Core.User, where: u.extension_id == ^ext_id)

  def extension_user(_), do: nil

  @doc "The id of the tenant with this SIP domain (default or its own), or nil."
  def tenant_id_for_domain(domain) when is_binary(domain),
    do:
      Repo.one(
        from t in Tenant,
          where: ^String.downcase(domain) in [t.sip_domain, t.custom_domain],
          select: t.id
      )

  def tenant_id_for_domain(_), do: nil

  @doc "The usage thresholds in force for a tenant: its own, else its plan's."
  def usage_thresholds(%Tenant{usage_thresholds: t}) when is_list(t), do: t
  def usage_thresholds(%Tenant{} = tenant), do: Repo.preload(tenant, :plan).plan.usage_thresholds

  @doc "`%{tenant_id, extension_id, number}` of the extension at a SIP domain and number, or nil."
  defdelegate extension_at(domain, number), to: QPBX.Core.TelephonySnapshot

  @doc "What a user typed (local formats allowed) as E.164, with the scope's number rule."
  def to_e164(scope, input), do: QPBX.Core.Numbers.to_e164(input, number_rule(scope))

  ## Tenant scope

  @doc """
  Runs `fun` in a transaction with `app.tenant_id` set, so row-level security hides every
  other tenant's rows even if a query forgets its tenant filter.
  """
  def with_tenant(tenant_id, fun) when is_binary(tenant_id) do
    Repo.transaction(fn ->
      Repo.query!("SELECT set_config('app.tenant_id', $1, true)", [Ecto.UUID.cast!(tenant_id)])

      case fun.() do
        # A failed write (e.g. a unique constraint) aborts the transaction: roll back, which
        # also discards the setting, and hand the error back.
        {:error, _} = error ->
          Repo.rollback(error)

        result ->
          # Clear it again: inside an outer transaction (tests) SET LOCAL would outlive this
          # call. On an exception the rollback discards the setting anyway.
          Repo.query!("SELECT set_config('app.tenant_id', '', true)")
          result
      end
    end)
  end

  defp save(op, changeset, action, actor) do
    Multi.new()
    |> then(&apply(Multi, op, [&1, :record, changeset]))
    |> Audit.add(actor, action, :record, changeset)
    |> Audit.commit(:record)
  end
end
