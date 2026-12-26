defmodule QPBX.Telephony.Recordings do
  @moduledoc """
  Call recordings: stored encrypted (`QPBX.Storage`, area `recordings`) when a recorded call
  ends, linked to its call by `call_id`, announced with `RecordingReady` (`recording.ready`).
  Kept within the plan's `recording_storage_gb` (`QPBX.Telephony.Recordings.Space`), and for the
  tenant's retention days (`QPBX.Core.RecordingRetention`), pruned daily (`prune/0`); one
  younger than the days they are kept at least is never removed, also not by hand. Tenant
  admins see every recording of the tenant; a user sees those of calls their extension was on.
  Lists take filters (`list/2`).
  """
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Events, Repo, Storage}
  alias QPBX.Core.Scope
  alias QPBX.Events.RecordingReady
  alias QPBX.Telephony.Recording
  alias QPBX.Telephony.Recordings.{Filters, Mp3, Space}

  @doc """
  Stores a finished recording (`path`, a plain file in the temporary folder, removed here).
  `info`: tenant_id, call_id, direction, from, to, extension_ids, started_at, format.
  """
  # sobelow_skip ["Traversal.FileModule"]
  # The path is ours: the temporary folder and a fresh UUID (`QPBX.Telephony.Call`).
  def store(path, info) do
    with {:ok, audio} <- File.read(path),
         true <- byte_size(audio) > 1024 || {:error, :empty} do
      {:ok, key} = Storage.put("recordings", audio)

      seconds =
        Mp3.seconds(audio) || max(DateTime.diff(DateTime.utc_now(), info.started_at), 0)

      {:ok, rec} =
        Core.with_tenant(info.tenant_id, fn ->
          Repo.insert!(%Recording{
            tenant_id: info.tenant_id,
            call_id: info.call_id,
            file_key: key,
            format: info.format,
            size: byte_size(audio),
            duration: seconds,
            direction: info.direction,
            from: info.from,
            to: info.to,
            extension_ids: info.extension_ids,
            started_at: DateTime.truncate(info.started_at, :second)
          })
        end)

      Events.publish(%RecordingReady{
        tenant_id: rec.tenant_id,
        recording_id: rec.id,
        call_id: rec.call_id,
        from: rec.from,
        to: rec.to,
        duration: rec.duration,
        at: rec.inserted_at
      })

      Space.make_room(rec.tenant_id)
      {:ok, rec}
    end
  after
    File.rm(path)
  end

  @max 1000

  @doc """
  Newest first, at most #{@max}; a tenant user sees the calls of their own extension only.
  Filters (string keys, empty ones ignored): `after` and `before` (dates, `YYYY-MM-DD`, in the
  tenant's time zone, both days included), `number` (part of the caller's or the called number,
  also as the tenant dials it), `extension` (an extension's number: calls it was on),
  `direction` (`inbound`, `outbound`, `internal`). `{:error, message}` for a filter that does
  not fit.
  """
  def list(%Scope{kind: :tenant, tenant_id: tid} = scope, filters \\ %{}) do
    with {:ok, query} <- Filters.apply(Recording, scope, filters) do
      Scope.run(scope, fn ->
        query
        |> where([r], r.tenant_id == ^tid)
        |> mine(scope)
        |> order_by([r], desc: r.started_at)
        |> limit(@max)
        |> Repo.all()
      end)
    end
  end

  def get(%Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    Scope.run(scope, fn ->
      Recording |> where([r], r.id == ^id and r.tenant_id == ^tid) |> mine(scope) |> Repo.one()
    end)
  end

  @doc "`call_id => recording id` for the calls given that have one (call records link them)."
  def for_calls(%Scope{kind: :tenant, tenant_id: tid} = scope, call_ids) do
    Scope.run(scope, fn ->
      Recording
      |> where([r], r.tenant_id == ^tid and r.call_id in ^call_ids)
      |> mine(scope)
      |> select([r], {r.call_id, r.id})
      |> Repo.all()
      |> Map.new()
    end)
  end

  @doc "The audio: `{:ok, bytes, format}`."
  def audio(scope, id) do
    with %Recording{} = r <- get(scope, id) || {:error, :not_found},
         {:ok, bytes} <- Storage.get(r.file_key),
         do: {:ok, bytes, r.format}
  end

  @doc "How much of its storage the company's recordings take: `Space.of/1`."
  def space(%Scope{kind: :tenant, tenant_id: tid}), do: Space.of(Core.get_tenant!(tid))

  @doc """
  Removes a recording and its file (tenant admins); `{:error, :must_be_kept}` while it is
  younger than the days recordings are kept at least.
  """
  def delete(%Scope{kind: :tenant} = scope, id, actor) do
    with %Recording{} = r <- get(scope, id) || {:error, :not_found},
         tenant = Core.get_tenant!(r.tenant_id),
         nil <- Space.kept_until(r, tenant.recording_min_days),
         {:ok, _} <- Scope.run(scope, fn -> remove(r, actor) end) do
      Storage.delete(r.file_key)
      Space.tell(tenant)
      {:ok, r}
    else
      %DateTime{} -> {:error, :must_be_kept}
      error -> error
    end
  end

  defp remove(r, actor) do
    Repo.transaction(fn ->
      Repo.delete!(r)
      Core.audit(actor, "recording.delete", r, %{call_id: r.call_id})
    end)
  end

  # Users see recordings of calls their extension was on; admins and API keys see all.
  defp mine(query, %Scope{account: %QPBX.Core.User{} = user}) do
    user = Repo.preload(user, :user_role)

    cond do
      QPBX.Core.User.role(user) == "tenant_admin" -> query
      is_binary(user.extension_id) -> where(query, [r], ^user.extension_id in r.extension_ids)
      true -> where(query, false)
    end
  end

  defp mine(query, _scope), do: query

  @doc """
  Daily: each tenant's recordings older than its retention days go, files included; then how
  full its storage is, announced.
  """
  def prune do
    # Each read again at its turn: its days may have changed since the first.
    for %{id: id} <- Core.list_tenants(), t = Core.get_tenant(id), reduce: 0 do
      n ->
        gone = expire(t, Core.recording_retention_days(t))
        Space.tell(t)
        n + gone
    end
  end

  defp expire(_tenant, nil), do: 0

  defp expire(t, days) do
    cutoff = DateTime.add(DateTime.utc_now(), -days * 86_400)

    # The rows go in one transaction; their files after (a file left behind is only space).
    {:ok, gone} =
      Core.with_tenant(t.id, fn ->
        q = from r in Recording, where: r.tenant_id == ^t.id and r.started_at < ^cutoff
        {_, keys} = Repo.delete_all(select(q, [r], r.file_key))
        keys
      end)

    Enum.each(gone, &Storage.delete/1)

    if gone != [],
      do: Logger.info("recordings: tenant #{t.id}, #{length(gone)} past #{days} days removed")

    length(gone)
  end
end
