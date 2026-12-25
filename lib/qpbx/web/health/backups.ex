defmodule QPBX.Web.Health.Backups do
  @moduledoc """
  What the backup jobs (`qpbx-backup db|files`) leave in the status folder, for the backup
  page: per kind the recent runs (`<kind>.history`, one JSON line each, newest last), the last
  run's output (`<kind>.log`), the last failed run's (`<kind>-failed.log`) and the backups the
  repository holds (`<kind>-info.txt`); and how they are set up (`setup.json`, written by the
  Ansible role: target, schedule, what is kept, the lock). The health check reads only `<kind>.json`
  (`QPBX.Web.Health.Checks.backups/1`).

  In a cell one app server runs the backups: the others ask it (`:node`, `QPBX_BACKUP_NODE`).
  """

  @kinds ~w(db files)

  @doc "The status folder, or nil when backups are not set up on this server."
  @spec status_dir() :: String.t() | nil
  def status_dir, do: config()[:status_dir]

  defp config, do: Application.get_env(:qpbx, QPBX.Web.Health, [])[:backups] || []

  @doc """
  `fun` here, or `apply(mod, name, args)` on `node`, the app server that runs the backups;
  `down` when that one does not answer.
  """
  @spec there(String.t() | nil, {module(), atom(), list()}, term(), (-> result)) ::
          result | term()
        when result: term()
  def there(nil, _mfa, _down, fun), do: fun.()
  def there(node, mfa, down, _fun), do: ask(node, mfa, down)

  # sobelow_skip ["DOS.StringToAtom"]
  # The name comes from the installation's configuration, never a request.
  defp ask(node, {mod, name, args}, down) do
    :erpc.call(String.to_atom(node), mod, name, args, 2_500)
  rescue
    ErlangError -> down
  end

  @doc "Whether backups are on, how they are set up, and each kind's runs (`details/1`)."
  @spec overview() :: %{setup: map() | nil, kinds: [map()]}
  def overview do
    there(config()[:node], {__MODULE__, :overview, []}, %{setup: nil, kinds: []}, fn ->
      dir = status_dir()
      %{setup: dir && setup(dir), kinds: if(dir, do: details(dir), else: [])}
    end)
  end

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
  @spec request(String.t(), term()) :: :ok | {:error, :unknown_kind | :running | :not_configured}
  def request(kind, actor) do
    down = {:error, :not_configured}

    there(config()[:node], {__MODULE__, :request, [kind, actor]}, down, fn ->
      if dir = status_dir(), do: request(dir, kind, actor), else: down
    end)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the kind is one of two names.
  defp request(dir, kind, actor) when kind in @kinds do
    if running(dir, kind) do
      {:error, :running}
    else
      :ok = File.write(Path.join(dir, "request-" <> kind), "")
      {:ok, _} = QPBX.Core.audit(actor, "backup.requested", nil, %{kind: kind})
      :ok
    end
  end

  defp request(_dir, _kind, _actor), do: {:error, :unknown_kind}

  @doc """
  Turning backups on from the portal: saves the settings (`QPBX.Core.save_backup_settings/2`)
  and leaves `backup-setup/request` for the root job (`qpbx-backup-setup.path`), which reads them
  through the release and applies them. Refused once backups are on.
  """
  @spec turn_on(map(), term()) ::
          {:ok, term()} | {:error, :not_configured | :already_on | Ecto.Changeset.t()}
  def turn_on(attrs, actor) do
    there(
      config()[:node],
      {__MODULE__, :turn_on, [attrs, actor]},
      {:error, :not_configured},
      fn -> turn_on_here(attrs, actor) end
    )
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the name is fixed.
  defp turn_on_here(attrs, actor) do
    with {:ok, dir} <- setup_dir(),
         :off <- if(setup(status_dir()), do: {:error, :already_on}, else: :off),
         {:ok, saved} <- QPBX.Core.save_backup_settings(attrs, actor) do
      File.rm(Path.join(dir, "result.json"))
      :ok = File.write(Path.join(dir, "request"), "")
      {:ok, saved}
    end
  end

  @doc """
  Where turning backups on stands: `:on`, `:applying`, `{:failed, detail}` or `:off`
  (`:unavailable` on a server that cannot run them); and the server's SSH key for an SFTP target.
  """
  @spec setup_state() :: %{state: term(), ssh_key: String.t() | nil}
  def setup_state do
    down = %{state: :unavailable, ssh_key: nil}
    there(config()[:node], {__MODULE__, :setup_state, []}, down, &setup_state_here/0)
  end

  defp setup_state_here do
    case setup_dir() do
      {:ok, dir} ->
        %{
          state: state(dir),
          ssh_key: dir |> read("ssh-key.pub") |> then(&(&1 && String.trim(&1)))
        }

      _ ->
        %{state: :unavailable, ssh_key: nil}
    end
  end

  defp state(dir) do
    cond do
      setup(status_dir()) -> :on
      File.exists?(Path.join(dir, "request")) -> :applying
      true -> result(read(dir, "result.json"))
    end
  end

  defp result(nil), do: :off

  defp result(body) do
    case Jason.decode(body) do
      {:ok, %{"ok" => false, "detail" => detail}} -> {:failed, detail}
      {:ok, %{"ok" => true}} -> :applying
      _ -> :off
    end
  end

  # Beside the status folder; present on a server that can run backups (the backup role).
  defp setup_dir do
    with dir when is_binary(dir) <- status_dir(),
         setup = Path.join(Path.dirname(dir), "backup-setup"),
         true <- File.dir?(setup) do
      {:ok, setup}
    else
      _ -> {:error, :not_configured}
    end
  end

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
