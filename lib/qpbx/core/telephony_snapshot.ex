defmodule QPBX.Core.TelephonySnapshot do
  @moduledoc """
  Read-only views of the telephony configuration for call control (`QPBX.Telephony`), which
  caches them in memory and drops them on `ConfigChanged`. Internal: not for tenant-facing
  code (tenant data is still read under the tenant's row-level security).
  """
  import Ecto.Query

  alias QPBX.Core.{
    Did,
    EmergencyRoute,
    Extension,
    Holiday,
    Ivr,
    NumberClass,
    OutboundRoute,
    RingGroup,
    Scope,
    Tenant,
    TimeCondition,
    Trunk
  }

  alias QPBX.Repo

  @doc "Everything call control needs about one tenant, or nil if it does not exist."
  def tenant(tenant_id) do
    case Repo.get(Tenant, tenant_id) do
      nil ->
        nil

      tenant ->
        scope = %Scope{kind: :tenant, tenant_id: tenant_id}

        # Outside the tenant's scope, where the platform's rule cannot be seen.
        rule = QPBX.Core.number_rule(scope)

        Scope.run(scope, fn ->
          %{
            tenant: Repo.preload(tenant, :plan),
            suspended: QPBX.Core.Suspension.suspended?(tenant),
            limits: QPBX.Core.effective_limits(tenant),
            reseller: QPBX.Core.Resellers.call_limit(tenant),
            rule: rule,
            dial_rules: QPBX.Core.DialRules.of(tenant_id, rule),
            inbound_rules: QPBX.Core.InboundRules.of(tenant_id, rule),
            extensions:
              Repo.all(
                from e in Extension,
                  where: e.tenant_id == ^tenant_id,
                  preload: [devices: :sip_credential]
              ),
            routes:
              Repo.all(
                from r in OutboundRoute,
                  where: r.tenant_id == ^tenant_id,
                  order_by: [r.position, r.name],
                  preload: :route_trunks
              )
              |> Enum.map(&%{&1 | trunk_ids: Enum.map(&1.route_trunks, fn rt -> rt.trunk_id end)}),
            dids: Repo.all(from d in Did, where: d.tenant_id == ^tenant_id),
            ring_groups: Repo.all(from g in RingGroup, where: g.tenant_id == ^tenant_id),
            conferences:
              Repo.all(from c in QPBX.Core.Conference, where: c.tenant_id == ^tenant_id),
            queues: Repo.all(from q in QPBX.Core.Queue, where: q.tenant_id == ^tenant_id),
            paging_groups:
              Repo.all(from g in QPBX.Core.PagingGroup, where: g.tenant_id == ^tenant_id),
            agents_out: QPBX.Core.Agents.unavailable(tenant_id),
            time_conditions: Repo.all(from c in TimeCondition, where: c.tenant_id == ^tenant_id),
            holidays: Repo.all(from h in Holiday, where: h.tenant_id == ^tenant_id),
            ivrs: Repo.all(from i in Ivr, where: i.tenant_id == ^tenant_id),
            announcements:
              Repo.all(from a in QPBX.Core.Announcement, where: a.tenant_id == ^tenant_id),
            voice_agents:
              Repo.all(from a in QPBX.Core.VoiceAgent, where: a.tenant_id == ^tenant_id),
            # The phonebook: callers' names by number, speed dials to main numbers.
            contacts: QPBX.Core.Contacts.of(tenant_id),
            fax_boxes: Repo.all(from b in QPBX.Core.FaxBox, where: b.tenant_id == ^tenant_id),
            feature_codes: QPBX.Core.FeatureCodes.codes_of(tenant_id),
            parking: QPBX.Core.Parking.of(tenant_id),
            call_settings: QPBX.Core.CallSettings.of(tenant_id),
            recording: QPBX.Core.RecordingPolicies.of(tenant_id)
          }
        end)
    end
  end

  @doc "Platform data: every trunk by id, emergency routes, destination class prefixes."
  def platform do
    kinds = QPBX.Core.DestinationClasses.list()

    %{
      # With their addresses: an IPv6 carrier is called through FreeSWITCH's IPv6 profile.
      trunks: Map.new(Repo.all(from(t in Trunk, preload: :addresses)), &{&1.id, &1}),
      emergency: Repo.all(from e in EmergencyRoute, where: e.enabled),
      classes: Repo.all(from c in NumberClass, select: {c.prefix, c.class}),
      # Cheap to costly; the class of numbers matching no prefix, at home and abroad.
      class_order: Enum.map(kinds, & &1.key),
      risky_classes: for(%{risky: true, key: k} <- kinds, do: k),
      home_class: Enum.find_value(kinds, &(&1.home && &1.key)),
      abroad_class: Enum.find_value(kinds, &(&1.abroad && &1.key)),
      default_rule: QPBX.Core.Numbering.platform_rule(),
      record_emergency_calls: QPBX.Core.platform_settings().record_emergency_calls
    }
  end

  @doc "The extension a device login belongs to, by its SIP domain and extension number."
  def extension_at(domain, number) do
    Repo.one(
      from e in Extension,
        join: t in Tenant,
        on: t.id == e.tenant_id,
        where: t.sip_domain == ^domain and e.number == ^number,
        select: %{tenant_id: e.tenant_id, extension_id: e.id, number: e.number}
    )
  end

  @doc "Every extension as `{id, number, sip_domain}`, optionally of one tenant (voicemail lights)."
  def extension_addresses(tenant_id \\ nil) do
    query =
      from e in Extension,
        join: t in Tenant,
        on: t.id == e.tenant_id,
        select: {e.id, e.number, t.sip_domain}

    query = if tenant_id, do: where(query, [e], e.tenant_id == ^tenant_id), else: query
    Repo.all(query)
  end

  @doc "Every DID by number (E.164), for incoming calls from carriers."
  def dids, do: Map.new(Repo.all(from(d in Did)), &{&1.number, &1})
end
