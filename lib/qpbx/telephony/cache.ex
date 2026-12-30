defmodule QPBX.Telephony.Cache do
  @moduledoc """
  The telephony configuration in memory (ETS) for call control: each tenant's snapshot, the
  platform's, and the DID index, loaded from Core on first use and dropped on any change
  (`ConfigChanged`, `SipCredentialsChanged`, `TenantsChanged`), so a change applies to the
  next call with no reload.

  A tenant's extensions and the DID index are kept as keyed entries, not in the values handed
  out: the snapshot's `extensions` and `dids/0` are handles that `extension/3`, `logins/1` and
  `did/3` read one entry at a time (a lookup copies only what it finds; a tenant with 20,000
  extensions is never copied whole). Both also take plain lists and maps, as tests build them.

  Every key carries a generation, taken before its load; a change starts the next one. What was
  read from the database before a change is thus never found after it, and a snapshot never
  outlives its entries.
  """
  use GenServer
  alias QPBX.Core
  alias QPBX.Events
  alias QPBX.Events.{ConfigChanged, SipCredentialsChanged, TenantsChanged}

  @table __MODULE__

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def tenant(nil), do: nil

  def tenant(tenant_id), do: tenant(tenant_id, generation())

  defp tenant(tid, gen), do: fetch(gen, {:tenant, tid}, fn -> load_tenant(tid, gen) end)

  def platform, do: fetch(generation(), :platform, fn -> Core.telephony_platform() end)
  def dids, do: dids(generation())

  defp dids(gen), do: fetch(gen, :dids, fn -> load_dids(gen) end)

  @doc """
  A tenant's extension (with its devices and their logins) `by` `:id`, `:number` or `:login`
  (a device's SIP user name), from a tenant snapshot; nil when there is none.
  """
  def extension(%{extensions: exts}, by, key) when is_list(exts),
    do: Enum.find(exts, &extension?(&1, by, key))

  def extension(%{extensions: {:cached, tid}}, by, key) do
    read(fn gen ->
      tenant(tid, gen)
      id = if by == :id, do: key, else: lookup(gen, {by, tid, key})
      lookup(gen, {:extension, tid, id})
    end)
  end

  def extension(_, _, _), do: nil

  @doc "Every device login (SIP user name) of a tenant snapshot's extensions."
  def logins(%{extensions: exts}) when is_list(exts),
    do: for(e <- exts, d <- e.devices, do: d.sip_credential.username)

  def logins(%{extensions: {:cached, tid}}) do
    read(fn gen ->
      tenant(tid, gen)
      :ets.select(@table, [{{{gen, {:login, tid, :"$1"}}, :_}, [], [:"$1"]}])
    end)
  end

  def logins(_), do: []

  @doc "The company's call settings (`QPBX.Core.CallSettings`), by its id or its snapshot."
  def settings(tenant_id) when is_binary(tenant_id), do: tenant_id |> tenant() |> settings()
  def settings(%{call_settings: settings}), do: settings
  def settings(_), do: %QPBX.Core.CallSettings{}

  @doc "A DID `by` `:number` (E.164) or `:id`, from `dids/0` (or a map of number to DID)."
  def did(dids, :number, number) when is_map(dids), do: dids[number]

  def did(dids, :id, id) when is_map(dids),
    do: Enum.find_value(dids, fn {_, d} -> d.id == id && d end)

  def did(:cached, by, key) do
    read(fn gen ->
      dids(gen)
      number = if by == :number, do: key, else: lookup(gen, {:did_id, key})
      lookup(gen, {:did, number})
    end)
  end

  # A change while reading may have dropped what was looked for: read again, in its generation.
  defp read(fun) do
    gen = generation()
    result = fun.(gen)
    if generation() == gen, do: result, else: read(fun)
  end

  defp generation, do: :ets.lookup_element(@table, :generation, 2)

  defp extension?(e, :id, id), do: e.id == id
  defp extension?(e, :number, number), do: e.number == number

  defp extension?(e, :login, user),
    do: Enum.any?(e.devices, &(&1.sip_credential.username == user))

  defp lookup(gen, key) do
    case :ets.lookup(@table, {gen, key}) do
      [{_, value}] -> value
      [] -> nil
    end
  end

  # The extensions go in as entries before the snapshot that points at them.
  defp load_tenant(tid, gen) do
    case Core.telephony_tenant(tid) do
      %{extensions: exts} = t ->
        :ets.insert(
          @table,
          for(e <- exts, {k, v} <- extension_entries(tid, e), do: {{gen, k}, v})
        )

        %{t | extensions: {:cached, tid}}

      nil ->
        nil
    end
  end

  defp extension_entries(tid, e) do
    [{{:extension, tid, e.id}, e}, {{:number, tid, e.number}, e.id}] ++
      for d <- e.devices, do: {{:login, tid, d.sip_credential.username}, e.id}
  end

  defp load_dids(gen) do
    entries =
      for {n, d} <- Core.telephony_dids(),
          {k, v} <- [{{:did, n}, d}, {{:did_id, d.id}, n}],
          do: {{gen, k}, v}

    :ets.insert(@table, entries)
    :cached
  end

  @doc "Drops every cached copy (the next call reloads); ring groups' turns stay."
  def clear do
    gen = :ets.update_counter(@table, :generation, 1)
    older = [{:is_integer, :"$1"}, {:<, :"$1", gen}]
    :ets.select_delete(@table, [{{{:"$1", :_}, :_}, older, [true]}])
  end

  @doc "A ring group's next turn (0, 1, 2...), for round robin; kept across `clear/0`."
  def next_turn(group_id),
    do: :ets.update_counter(@table, {:turn, group_id}, 1, {{:turn, group_id}, -1})

  @doc """
  This cell's share of a reseller's calls at once (nil: the whole limit): what `put_call_shares/1` said last, before it
  what the snapshot's `reseller` was loaded with.
  """
  def call_share(%{id: id, share: loaded}) do
    case :ets.lookup(@table, {:call_share, id}) do
      [{_, share}] -> share
      [] -> loaded
    end
  end

  @doc "Shares by reseller id, for the next call; kept across `clear/0`."
  def put_call_shares(shares) do
    :ets.insert(@table, for({id, share} <- shares, do: {{:call_share, id}, share}))
    :ok
  end

  @doc "Notes that a reseller's calls at once were full for a call; kept across `clear/0`."
  def reseller_refused(id), do: :ets.insert(@table, {{:reseller_refused, id}, true})
  def reseller_refused?(id), do: :ets.member(@table, {:reseller_refused, id})

  def clear_reseller_refused(ids),
    do: Enum.each(ids, &:ets.delete(@table, {:reseller_refused, &1}))

  defp fetch(gen, key, load) do
    case :ets.lookup(@table, {gen, key}) do
      [{_, value}] ->
        value

      [] ->
        value = load.()
        :ets.insert(@table, {{gen, key}, value})
        value
    end
  end

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    :ets.insert(@table, {:generation, 0})
    for e <- [ConfigChanged, SipCredentialsChanged, TenantsChanged], do: Events.subscribe(e)
    {:ok, nil}
  end

  # Configuration changes are rare; dropping everything keeps this simple and always right.
  @impl true
  def handle_info({:event, _}, s) do
    clear()
    {:noreply, s}
  end
end
