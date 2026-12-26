defmodule QPBX.Telephony.Recordings.Space do
  @moduledoc """
  The room a company's recordings take in its plan's `recording_storage_gb`. Over it, the oldest
  go first, but never one younger than the days the company keeps them at least
  (`QPBX.Core.RecordingRetention`): then new ones are still stored, over the plan, and its admins
  and the platform are told (`RecordingStorageChecked`), as they are when it is nearly full.
  """
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Events, Repo, Storage}
  alias QPBX.Events.RecordingStorageChecked
  alias QPBX.Telephony.Recording

  @gb 1_000_000_000

  @doc """
  `%{used_bytes, limit_bytes, left_bytes, kept_bytes, over_bytes}`: `kept_bytes` is what must still
  be kept, `over_bytes` how much of that does not fit the plan. No limit: `limit_bytes` and
  `left_bytes` nil.
  """
  def of(%{id: tid} = tenant) do
    from = kept_from(tenant)

    {:ok, {used, kept}} =
      Core.with_tenant(tid, fn ->
        Repo.one(
          from r in Recording,
            where: r.tenant_id == ^tid,
            select: {
              type(coalesce(sum(r.size), 0), :integer),
              type(coalesce(filter(sum(r.size), r.started_at > ^from), 0), :integer)
            }
        )
      end)

    gb = Core.effective_limits(tenant)[:recording_storage_gb]
    limit = gb && gb * @gb

    %{
      used_bytes: used,
      limit_bytes: limit,
      left_bytes: limit && max(limit - used, 0),
      kept_bytes: kept,
      over_bytes: if(limit, do: max(kept - limit, 0), else: 0)
    }
  end

  # Recordings started after this must be kept.
  defp kept_from(tenant),
    do:
      DateTime.utc_now()
      |> DateTime.add(-(tenant.recording_min_days || 0) * 86_400)
      |> DateTime.truncate(:second)

  @doc "When a recording may be removed, while it must still be kept; else nil."
  def kept_until(_recording, nil), do: nil

  def kept_until(%Recording{started_at: at}, min_days) do
    until = DateTime.add(at, min_days * 86_400)
    if DateTime.after?(until, DateTime.utc_now()), do: until
  end

  @doc "After a recording was stored: the oldest go when over the plan's storage."
  def make_room(tid) do
    tenant = Core.get_tenant!(tid)
    %{used_bytes: used, limit_bytes: limit} = of(tenant)
    if limit && used > limit, do: trim(tenant, limit)
    tell(tenant)
  end

  defp trim(%{id: tid} = tenant, limit) do
    # Each with the size of itself and all newer ones, in one query: two calls ending at once
    # choose the same recordings, never one too many.
    ranked =
      from r in Recording,
        where: r.tenant_id == ^tid,
        select: %{
          id: r.id,
          file_key: r.file_key,
          started_at: r.started_at,
          bytes: over(sum(r.size), order_by: [desc: r.started_at, desc: r.id])
        }

    # The rows go in one transaction; their files after (a file left behind is only space).
    {:ok, keys} =
      Core.with_tenant(tid, fn ->
        gone =
          Repo.all(
            from r in subquery(ranked),
              where: r.bytes > ^limit and r.started_at <= ^kept_from(tenant),
              select: {r.id, r.file_key}
          )

        Repo.delete_all(from r in Recording, where: r.id in ^Enum.map(gone, &elem(&1, 0)))
        Enum.map(gone, &elem(&1, 1))
      end)

    Enum.each(keys, &Storage.delete/1)

    if keys != [],
      do:
        Logger.info("recordings: tenant #{tid} over its storage, #{length(keys)} oldest removed")
  end

  @doc "Announces how full the storage is (after a change, and nightly)."
  def tell(tenant) do
    space = of(tenant)

    percent = Core.platform_limits().recording_storage_percent

    Events.publish(%RecordingStorageChecked{
      tenant_id: tenant.id,
      tenant_name: tenant.name,
      near: level(space.used_bytes, space.limit_bytes, percent),
      full: if(space.over_bytes > 0, do: "yes", else: under(space)),
      used_bytes: space.used_bytes,
      over_bytes: space.over_bytes,
      limit_bytes: space.limit_bytes,
      min_days: tenant.recording_min_days,
      at: DateTime.utc_now()
    })
  end

  defp under(space) do
    if level(space.kept_bytes, space.limit_bytes, 100) == "no", do: "no", else: "almost"
  end

  # "almost": up to 5 points under, so an alert at the edge is not raised and resolved all day.
  defp level(bytes, limit, _percent) when limit == nil or bytes == 0, do: "no"

  defp level(bytes, limit, percent) do
    cond do
      bytes * 100 >= limit * percent -> "yes"
      bytes * 100 >= limit * (percent - 5) -> "almost"
      true -> "no"
    end
  end
end
