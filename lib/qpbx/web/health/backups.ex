defmodule QPBX.Web.Health.Backups do
  @moduledoc """
  What the backup jobs (`qpbx-backup db|files`) leave in the status folder, for the backup
  page: per kind the recent runs (`<kind>.history`, one JSON line each, newest last), the last
  run's output (`<kind>.log`), the last failed run's (`<kind>-failed.log`) and the backups the
  repository holds (`<kind>-info.txt`); and how they are set up (`setup.json`, written by the
  Ansible role: target, schedule, what is kept, the lock). The health check reads only `<kind>.json`
  (`QPBX.Web.Health.Checks.backups/1`).
  """

  @kinds ~w(db files)

  @doc "The status folder, or nil when backups are not set up on this server."
  @spec status_dir() :: String.t() | nil
  def status_dir,
    do:
      Application.get_env(:qpbx, QPBX.Web.Health, [])
      |> Keyword.get(:backups, [])
      |> Keyword.get(:status_dir)

  @doc """
  Each kind's runs (newest first, as `%{ok:, at: DateTime, seconds:, detail:}`), last log,
  last failed log and the backups held; missing files give `[]` or nil.
  """
  @spec details(String.t()) :: [map()]
  def details(dir) do
    for kind <- @kinds do
      %{
        kind: kind,
        runs: dir |> read(kind <> ".history") |> runs(),
        log: read(dir, kind <> ".log"),
        failed_log: read(dir, kind <> "-failed.log"),
        info: read(dir, kind <> "-info.txt"),
        running: running(dir, kind)
      }
    end
  end

  @doc """
  Starts a backup now ("db" or "files"): leaves `request-<kind>` for the root job that watches
  the folder (`qpbx-backup-request.path`), which starts it and removes the file. Audited.
  """
  @spec request(String.t(), String.t(), term()) :: :ok | {:error, :unknown_kind | :running}
  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the kind is one of two names.
  def request(dir, kind, actor) when kind in @kinds do
    if running(dir, kind) do
      {:error, :running}
    else
      :ok = File.write(Path.join(dir, "request-" <> kind), "")
      {:ok, _} = QPBX.Core.audit(actor, "backup.requested", nil, %{kind: kind})
      :ok
    end
  end

  def request(_dir, _kind, _actor), do: {:error, :unknown_kind}

  # When a run in progress started (the job's `<kind>.running`), or nil.
  defp running(dir, kind) do
    with body when is_binary(body) <- read(dir, kind <> ".running"),
         {at, _} <- Integer.parse(String.trim(body)),
         do: DateTime.from_unix!(at),
         else: (_ -> nil)
  end

  @doc "How the backups are set up (string keys as written), or nil before the role wrote it."
  @spec setup(String.t()) :: map() | nil
  def setup(dir) do
    with body when is_binary(body) <- read(dir, "setup.json"),
         {:ok, %{} = setup} <- Jason.decode(body),
         do: setup,
         else: (_ -> nil)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the names are fixed.
  defp read(dir, name) do
    case File.read(Path.join(dir, name)) do
      {:ok, body} -> body
      {:error, _} -> nil
    end
  end

  defp runs(nil), do: []

  defp runs(body) do
    body
    |> String.split("\n", trim: true)
    |> Enum.flat_map(fn line ->
      case Jason.decode(line) do
        {:ok, %{"ok" => ok, "at" => at} = run} when is_integer(at) ->
          [
            %{
              ok: ok == true,
              at: DateTime.from_unix!(at),
              seconds: run["seconds"],
              detail: run["detail"]
            }
          ]

        _ ->
          []
      end
    end)
    |> Enum.reverse()
  end
end
