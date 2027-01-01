defmodule QPBX.Fax do
  @moduledoc """
  Public API of the fax area: faxes fax boxes receive (`QPBX.Core.FaxBox` is the destination;
  this area keeps the faxes, the jobs and the document conversion). See
  `lib/qpbx/fax/README.md`.
  """
  use Boundary,
    deps: [QPBX.Core, QPBX.Repo, QPBX.Events, QPBX.Storage, QPBX.Notify, QPBX.Firewall],
    exports: [Record, MailDoor, MailGuard.Settings]

  import Ecto.Query
  alias QPBX.Core.Scope
  alias QPBX.Fax.{ReceiveJob, Record}
  alias QPBX.Repo

  @doc """
  Call control: a fax call to a fax box ended. `fax`: tenant_id, box_id, path (the TIFF
  FreeSWITCH wrote, or nil), caller, number (the fax box's number dialled), call_id, duration
  (seconds) and FreeSWITCH's `fax_*` variables (`vars`). The work happens in a job.
  """
  def received(%{tenant_id: _, box_id: _} = fax) do
    fax |> Map.put(:fax_id, Ecto.UUID.generate()) |> ReceiveJob.new() |> Oban.insert()
  end

  @doc "Every stored file of a tenant's faxes (documents and the originals sent), for its removal."
  def tenant_file_keys(tenant_id) do
    Scope.run(%Scope{kind: :tenant, tenant_id: tenant_id}, fn ->
      Repo.all(
        from f in Record,
          where: f.tenant_id == ^tenant_id,
          select: [f.storage_key, f.original_key]
      )
    end)
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
  end

  ## Sending (QPBX.Fax.Sending; call control places the call)

  defdelegate submit(scope, attrs, actor, opts \\ []), to: QPBX.Fax.Sending
  defdelegate prepare(fax_id), to: QPBX.Fax.Sending
  defdelegate outcome(fax_id, result), to: QPBX.Fax.Sending

  @doc "How many of these faxes are the company's; and the ids of those it still has to send."
  defdelegate count_of(tenant_id, ids), to: QPBX.Fax.Sending
  defdelegate waiting(tenant_id), to: QPBX.Fax.Sending
  defdelegate document_kind(bytes), to: QPBX.Fax.Sending, as: :kind

  @doc "The domain an organization's faxes are mailed to (`<number>@...`), or nil: not on this server."
  defdelegate mail_domain(tenant), to: QPBX.Fax.ByMail, as: :domain

  @doc "The platform's limits against abuse of faxes by email (`QPBX.Fax.MailGuard`)."
  defdelegate mail_settings(), to: QPBX.Fax.MailGuard, as: :settings

  defdelegate change_mail_settings(settings, attrs \\ %{}),
    to: QPBX.Fax.MailGuard,
    as: :change_settings

  defdelegate update_mail_settings(attrs, actor), to: QPBX.Fax.MailGuard, as: :update_settings

  @doc """
  The faxes a viewer may see, newest first: `:tenant` (an API key) and an admin every one, a
  user those of the boxes that name them. `filters`: `box` (a fax box id), `status`, `after`
  and `before` (`DateTime`s: received or queued from `after`, before `before`).
  """
  def list(%Scope{} = scope, viewer, filters \\ %{}, opts \\ []) do
    q = visible(scope, viewer)

    Scope.run(scope, fn ->
      q
      |> order_by([f], desc: f.received_at, desc: f.id)
      |> filter(filters)
      |> limit(^Keyword.get(opts, :limit, 50))
      |> offset(^Keyword.get(opts, :offset, 0))
      |> Repo.all()
    end)
  end

  # The faxes `viewer` may see (see list/4), as a query.
  defp visible(%Scope{kind: :tenant, tenant_id: tid} = scope, viewer) do
    admin = viewer == :tenant or QPBX.Core.User.role(viewer) == "tenant_admin"

    boxes =
      if admin,
        do: Enum.map(QPBX.Core.list_fax_boxes(scope), & &1.id),
        else: Enum.map(QPBX.Core.visible_fax_boxes(scope, viewer), & &1.id)

    from(f in Record, where: f.tenant_id == ^tid) |> seen_by(boxes, admin)
  end

  defp seen_by(q, boxes, true), do: where(q, [f], f.fax_box_id in ^boxes or is_nil(f.fax_box_id))
  defp seen_by(q, boxes, false), do: where(q, [f], f.fax_box_id in ^boxes)

  defp filter(q, f) do
    q =
      if is_binary(f["box"]) and f["box"] != "",
        do: where(q, [x], x.fax_box_id == ^f["box"]),
        else: q

    q =
      if f["status"] in ~w(received sent queued failed),
        do: where(q, [x], x.status == ^f["status"]),
        else: q

    q =
      if match?(%DateTime{}, f["after"]), do: where(q, [x], x.received_at >= ^f["after"]), else: q

    if match?(%DateTime{}, f["before"]), do: where(q, [x], x.received_at < ^f["before"]), else: q
  end

  @doc "One fax the user may see, or nil."
  def get(%Scope{} = scope, user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        q = where(visible(scope, user), id: ^id)
        Scope.run(scope, fn -> Repo.one(q) end)

      :error ->
        nil
    end
  end

  @doc "A fax's PDF: `{:ok, binary}`, or `{:error, :not_found}`."
  def document(%Scope{} = scope, user, id) do
    case get(scope, user, id) do
      %Record{storage_key: key} when is_binary(key) -> QPBX.Storage.get(key)
      _ -> {:error, :not_found}
    end
  end

  @doc "Removes a fax and its document (tenant admins). Audited."
  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, id, actor) do
    Scope.run(scope, fn ->
      case Repo.get_by(Record, id: id, tenant_id: tid) do
        nil ->
          {:error, :not_found}

        f ->
          if f.storage_key, do: QPBX.Storage.delete(f.storage_key)
          Repo.delete!(f)
          QPBX.Core.audit(actor, "fax.delete", f, %{from: f.remote_number, pages: f.pages})
          {:ok, f}
      end
    end)
  end

  @doc false
  # Keeps the tenant's fax documents within the plan's fax storage: oldest first.
  def enforce_quota(tid) do
    with %{} = t <- QPBX.Core.get_tenant(tid),
         gb when is_integer(gb) <- QPBX.Core.effective_limits(t)[:fax_storage_gb] do
      tid |> over_quota(gb * 1024 * 1024 * 1024) |> Enum.each(&drop_document/1)
    end

    :ok
  end

  # The documents past the cap, newest kept first.
  defp over_quota(tid, cap) do
    Repo.all(
      from f in Record,
        where: f.tenant_id == ^tid and not is_nil(f.storage_key),
        order_by: [desc: f.received_at],
        select: {f.id, f.storage_key, f.size}
    )
    |> Enum.reduce({0, []}, fn {id, key, size}, {used, over} ->
      used = used + (size || 0)
      {used, if(used > cap, do: [{id, key} | over], else: over)}
    end)
    |> elem(1)
  end

  # The record stays (who sent what, when); its document goes.
  defp drop_document({id, key}) do
    QPBX.Storage.delete(key)
    Repo.update_all(from(f in Record, where: f.id == ^id), set: [storage_key: nil, size: nil])
  end

  @doc "Removes faxes older than their box's retention (daily), and what the mail guard no longer needs."
  def prune do
    QPBX.Fax.MailGuard.prune()
    QPBX.Fax.MailSeen.prune()

    for t <- QPBX.Core.list_tenants(),
        box <- QPBX.Core.list_fax_boxes(%Scope{kind: :tenant, tenant_id: t.id}),
        is_integer(box.retention_days) do
      cutoff = DateTime.add(DateTime.utc_now(), -box.retention_days * 86_400)

      old =
        Repo.all(
          from f in Record,
            where: f.tenant_id == ^t.id and f.fax_box_id == ^box.id and f.received_at < ^cutoff
        )

      for f <- old do
        if f.storage_key, do: QPBX.Storage.delete(f.storage_key)
        Repo.delete!(f)
      end

      length(old)
    end
    |> Enum.sum()
  end
end
