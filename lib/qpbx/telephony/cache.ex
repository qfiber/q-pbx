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
  """
  use GenServer
  alias QPBX.Core
  alias QPBX.Events
  alias QPBX.Events.{ConfigChanged, SipCredentialsChanged, TenantsChanged}

  @table __MODULE__

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def tenant(nil), do: nil

  def tenant(tenant_id), do: fetch({:tenant, tenant_id}, fn -> load_tenant(tenant_id) end)

  def platform, do: fetch(:platform, &Core.telephony_platform/0)
  def dids, do: fetch(:dids, &load_dids/0)

  @doc """
  A tenant's extension (with its devices and their logins) `by` `:id`, `:number` or `:login`
  (a device's SIP user name), from a tenant snapshot; nil when there is none.
  """
  def extension(%{extensions: exts}, by, key) when is_list(exts),
    do: Enum.find(exts, &extension?(&1, by, key))

  def extension(%{extensions: {:cached, tid}}, by, key) do
    # Dropped by a change since the snapshot was taken: loaded again.
    unless :ets.member(@table, {:tenant, tid}), do: tenant(tid)

    with id when not is_nil(id) <- if(by == :id, do: key, else: lookup({by, tid, key})),
         do: lookup({:extension, tid, id})
  end

  def extension(_, _, _), do: nil

  @doc "Every device login (SIP user name) of a tenant snapshot's extensions."
  def logins(%{extensions: exts}) when is_list(exts),
    do: for(e <- exts, d <- e.devices, do: d.sip_credential.username)

  def logins(%{extensions: {:cached, tid}}) do
    unless :ets.member(@table, {:tenant, tid}), do: tenant(tid)
    :ets.select(@table, [{{{:login, tid, :"$1"}, :_}, [], [:"$1"]}])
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
    unless :ets.member(@table, :dids), do: dids()

    with number when not is_nil(number) <-
           if(by == :number, do: key, else: lookup({:did_id, key})),
         do: lookup({:did, number})
  end

  defp extension?(e, :id, id), do: e.id == id
  defp extension?(e, :number, number), do: e.number == number

  defp extension?(e, :login, user),
    do: Enum.any?(e.devices, &(&1.sip_credential.username == user))

  defp lookup(key) do
    case :ets.lookup(@table, key) do
      [{_, value}] -> value
      [] -> nil
    end
  end

  # The extensions go in as entries before the snapshot that points at them.
  defp load_tenant(tid) do
    case Core.telephony_tenant(tid) do
      %{extensions: exts} = t ->
        :ets.insert(@table, Enum.flat_map(exts, &extension_entries(tid, &1)))
        %{t | extensions: {:cached, tid}}

      nil ->
        nil
    end
  end

  defp extension_entries(tid, e) do
    [{{:extension, tid, e.id}, e}, {{:number, tid, e.number}, e.id}] ++
      for d <- e.devices, do: {{:login, tid, d.sip_credential.username}, e.id}
  end

  defp load_dids do
    entries =
      for {n, d} <- Core.telephony_dids(), e <- [{{:did, n}, d}, {{:did_id, d.id}, n}], do: e

    :ets.insert(@table, entries)
    :cached
  end

  @doc "Drops every cached copy (the next call reloads); ring groups' turns stay."
  def clear, do: :ets.select_delete(@table, [{{{:turn, :_}, :_}, [], [false]}, {:_, [], [true]}])

  @doc "A ring group's next turn (0, 1, 2...), for round robin; kept across `clear/0`."
  def next_turn(group_id),
    do: :ets.update_counter(@table, {:turn, group_id}, 1, {{:turn, group_id}, -1})

  defp fetch(key, load) do
    case :ets.lookup(@table, key) do
      [{^key, value}] ->
        value

      [] ->
        value = load.()
        :ets.insert(@table, {key, value})
        value
    end
  end

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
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
