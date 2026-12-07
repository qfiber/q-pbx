defmodule QPBX.Telephony.CdrImporter do
  @moduledoc """
  Imports FreeSWITCH's JSON CDR spool every 2 seconds, up to 500 files a round from each media
  server (`QPBX.Telephony.Media`: on disk here, over SFTP elsewhere), in one batch per server,
  then deletes the imported files. Files younger than 2 seconds are left for the next round
  (FreeSWITCH may still be writing them). While the database is down nothing is deleted, so
  the spool is the queue: no CDR is lost while the app or Postgres is away. A file that is
  not valid JSON moves to `bad/` for a look by hand.
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.{Cache, Cdrs, Media}

  @every_ms 2_000
  @batch 500
  @min_age_s 2

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "One round now on one server (tests and the lab check); returns how many rows were stored."
  def run(dir \\ spool(), host \\ "127.0.0.1"), do: import_dir(host, dir)

  @impl true
  def init(_) do
    Process.send_after(self(), :run, @every_ms)
    {:ok, nil}
  end

  @impl true
  def handle_info(:run, s) do
    for host <- Media.hosts() do
      try do
        import_dir(host, spool())
      rescue
        e ->
          Logger.warning(
            "cdr import #{host}: #{Exception.message(e)}; files kept for the next round"
          )
      end
    end

    Process.send_after(self(), :run, @every_ms)
    {:noreply, s}
  end

  # Paths are the configured spool folder and the names FreeSWITCH gave its files.
  defp import_dir(host, dir) do
    now = System.os_time(:second)

    files =
      for {n, mtime} <- Media.list(host, dir),
          String.ends_with?(n, ".cdr.json"),
          now - mtime >= @min_age_s do
        Path.join(dir, n)
      end
      |> Enum.take(@batch)

    {rows, done} =
      Enum.reduce(files, {[], []}, fn path, {rows, done} ->
        case read(host, path, dir) do
          :bad -> {rows, done}
          :skip -> {rows, [path | done]}
          row -> {[row | rows], [path | done]}
        end
      end)

    rows = Enum.map(rows, &known_tenant/1)
    timezones = for %{tenant_id: t} <- rows, t != nil, into: %{}, do: {t, timezone(t)}
    n = Cdrs.insert_batch(rows, timezones)
    Enum.each(done, &Media.delete(host, &1))
    Enum.each(rows, &quality/1)
    n
  end

  defp read(host, path, dir) do
    with {:ok, body} <- Media.read(host, path),
         {:ok, json} <- Jason.decode(body) do
      Cdrs.from_json(json)
    else
      {:error, %Jason.DecodeError{}} ->
        Media.move(host, path, Path.join([dir, "bad", Path.basename(path)]))
        :bad

      # Not readable now (the server out of reach): left for the next round.
      _ ->
        :bad
    end
  end

  # A tenant deleted since the call (or never real): the row stays, without a tenant.
  defp known_tenant(%{tenant_id: nil} = r), do: r
  defp known_tenant(%{tenant_id: t} = r), do: if(timezone(t), do: r, else: %{r | tenant_id: nil})

  defp timezone(tid) do
    case Cache.tenant(tid) do
      %{tenant: %{timezone: tz}} -> tz
      _ -> nil
    end
  end

  defp spool, do: Application.get_env(:qpbx, QPBX.Telephony, [])[:cdr_spool]

  # A leg with poor audio is announced (alerts, webhooks); legs without media say nothing.
  defp quality(%{tenant_id: tid, facts: facts} = row) when is_binary(tid) and is_map(facts) do
    audio = QPBX.Telephony.Traces.audio(%{facts: facts})

    if QPBX.Telephony.Diagnosis.poor_audio?(audio) do
      QPBX.Events.publish(%QPBX.Events.CallQuality{
        tenant_id: tid,
        call_id: row[:call_uuid],
        leg: row[:leg],
        trunk_id: row[:trunk_id],
        mos: audio.in.mos,
        loss_pct: audio.in.loss_pct,
        at: DateTime.utc_now()
      })
    end
  end

  defp quality(_row), do: :ok
end
