defmodule QPBX.Web.ServerInfo do
  @moduledoc """
  Facts about the server for the platform pages, all read without root: the release
  (`release/0`, from the file `qpbx-upgrade publish` writes: what `qpbx status` shows), the
  system (`system/0`, from `/proc` and `os-release`) and the components' versions
  (`components/0`), and the audio ports (`rtp_ports/0`).
  """
  alias QPBX.Repo

  @doc """
  The installed release, the newest one and the last upgrade (`%{version, newest, checked_at,
  last}`), or nil on a server not set up by the installer (or before its first hourly check).
  """
  @spec release() :: map() | nil
  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the name is fixed.
  def release do
    with dir when is_binary(dir) <- Application.get_env(:qpbx, __MODULE__, [])[:status_dir],
         {:ok, body} <- File.read(Path.join(dir, "release.json")),
         {:ok, %{"version" => v} = r} when is_binary(v) <- Jason.decode(body) do
      %{
        version: v,
        newest: r["newest"],
        checked_at: unix(r["checked_at"]),
        last: last(r["last"])
      }
    else
      _ -> nil
    end
  end

  defp last(%{"result" => result} = l),
    do: %{result: result, from: l["from"], to: l["to"], reason: l["reason"], at: l["at"]}

  defp last(_), do: nil

  defp unix(at) when is_integer(at), do: DateTime.from_unix!(at)
  defp unix(_), do: nil

  @doc "The UDP ports calls' audio uses (`\"16384-32768\"`), or nil where no call runs (a directory)."
  @spec rtp_ports() :: String.t() | nil
  def rtp_ports, do: Application.get_env(:qpbx, __MODULE__, [])[:rtp_ports]

  @doc "Whether `newest` is a later release than `version` (tags compared as versions)."
  @spec newer?(String.t() | nil, String.t()) :: boolean()
  def newer?(nil, _version), do: false

  def newer?(newest, version) do
    with {:ok, a} <- Version.parse(String.trim_leading(newest, "v")),
         {:ok, b} <- Version.parse(String.trim_leading(version, "v")) do
      Version.compare(a, b) == :gt
    else
      _ -> false
    end
  end

  @doc """
  The operating system, kernel, uptime (seconds), load (1, 5 and 15 minutes), CPUs and memory
  (total and available, bytes); a value that cannot be read is nil.
  """
  @spec system() :: map()
  def system do
    %{
      os: os(),
      kernel: read("/proc/sys/kernel/osrelease"),
      uptime: uptime(),
      load: load(),
      cpus: System.schedulers_online(),
      memory: memory()
    }
  end

  defp os do
    with body when is_binary(body) <- read("/etc/os-release") || read("/usr/lib/os-release"),
         [_, name] <- Regex.run(~r/^PRETTY_NAME="?([^"\n]*)"?$/m, body),
         do: name,
         else: (_ -> nil)
  end

  defp uptime do
    with body when is_binary(body) <- read("/proc/uptime"),
         [secs | _] <- String.split(body),
         {n, _} <- Float.parse(secs),
         do: trunc(n),
         else: (_ -> nil)
  end

  defp load do
    with body when is_binary(body) <- read("/proc/loadavg"),
         [a, b, c | _] <- String.split(body),
         do: Enum.map([a, b, c], &String.to_float/1),
         else: (_ -> nil)
  end

  @doc false
  def meminfo(body) do
    kb = fn key ->
      case Regex.run(~r/^#{key}:\s+(\d+) kB$/m, body) do
        [_, n] -> String.to_integer(n) * 1024
        _ -> nil
      end
    end

    %{total: kb.("MemTotal"), available: kb.("MemAvailable")}
  end

  defp memory do
    case read("/proc/meminfo") do
      nil -> nil
      body -> meminfo(body)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  # Fixed paths under /proc and /etc only.
  defp read(path) do
    case File.read(path) do
      {:ok, body} -> String.trim(body)
      _ -> nil
    end
  end

  @doc "FreeSWITCH's, Kamailio's and PostgreSQL's versions; nil for one that does not answer."
  @spec components() :: map()
  def components do
    %{
      freeswitch: QPBX.Telephony.freeswitch_version(),
      kamailio: kamailio(),
      postgresql: postgresql()
    }
  end

  defp kamailio do
    case QPBX.Edge.rpc("core.version") do
      {:ok, "kamailio " <> rest} -> rest |> String.split(" ", parts: 2) |> hd()
      {:ok, v} when is_binary(v) -> v
      _ -> nil
    end
  end

  defp postgresql do
    case Repo.query("SHOW server_version", [], timeout: 2_000) do
      {:ok, %{rows: [[v]]}} -> v |> String.split(" ", parts: 2) |> hd()
      _ -> nil
    end
  end
end
