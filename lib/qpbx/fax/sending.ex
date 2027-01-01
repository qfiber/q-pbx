defmodule QPBX.Fax.Sending do
  @moduledoc """
  Sending a fax, the parts the fax area owns (`QPBX.Fax` delegates here; call control places
  the call): `submit/4` checks and stores the document and logs the fax as queued; `prepare/1`
  turns it into a fax TIFF and holds the plan's monthly pages; `outcome/2` records each try and
  decides: sent, try again later (busy, no answer, a failure; the fax box's retries), or failed
  for good (refused by a dial rule, the plan or the route). A final outcome emails the report
  to whoever sent it and announces `FaxSent` (webhooks `fax.sent`, `fax.failed`).
  """
  import Ecto.Query
  require Logger
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Fax.{Converter, Record}
  alias QPBX.Repo

  @doc """
  Queues a fax. `attrs`: `"to"` (as dialled or E.164), `"fax_box_id"` (sent from that box: its
  number is the caller ID), `"document"` (PDF, TIFF, JPEG or PNG bytes) or `"documents"` (up to
  20 images, one page each), `"filename"`. Images are made one PDF here, which is what is kept. `opts`: `sent_by`
  (a label for the log), `report_email` (where the report goes; nil: none), `message_key` (which email it came in).
  `{:ok, record}` or `{:error, reason}` (`:fax_box`, `:number`, `:document_type`, `:too_large`,
  `:no_fax`).
  """
  def submit(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor, opts \\ []) do
    with {:ok, box} <- box(scope, attrs["fax_box_id"], actor),
         true <- fax_plan?(tid) || {:error, :no_fax},
         {:ok, to} <- number(scope, attrs["to"]),
         {:ok, doc} <- document(attrs["documents"] || [attrs["document"]]),
         {:ok, key} <- QPBX.Storage.put("faxes", doc) do
      record =
        Repo.insert!(%Record{
          tenant_id: tid,
          fax_box_id: box.id,
          direction: "out",
          status: "queued",
          remote_number: to,
          local_number: Core.fax_box_number(scope, box.id),
          original_key: key,
          filename: attrs["filename"] |> to_string() |> String.slice(0, 200),
          sent_by: opts[:sent_by],
          report_email: opts[:report_email],
          message_key: opts[:message_key],
          received_at: now()
        })

      Core.audit(actor, "fax.send", record, %{to: to, box: box.name})
      {:ok, record}
    end
  end

  # A tenant user sends only from the boxes their faxes page shows them (admins: every box);
  # an API key or the system from any box of the tenant.
  defp box(scope, id, %Core.User{} = user) when is_binary(id) do
    case Enum.find(Core.visible_fax_boxes(scope, user), &(&1.id == id)) do
      nil -> {:error, :fax_box}
      box -> {:ok, box}
    end
  end

  defp box(scope, id, _actor) when is_binary(id) do
    {:ok, Core.get_fax_box!(scope, id)}
  rescue
    _ -> {:error, :fax_box}
  end

  defp box(_, _, _), do: {:error, :fax_box}

  defp fax_plan?(tid), do: Core.plan_feature?(Core.get_tenant(tid), "fax")

  defp number(scope, to) when is_binary(to) do
    case Core.to_e164(scope, to) do
      {:ok, e164} -> {:ok, e164}
      :error -> {:error, :number}
    end
  end

  defp number(_, _), do: {:error, :number}

  @max_images 20

  # One PDF or TIFF as it is, or images (JPEG, PNG) made one PDF; a mix is refused.
  defp document(docs) when is_list(docs) and docs != [] do
    with true <- Enum.all?(docs, &is_binary/1) || {:error, :document_type},
         true <-
           docs |> Enum.map(&byte_size/1) |> Enum.sum() <= Core.max_upload(:fax) ||
             {:error, :too_large} do
      case Enum.map(docs, &kind/1) do
        [{:ok, k}] when k in [:pdf, :tiff] -> {:ok, hd(docs)}
        kinds when length(kinds) <= @max_images -> images(docs, kinds)
        _ -> {:error, :document_type}
      end
    end
  end

  defp document(_), do: {:error, :document_type}

  # sobelow_skip ["Traversal.FileModule"]
  # The paths are ours: the temporary folder and fresh names.
  defp images(docs, kinds) do
    if Enum.all?(kinds, &(&1 == {:ok, :image})) do
      dir = QPBX.Storage.temp_dir()
      File.mkdir_p!(dir)
      run = System.unique_integer([:positive])

      paths =
        for {doc, i} <- Enum.with_index(docs) do
          path = Path.join(dir, "image-#{run}-#{i}")
          File.write!(path, doc)
          path
        end

      try do
        case Converter.images_to_pdf(paths) do
          {:ok, pdf} -> {:ok, pdf}
          {:error, _} -> {:error, :document_type}
        end
      after
        Enum.each(paths, &File.rm/1)
      end
    else
      {:error, :document_type}
    end
  end

  @doc """
  `{:ok, :pdf | :tiff | :image}` by the document's first bytes (an image is a JPEG or a PNG),
  or `{:error, :document_type}`.
  """
  def kind("%PDF" <> _), do: {:ok, :pdf}
  def kind(<<"II*", 0, _::binary>>), do: {:ok, :tiff}
  def kind(<<"MM", 0, "*", _::binary>>), do: {:ok, :tiff}
  def kind(<<0xFF, 0xD8, 0xFF, _::binary>>), do: {:ok, :image}
  def kind(<<0x89, "PNG\r\n", 0x1A, "\n", _::binary>>), do: {:ok, :image}
  def kind(_), do: {:error, :document_type}

  @doc """
  For call control, before each try: the fax as a TIFF in the temporary folder. `{:ok, %{path,
  pages, tenant_id, to, from}}` or `{:error, reason}` (`:page_limit` when the plan's pages for
  the month would be passed, `:gone`, a converter error).
  """
  # sobelow_skip ["Traversal.FileModule"]
  # The path is ours: the temporary folder and the record's id.
  def prepare(fax_id) do
    with %Record{direction: "out", original_key: key} = f when is_binary(key) <-
           Repo.get(Record, fax_id),
         false <- f.tenant_id in Core.moving_tenants() && {:error, :moving},
         {:ok, doc} <- QPBX.Storage.get(key),
         {:ok, kind} <- kind(doc),
         dir = QPBX.Storage.temp_dir(),
         :ok <- File.mkdir_p(dir),
         path = Path.join(dir, "send-#{f.id}.#{kind}"),
         :ok <- File.write(path, doc),
         {:ok, tiff, pages} <- convert(path, kind),
         :ok <- within_pages(f.tenant_id, pages) |> unless_ok_remove(tiff) do
      {:ok,
       %{
         path: tiff,
         pages: pages,
         tenant_id: f.tenant_id,
         to: f.remote_number,
         from: f.local_number
       }}
    else
      nil -> {:error, :gone}
      %Record{} -> {:error, :gone}
      other -> other
    end
  end

  @doc false
  def count_of(tid, ids),
    do: Repo.aggregate(from(f in Record, where: f.tenant_id == ^tid and f.id in ^ids), :count)

  @doc false
  def waiting(tid) do
    Repo.all(
      from f in Record,
        where: f.tenant_id == ^tid and f.direction == "out" and f.status in ["queued", "sending"],
        select: f.id
    )
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp convert(path, kind) do
    Converter.to_fax_tiff(path, kind)
  after
    File.rm(path)
  end

  # The converted file is only for a fax that goes out.
  defp unless_ok_remove(:ok, _tiff), do: :ok

  # sobelow_skip ["Traversal.FileModule"]
  # The path is the converter's, in the temporary folder prepare/1 made.
  defp unless_ok_remove(refused, tiff) do
    File.rm(tiff)
    refused
  end

  defp within_pages(tid, pages) do
    with %{} = t <- Core.get_tenant(tid),
         max when is_integer(max) <- Core.effective_limits(t)[:fax_pages_per_month] do
      start = Date.utc_today() |> Date.beginning_of_month() |> DateTime.new!(~T[00:00:00])

      used =
        Repo.one(
          from f in Record,
            where:
              f.tenant_id == ^tid and f.direction == "out" and f.status == "sent" and
                f.received_at >= ^start,
            select: coalesce(sum(f.pages), 0)
        )

      if used + pages <= max, do: :ok, else: {:error, :page_limit}
    else
      _ -> :ok
    end
  end

  @retry ~w(busy no_answer failed)a

  @doc """
  Records a try. `result`: `status` (`:sent`, `:busy`, `:no_answer`, `:failed`, or `:refused`
  for good), `pages`, `result_text`, `remote_station`, `duration`, `ecm`. Returns
  `{:retry, seconds}` or `:done`.
  """
  def outcome(fax_id, result) do
    f = Repo.get!(Record, fax_id)
    attempts = f.attempts + 1

    {status, verdict} =
      verdict(result.status, attempts, f.fax_box_id && Core.fax_box_of(f.tenant_id, f.fax_box_id))

    f =
      f
      |> Ecto.Changeset.change(
        attempts: attempts,
        status: status,
        pages: result[:pages] || f.pages,
        result_text: text(result),
        remote_station: result[:remote_station],
        duration: result[:duration],
        ecm: result[:ecm]
      )
      |> Repo.update!()

    if verdict == :done, do: finished(f)
    verdict
  end

  # Busy, no answer and failures are tried again while the box's tries last (3 every 5 minutes
  # when the box is gone).
  defp verdict(:sent, _attempts, _box), do: {"sent", :done}

  defp verdict(status, attempts, box) when status in @retry do
    box = box || %{retry_attempts: 3, retry_minutes: 5}

    if attempts < box.retry_attempts,
      do: {"queued", {:retry, box.retry_minutes * 60}},
      else: {"failed", :done}
  end

  defp verdict(_status, _attempts, _box), do: {"failed", :done}

  defp text(%{result_text: t}) when is_binary(t) and t != "", do: String.slice(t, 0, 200)
  defp text(%{status: s}), do: to_string(s)

  defp finished(f) do
    if f.report_email do
      QPBX.Notify.deliver_fax_report(%{
        tenant_id: f.tenant_id,
        email: f.report_email,
        locale: locale(f.tenant_id),
        to: f.remote_number,
        status: f.status,
        pages: f.pages,
        attempts: f.attempts,
        reason: f.result_text,
        at: now()
      })
    end

    QPBX.Events.publish(%QPBX.Events.FaxSent{
      tenant_id: f.tenant_id,
      fax_id: f.id,
      fax_box_id: f.fax_box_id,
      status: f.status,
      to: f.remote_number,
      pages: f.pages,
      attempts: f.attempts,
      result: f.result_text,
      at: now()
    })
  rescue
    e -> Logger.error("fax #{f.id}: report not sent: #{Exception.message(e)}")
  end

  defp locale(tid) do
    case Core.get_tenant(tid) do
      %{locale: l} when is_binary(l) -> l
      _ -> "en"
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
