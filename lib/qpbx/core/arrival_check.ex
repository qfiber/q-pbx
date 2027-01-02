defmodule QPBX.Core.ArrivalCheck do
  @moduledoc """
  A company that another cell handed over (`QPBX.Moves`), its rows just written here: its addresses and its own trunks reach beyond it, so
  they must be as the forms here would take them. So must every text that call control puts into a command: the media servers are all companies'.
  In the transaction that wrote it.
  """
  import Ecto.Query
  alias QPBX.Core.{Addresses, Reseller, Tenant, Trunk, Trunks, VoiceAgent}
  alias QPBX.Repo

  @trunk ~w(name auth_mode username auth_username domain password codecs fax_mode ecm max_channels
            caller_id_mode default_caller_id enabled emergency_location from_account srtp own_address)a
  @address ~w(host port transport priority weight)a

  @agent ~w(name sip_user host port transport srtp username password answer_seconds)a

  # What may be dialled, or shown as a caller's number.
  @number "[+]?[0-9*#]{0,40}"
  @format "[a-z0-9]{1,8}"
  # Not names, which call control cleans itself (`Router.Helpers.fs_text/1`), nor trunks and AI voice
  # agents, looked at whole.
  @texts [
    {"voice_agents", ~w(fallback_number), @number},
    {"sip_credentials", ~w(username), "[A-Za-z0-9._-]{1,64}"},
    {"extensions", ~w(number external_caller_id forward_always forward_busy forward_no_answer),
     @number},
    {"dids", ~w(number destination_number), @number},
    {"feature_codes", ~w(code), @number},
    {"parking_lots", ~w(number), @number},
    {"conferences", ~w(number), @number},
    {"paging_groups", ~w(number), @number},
    {"ring_groups", ~w(number no_answer_number), @number},
    {"queues", ~w(number overflow_number callback_key), @number},
    {"queue_calls", ~w(callback_number callback_from), @number},
    {"announcements", ~w(next_number), @number},
    {"inbound_rules", ~w(destination_number), @number},
    {"ivrs", ~w(timeout_number invalid_number), @number},
    {"time_conditions", ~w(open_number closed_number), @number},
    {"outbound_routes", ~w(add_prefix), @number},
    {"number_rules", ~w(country_code national_prefix area_code), @number},
    {"call_settings", ~w(outside_prefix), @number},
    {"emergency_callbacks", ~w(number), @number},
    {"locations", ~w(callback_number), @number},
    {"reach_calls", ~w(number from_number), @number},
    {"reach_settings", ~w(from_number test_number), @number},
    {"prompts", ~w(format), @format},
    {"greetings", ~w(format), @format},
    {"voicemails", ~w(format), @format},
    {"recordings", ~w(format), @format}
  ]
  @lists [
    {"extensions", "follow_me_numbers", "unnest(follow_me_numbers)"},
    {"number_rules", "international_prefixes", "unnest(international_prefixes)"},
    {"ring_groups", "members", "jsonb_path_query(members, '$.**.number')"},
    {"ivrs", "options", "jsonb_path_query(options, '$.**.number')"}
  ]

  @doc "`{:error, text}`: what of it is not."
  @spec run(String.t()) :: :ok | {:error, String.t()}
  def run(id) do
    tenant = Repo.get!(Tenant, id)
    trunks = Repo.all(from t in Trunk, where: t.tenant_id == ^id, preload: :addresses)

    cond do
      not address?(tenant) -> {:error, "tenants.sip_domain"}
      not own_domain?(tenant) -> {:error, "tenants.custom_domain"}
      not Enum.all?(trunks, &trunk?/1) -> {:error, "trunks"}
      Enum.any?(trunks, &taken?/1) -> {:error, "trunk_addresses.host"}
      not spoken?(tenant) -> {:error, "tenants.timezone"}
      not Enum.all?(agents(id), &agent?/1) -> {:error, "voice_agents"}
      true -> texts(id)
    end
  end

  defp spoken?(%{timezone: zone, locale: locale, voice_language: voice}),
    do:
      Tenant.validate_timezone(:timezone, zone) == [] and locale in QPBX.Core.locales() and
        (voice == nil or voice in QPBX.Core.voice_languages())

  defp agents(id), do: Repo.all(from a in VoiceAgent, where: a.tenant_id == ^id)

  defp agent?(agent),
    do:
      %VoiceAgent{tenant_id: agent.tenant_id}
      |> VoiceAgent.changeset(Map.take(agent, @agent))
      |> ok?()

  @doc "Only the texts that reach a command: also for records that come later."
  @spec texts(String.t()) :: :ok | {:error, String.t()}
  def texts(id), do: if(what = unfit(id), do: {:error, what}, else: :ok)

  # The names are the lists above.
  # sobelow_skip ["SQL.Query"]
  defp unfit(id) do
    texts =
      for {table, columns, like} <- @texts, c <- columns, do: {table, c, ~s|"#{c}" !~ $2|, like}

    lists =
      for {table, c, each} <- @lists,
          do:
            {table, c, ~s|EXISTS (SELECT FROM #{each} x WHERE to_jsonb(x) #>> '{}' !~ $2)|,
             @number}

    Enum.find_value(texts ++ lists, fn {table, column, bad, like} ->
      sql = ~s|SELECT 1 FROM "#{table}" WHERE tenant_id = $1 AND #{bad} LIMIT 1|

      if Repo.query!(sql, [Ecto.UUID.dump!(id), "^(#{like})$"]).rows != [],
        do: "#{table}.#{column}"
    end)
  end

  defp address?(%{slug: slug, sip_domain: domain} = tenant) do
    %Tenant{} |> Ecto.Changeset.change(slug: slug) |> Tenant.validate_slug(Reseller) |> ok?() and
      String.starts_with?(domain, slug <> ".") and Addresses.free_for?(domain, tenant.id)
  end

  defp own_domain?(%{custom_domain: nil}), do: true

  defp own_domain?(%{custom_domain: domain, id: id}),
    do:
      Addresses.free_for?(domain, id) and
        not String.ends_with?(domain, "." <> QPBX.Core.sip_base_domain())

  defp trunk?(%{addresses: addresses} = trunk) do
    attrs =
      trunk
      |> Map.take(@trunk)
      |> Map.put(:addresses, Enum.map(addresses, &Map.take(&1, @address)))

    %Trunk{tenant_id: trunk.tenant_id, addresses: []} |> Trunk.changeset(attrs) |> ok?()
  end

  defp taken?(%{auth_mode: "ip", id: id, addresses: addresses}),
    do: Trunks.address_taken?(Enum.map(addresses, & &1.host), id)

  defp taken?(_), do: false

  defp ok?(changeset), do: changeset.valid?
end
