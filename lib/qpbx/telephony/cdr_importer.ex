defmodule QPBX.Telephony.CdrImporter do
  @moduledoc """
  Imports FreeSWITCH's JSON CDR spool every 2 seconds, up to 500 files a round from each media
  server (`QPBX.Telephony.Media`: on disk here, over SFTP elsewhere), in one batch per server,
  then deletes the imported files. Files younger than 2 seconds are left for the next round
  (FreeSWITCH may still be writing them). While the database is down nothing is deleted, so
  the spool is the queue: no CDR is lost while the app or Postgres is away. A file that is
  not valid JSON, or that PostgreSQL refuses for its values, moves to `bad/` for a look by hand:
  one bad file never holds up the others.
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.{Cache, Cdrs, FsValue, Media}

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

    {skipped, legs} =
      files
      |> Enum.map(&{&1, read(host, &1, dir)})
      |> Enum.reject(fn {_, row} -> row == :bad end)
      |> Enum.split_with(fn {_, row} -> row == :skip end)

    for {path, _} <- skipped, do: Media.delete(host, path)
    store(for({path, row} <- legs, do: {path, known_tenant(row)}), host, dir)
  end

  defp store(legs, host, dir) do
    rows = Enum.map(legs, &elem(&1, 1))
    timezones = for %{tenant_id: t} <- rows, t != nil, into: %{}, do: {t, timezone(t)}
    n = Cdrs.insert_batch(rows, timezones)
    for {path, _} <- legs, do: Media.delete(host, path)
    Enum.each(rows, &quality/1)
    n
  rescue
    # A value no column takes, in one of them: each alone, and the bad one put aside.
    e in [Postgrex.Error, DBConnection.EncodeError] ->
      case {bad_value?(e), legs} do
        {true, [{path, _}]} -> put_aside(host, path, dir, e)
        {true, _} -> legs |> Enum.map(&store([&1], host, dir)) |> Enum.sum()
        {false, _} -> reraise e, __STACKTRACE__
      end
  end

  # Class 22: data exception.
  defp bad_value?(%Postgrex.Error{postgres: %{pg_code: "22" <> _}}), do: true
  defp bad_value?(e), do: is_struct(e, DBConnection.EncodeError)

  defp put_aside(host, path, dir, e) do
    Logger.error("cdr import #{host}: #{Path.basename(path)} put aside: #{Exception.message(e)}")
    Media.move(host, path, Path.join([dir, "bad", Path.basename(path)]))
    0
  end

  defp read(host, path, dir) do
    with {:ok, body} <- Media.read(host, path),
         {:ok, json} <- FsValue.json(body) do
      Cdrs.from_json(json)
    else
      {:error, %Jason.DecodeError{} = e} ->
        put_aside(host, path, dir, e)
        :bad

      # Not readable now (the server out of reach): left for the next round.
      _ ->
        :bad
    end
  rescue
    # Not a time, or not URL-encoded.
    e in ArgumentError ->
      put_aside(host, path, dir, e)
      :bad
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
