defmodule QPBX.Core.ServerUpdates do
  @moduledoc """
  Operating system updates waiting on every server of the installation (#72).

  A root service on each server (Ansible role `os_updates`) checks when a file appears in
  `requests/`, when the server starts and after Debian's own nightly installs, and leaves
  `status.json`. The app has no root rights: every five minutes `Sweep` reads each server's
  result (this one's, the other app servers' over Erlang distribution, the rest over SSH), asks
  for a check where the last one is older than the platform's setting, and tells the platform's
  admins (`QPBX.Events.ServerUpdatesWaiting`): at once and once for a security update or a
  restart, else weekly while anything waits.
  """
  import Ecto.Query
  alias QPBX.Core.{CellSSH, ServerUpdate}
  alias QPBX.Core.ServerUpdates.Sweep
  alias QPBX.{Events, Repo}
  alias QPBX.Events.ServerUpdatesWaiting

  @week 7 * 86_400

  @doc "Every server's last result, by name."
  @spec list() :: [ServerUpdate.t()]
  def list, do: Repo.all(from s in ServerUpdate, order_by: [s.name, s.server])

  @doc "The servers with updates or a restart waiting."
  @spec waiting() :: [ServerUpdate.t()]
  def waiting, do: Enum.filter(list(), &ServerUpdate.waiting?/1)

  @doc "Asks every server to check now (audited); the results are read within about a minute."
  @spec check(term()) :: :ok
  def check(actor) do
    {:ok, _} = QPBX.Core.audit(actor, "server_updates.check", nil, %{})
    for {_, ask} <- servers(), do: ask.("check")
    for s <- [15, 30, 60], do: {:ok, _} = Oban.insert(Sweep.new(%{}, schedule_in: s))
    :ok
  end

  @doc "Reads every server's result, asks for the checks that are due, tells the admins."
  @spec sweep() :: :ok
  def sweep do
    settings = QPBX.Core.platform_settings()

    servers()
    |> Task.async_stream(fn {server, ask} -> read(server, ask, settings.os_update_checks) end,
      timeout: 60_000,
      on_timeout: :kill_task
    )
    |> Stream.run()

    # A server taken out of the installation.
    gone = DateTime.add(DateTime.utc_now(), -30, :day)
    Repo.delete_all(from s in ServerUpdate, where: s.checked_at < ^gone)
    tell(settings.os_update_alerts)
  end

  defp read(server, ask, per_week) do
    case ask.("read") do
      {:ok, json} ->
        result = decode(json)
        if result, do: save(server, result)
        if due?(result, per_week), do: ask.("check")

      {:error, reason} ->
        Repo.update_all(from(s in ServerUpdate, where: s.server == ^server),
          set: [error: "the server does not answer: #{inspect(reason)}"]
        )
    end
  end

  defp due?(nil, _per_week), do: true

  defp due?(%{"checked_at" => at}, per_week),
    do: System.os_time(:second) - at >= div(@week, per_week)

  defp decode(json) do
    case Jason.decode(json) do
      {:ok, %{"checked_at" => at, "packages" => packages} = r}
      when is_integer(at) and is_list(packages) ->
        r

      _ ->
        nil
    end
  end

  @doc false
  def save(server, r) do
    Repo.insert!(
      %ServerUpdate{
        server: server,
        name: r["name"] || server,
        packages: r["packages"],
        restart: r["restart"],
        error: r["error"],
        checked_at: DateTime.from_unix!(r["checked_at"])
      },
      on_conflict: {:replace, [:name, :packages, :restart, :error, :checked_at, :updated_at]},
      conflict_target: :server
    )
  end

  ## Telling the platform's admins

  @doc false
  def tell(alerts?) do
    {:ok, event} =
      Repo.transaction(fn ->
        rows = Repo.all(from s in ServerUpdate, order_by: s.name, lock: "FOR UPDATE")
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        waiting = Enum.filter(rows, &ServerUpdate.waiting?/1)
        urgent = Enum.any?(waiting, &(news(&1) -- &1.told_about != []))
        tell? = alerts? and waiting != [] and (urgent or weekly_due?(rows, now))

        for s <- rows, do: mark(s, tell?, now)
        if tell?, do: event(waiting, urgent, now)
      end)

    if event, do: Events.publish(event)
    :ok
  end

  # What is no longer waiting is forgotten, so it is told again if it comes back.
  defp mark(s, tell?, now) do
    told = if tell?, do: news(s), else: Enum.filter(s.told_about, &(&1 in news(s)))
    weekly = if tell?, do: now, else: s.weekly_told_at
    Repo.update!(Ecto.Changeset.change(s, told_about: told, weekly_told_at: weekly))
  end

  # What is told at once: each security update, and a restart by what it puts in use.
  defp news(s) do
    security = for p <- ServerUpdate.security(s), do: "#{p["name"]} #{p["new"]}"
    if s.restart, do: ["restart: #{s.restart["what"]}" | security], else: security
  end

  defp weekly_due?(rows, now) do
    case rows |> Enum.map(& &1.weekly_told_at) |> Enum.reject(&is_nil/1) do
      [] -> true
      times -> DateTime.diff(now, Enum.max(times, DateTime)) >= @week
    end
  end

  defp event(waiting, urgent, now) do
    servers =
      for s <- waiting do
        %{
          name: s.name,
          updates: length(s.packages),
          security: Enum.map(ServerUpdate.security(s), & &1["name"]),
          restart: s.restart && s.restart["what"]
        }
      end

    %ServerUpdatesWaiting{urgent: urgent, servers: servers, at: now}
  end

  ## Reaching the servers

  # Each server and how to ask it: "read" gives its status file, "check" starts a check.
  defp servers do
    others =
      for n <- Application.get_env(:qpbx, QPBX.Core.Cluster, [])[:nodes] || [],
          n != to_string(node()),
          do: {n, &on_node(n, &1)}

    remote =
      for host <- config()[:remote_hosts] || [], do: {host, &over_ssh(host, &1)}

    [{to_string(node()), &local/1} | others] ++ remote
  end

  defp on_node(name, word) do
    case Enum.find(Node.list(), &(to_string(&1) == name)) do
      nil -> {:error, :not_connected}
      n -> :erpc.call(n, __MODULE__, :local, [word], 15_000)
    end
  catch
    _, reason -> {:error, reason}
  end

  defp over_ssh(host, word) do
    with {:ok, conn} <- CellSSH.connect(host, "qpbx-updates") do
      try do
        CellSSH.request(conn, word <> "\n")
      after
        :ssh.close(conn)
      end
    end
  end

  @doc false
  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the installation's configuration; the names are fixed.
  def local(word) do
    case {config()[:dir], word} do
      {nil, _} ->
        {:error, :not_configured}

      {dir, "check"} ->
        with :ok <- File.write(Path.join(dir, "requests/check"), ""), do: {:ok, ""}

      {dir, "read"} ->
        case File.read(Path.join(dir, "status.json")) do
          {:ok, body} -> {:ok, body}
          {:error, :enoent} -> {:ok, ""}
          error -> error
        end
    end
  end

  defp config, do: Application.get_env(:qpbx, __MODULE__, [])
end
