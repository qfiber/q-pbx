defmodule QPBX.Fax.ReceiveJob do
  @moduledoc """
  Oban worker (queue `fax`): after a fax call (`QPBX.Fax.received/1`), the TIFF FreeSWITCH
  wrote becomes a PDF (`QPBX.Fax.Converter`), stored encrypted (storage area `faxes`), logged
  (`QPBX.Fax.Record`: pages, the sender's station id, duration, result), emailed to the fax
  box's recipients and announced (`FaxReceived`, the `fax.received` webhook). A call that
  brought no page is logged as failed, with FreeSWITCH's reason. The record's id is chosen
  before the job runs, so a retry never logs a fax twice. Then the plan's fax storage is
  enforced (oldest documents first).
  """
  use Oban.Worker, queue: :fax, max_attempts: 5
  require Logger
  alias QPBX.Fax.{Converter, Record}
  alias QPBX.Repo

  @impl Oban.Worker
  # sobelow_skip ["Traversal.FileModule"]
  # The path is the one call control gave: the private temporary folder and a fresh UUID.
  def perform(%Oban.Job{args: a}) do
    if Repo.get(Record, a["fax_id"]), do: :ok, else: store(a)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The path is the one call control gave: the private temporary folder and a fresh UUID.
  defp store(a) do
    pages = int(a["vars"]["fax_document_transferred_pages"]) || 0

    with {:ok, doc} <- document(a["path"], pages) do
      record = save(a, pages, doc)
      if a["path"], do: File.rm(a["path"])
      after_save(record, a)
      :ok
    end
  end

  # Nothing to keep when no page arrived (or FreeSWITCH wrote no file).
  defp document(path, pages) when is_binary(path) and pages > 0 do
    if File.exists?(path) do
      with {:ok, pdf} <- Converter.tiff_to_pdf(path),
           {:ok, key} <- QPBX.Storage.put("faxes", pdf) do
        {:ok, {key, byte_size(pdf)}}
      end
    else
      {:ok, nil}
    end
  end

  defp document(_path, _pages), do: {:ok, nil}

  defp save(a, pages, doc) do
    v = a["vars"]
    {key, size} = doc || {nil, nil}

    Repo.insert!(%Record{
      id: a["fax_id"],
      tenant_id: a["tenant_id"],
      fax_box_id: a["box_id"],
      status: if(key, do: "received", else: "failed"),
      remote_number: a["caller"],
      remote_station: blank(v["fax_remote_station_id"]),
      local_number: a["number"],
      pages: pages,
      duration: a["duration"],
      result_code: blank(v["fax_result_code"]),
      result_text: blank(v["fax_result_text"]),
      ecm: v["fax_ecm_used"] in ["on", "true", "1"],
      storage_key: key,
      size: size,
      call_id: a["call_id"],
      received_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
  end

  defp after_save(record, a) do
    box = a["box_id"] && QPBX.Core.fax_box_of(record.tenant_id, a["box_id"])

    if (record.status == "received" and box) && box.email_recipients != [] do
      QPBX.Notify.deliver_fax(%{
        tenant_id: record.tenant_id,
        emails: box.email_recipients,
        locale: locale(record.tenant_id),
        box: box.name,
        sender: record.remote_number || record.remote_station || "?",
        pages: record.pages,
        at: record.received_at,
        fax_id: record.id,
        file_key: record.storage_key
      })
    end

    QPBX.Events.publish(%QPBX.Events.FaxReceived{
      tenant_id: record.tenant_id,
      fax_id: record.id,
      fax_box_id: record.fax_box_id,
      status: record.status,
      from: record.remote_number,
      to: record.local_number,
      remote_station: record.remote_station,
      pages: record.pages,
      result: record.result_text,
      call_id: record.call_id,
      at: record.received_at
    })

    QPBX.Fax.enforce_quota(record.tenant_id)
  rescue
    e -> Logger.error("fax #{record.id}: after storing: #{Exception.message(e)}")
  end

  defp locale(tid) do
    case QPBX.Core.get_tenant(tid) do
      %{locale: l} when is_binary(l) -> l
      _ -> "en"
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: String.slice(to_string(v), 0, 200)

  defp int(nil), do: nil

  defp int(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> nil
    end
  end
end
