defmodule QPBX.Web.Health.Checks do
  @moduledoc """
  One function per component. Each returns `{status, detail}` with status `:ok`, `:warning`,
  `:error` or `:not_configured`, and must finish quickly (the runner also enforces a timeout).
  """
  alias QPBX.Web.EmergencyWarnings
  alias QPBX.Web.Health.Backups
  alias QPBX.Web.Health.TenantCertificate
  import Ecto.Query

  @doc "PostgreSQL answers a trivial query."
  def postgres(_opts) do
    case Ecto.Adapters.SQL.query(QPBX.Repo, "SELECT 1", [], timeout: 2_000) do
      {:ok, _} -> {:ok, "reachable"}
      {:error, e} -> {:error, Exception.message(e)}
    end
  end

  @doc "Free space on each configured path; warning under `:warn_percent` free, error under `:error_percent`."
  def disk(opts) do
    paths = Keyword.get(opts, :paths, ["/"])
    warn = Keyword.get(opts, :warn_percent, 15)
    err = Keyword.get(opts, :error_percent, 5)

    results =
      Enum.map(paths, fn path ->
        case free_percent(path) do
          {:ok, free} when free < err -> {:error, "#{path}: #{free}% free"}
          {:ok, free} when free < warn -> {:warning, "#{path}: #{free}% free"}
          {:ok, free} -> {:ok, "#{path}: #{free}% free"}
          {:error, why} -> {:error, "#{path}: #{why}"}
        end
      end)

    combine(results)
  end

  @doc false
  def free_percent(path) do
    case System.cmd("df", ["-P", "-k", path], stderr_to_stdout: true) do
      {out, 0} -> parse_df(out)
      {out, _} -> {:error, String.trim(out)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc false
  def parse_df(out) do
    with [_header, line | _] <- String.split(out, "\n", trim: true),
         [_fs, total, _used, avail | _] <- String.split(line),
         {total, ""} when total > 0 <- Integer.parse(total),
         {avail, ""} <- Integer.parse(avail) do
      {:ok, div(avail * 100, total)}
    else
      _ -> {:error, "cannot parse df output"}
    end
  end

  @doc "Jobs waiting to run; warning over `:warn`, error over `:error`."
  def oban_backlog(opts) do
    warn = Keyword.get(opts, :warn, 1_000)
    err = Keyword.get(opts, :error, 10_000)
    now = DateTime.utc_now()

    count =
      QPBX.Repo.aggregate(
        from(j in Oban.Job,
          where: j.state in ["available", "scheduled"] and j.scheduled_at <= ^now
        ),
        :count,
        timeout: 2_000
      )

    status =
      cond do
        count >= err -> :error
        count >= warn -> :warning
        true -> :ok
      end

    {status, "#{count} waiting"}
  end

  @doc """
  Backups (database and files): each job writes `<kind>.json` (`{"ok": bool, "at": unix,
  "detail": text}`) into `:status_dir`. Error when the last run failed or there was none; warning
  when the last success is older than `:max_age_hours` (default 26: a nightly job plus slack).
  """
  def backups(opts) do
    {node, opts} = Keyword.pop(opts, :node)
    down = {:error, "the server that runs them does not answer"}
    Backups.there(node, {__MODULE__, :backups, [opts]}, down, fn -> backups_here(opts) end)
  end

  defp backups_here(opts) do
    dir = Keyword.get(opts, :status_dir)

    # The folder is there before backups are turned on; setup.json says they are.
    if dir && File.exists?(Path.join(dir, "setup.json")),
      do: dir |> backup_results(Keyword.get(opts, :max_age_hours, 26)) |> combine(),
      else: {:not_configured, "backups not set up"}
  end

  defp combine(results),
    do: {worst(Enum.map(results, &elem(&1, 0))), Enum.map_join(results, ", ", &elem(&1, 1))}

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the names are fixed.
  defp backup_results(dir, max_hours) do
    now = System.os_time(:second)

    for kind <- ~w(db files) do
      with {:ok, body} <- File.read(Path.join(dir, kind <> ".json")),
           {:ok, %{"ok" => _, "at" => _} = status} <- Jason.decode(body) do
        judge(kind, status, div(now - status["at"], 3600), max_hours)
      else
        _ -> {:error, "#{kind}: no backup yet"}
      end
    end
  end

  defp judge(kind, %{"ok" => true}, hours, max) when hours >= max,
    do: {:warning, "#{kind}: last backup #{hours} h ago"}

  defp judge(kind, %{"ok" => true}, hours, _max), do: {:ok, "#{kind}: #{hours} h ago"}
  defp judge(kind, s, _hours, _max), do: {:error, "#{kind}: last run failed (#{s["detail"]})"}

  @doc """
  Days until the TLS certificate at `:path` expires; warning under `:warn_days`. With
  `:tenants_dir`, also every tenant's certificate (`<dir>/<domain>/fullchain.pem`): one close to
  expiry means its renewal is failing, so it is named.
  """
  def certificate(opts) do
    warn = Keyword.get(opts, :warn_days, 14)

    case Keyword.get(opts, :path) do
      nil ->
        {:not_configured, "no certificate path"}

      path ->
        combine([cert_status(path, warn) | tenant_certs(Keyword.get(opts, :tenants_dir), warn)])
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the names are the tenants' domains.
  defp tenant_certs(nil, _warn), do: []

  defp tenant_certs(dir, warn) do
    {domains, others} =
      case File.ls(dir) do
        {:ok, names} ->
          Enum.split_with(names, &File.regular?(Path.join([dir, &1, "fullchain.pem"])))

        _ ->
          {[], []}
      end

    {ok, bad} =
      domains
      |> Enum.map(&{&1, cert_status(Path.join([dir, &1, "fullchain.pem"]), warn)})
      |> Enum.split_with(fn {_d, {status, _}} -> status == :ok end)

    summary =
      if domains == [],
        do: [],
        else: [{:ok, "#{length(ok)} of #{length(domains)} tenant certificates fine"}]

    summary ++
      Enum.map(bad, fn {d, {status, detail}} -> {status, "#{d}: #{detail}"} end) ++
      not_issued(others, dir)
  end

  defp not_issued(names, dir) do
    for d <- names,
        {kind, text} <- [TenantCertificate.state(d, dir)],
        kind in [:waiting, :failed],
        do: {:warning, "#{d}: no certificate yet, #{text}"}
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The path comes from the operator's configuration, never from a request.
  defp cert_status(path, warn_days) do
    with {:ok, pem} <- File.read(path),
         [{:Certificate, der, _} | _] <- :public_key.pem_decode(pem),
         {:ok, not_after} <- not_after(der) do
      days = DateTime.diff(not_after, DateTime.utc_now(), :day)

      cond do
        days < 0 -> {:error, "expired #{-days} days ago"}
        days < warn_days -> {:warning, "expires in #{days} days"}
        true -> {:ok, "expires in #{days} days"}
      end
    else
      {:error, reason} -> {:error, "cannot read #{path}: #{inspect(reason)}"}
      _ -> {:error, "no certificate in #{path}"}
    end
  end

  @doc false
  def not_after(der) do
    {:OTPCertificate, tbs, _, _} = :public_key.pkix_decode_cert(der, :otp)
    {:Validity, _from, to} = elem(tbs, 5)
    {:ok, parse_asn1_time(to)}
  rescue
    _ -> {:error, :bad_certificate}
  end

  defp parse_asn1_time({:utcTime, t}), do: parse_asn1_time({:generalTime, ~c"20" ++ t})

  defp parse_asn1_time({:generalTime, t}) do
    <<y::binary-4, mo::binary-2, d::binary-2, h::binary-2, mi::binary-2, s::binary-2, "Z">> =
      to_string(t)

    [y, mo, d, h, mi, s] = Enum.map([y, mo, d, h, mi, s], &String.to_integer/1)
    DateTime.new!(Date.new!(y, mo, d), Time.new!(h, mi, s))
  end

  @doc "Every media server's FreeSWITCH event socket (`{host, port}`, or a list) accepts a TCP connection."
  def freeswitch(opts) do
    results =
      opts |> Keyword.get(:event_socket) |> List.wrap() |> Enum.map(fn {h, p} -> tcp(h, p) end)

    errors = for {:error, m} <- results, do: m

    cond do
      results == [] -> {:not_configured, "event socket not configured"}
      errors == [] -> {:ok, Enum.map_join(results, ", ", &elem(&1, 1))}
      true -> {:error, Enum.join(errors, ", ")}
    end
  end

  @doc "nginx (TLS and the portal, the API and provisioning in front of the app) accepts connections."
  def nginx(opts) do
    case Keyword.get(opts, :address) do
      nil -> {:not_configured, "nginx not configured"}
      {host, port} -> tcp(host, port)
    end
  end

  @doc """
  The firewall helper (`qpbx-fwd`) took the last reconcile (every 60 s and on each change):
  error when it refused sets or is gone, warning when the last run is over 5 minutes old.
  """
  def firewall(_opts) do
    case QPBX.Firewall.sync_status() do
      nil ->
        {:not_configured, "not reconciled yet"}

      %{errors: [{set, reason} | _] = errors} ->
        {:error, "#{length(errors)} refused, first #{set}: #{inspect(reason)}"}

      %{at: at} ->
        age = DateTime.diff(DateTime.utc_now(), at)

        if age > 300,
          do: {:warning, "last reconciled #{div(age, 60)} min ago"},
          else: {:ok, "sets in place, #{age} s ago"}
    end
  catch
    :exit, _ -> {:error, "the firewall sync is not running"}
  end

  @doc """
  Kamailio answers over JSON-RPC (xhttp on localhost) with its shared memory: an error under
  20% or 16 MB free (TLS keeps a context per tenant certificate in every process, and OpenSSL
  works around a bug only above 10 MB free; the server's guard, `qpbx-kamailio-guard`,
  restarts Kamailio under 10 MB).
  """
  def kamailio(opts) do
    case Keyword.get(opts, :jsonrpc_url) do
      nil ->
        {:not_configured, "JSON-RPC URL not configured"}

      url ->
        body = %{jsonrpc: "2.0", method: "core.shmmem", id: 1}

        case Req.post(url, json: body, receive_timeout: 2_000, retry: false) do
          {:ok, %{status: 200, body: %{"result" => mem}}} -> shm(mem)
          {:ok, resp} -> {:error, "unexpected answer (HTTP #{resp.status})"}
          {:error, e} -> {:error, Exception.message(e)}
        end
    end
  end

  @doc false
  def shm(%{"total" => total, "free" => free}) when is_integer(total) and total > 0 do
    mb = &div(&1, 1_048_576)
    text = "#{mb.(free)} of #{mb.(total)} MB shared memory free"
    low = free * 100 < total * 20 or free < 16 * 1_048_576
    if low, do: {:error, "low: " <> text}, else: {:ok, "answering, " <> text}
  end

  def shm(_), do: {:ok, "answering"}

  @doc "Trunks: error when one is down (dispatcher or registration, `QPBX.Edge.TrunkMonitor`)."
  def trunk_registrations(_opts) do
    case QPBX.Edge.trunk_status() do
      view when view == %{} ->
        {:not_configured, "no trunks"}

      view ->
        trunks_down(view, for({_, %{up: false} = t} <- view, do: "#{t.name}: #{t.reason}"))
    end
  end

  @doc """
  Emergency calls (#60): an error naming each gap (`QPBX.Web.EmergencyWarnings`); not set up
  while there are no companies and no routes.
  """
  def emergency(opts) do
    coverage = opts[:coverage] || QPBX.Core.emergency_coverage()

    case EmergencyWarnings.list(coverage, opts[:trunks] || QPBX.Edge.trunk_status()) do
      [] when coverage.routes == [] ->
        {:not_configured, "no companies and no emergency routes"}

      [] ->
        {:ok, "#{length(coverage.routes)} routes ready"}

      warnings ->
        {:error, Enum.map_join(warnings, " ", &EmergencyWarnings.text/1)}
    end
  end

  defp trunks_down(view, []), do: {:ok, "#{map_size(view)} up"}
  defp trunks_down(_view, down), do: {:error, Enum.join(down, "; ")}

  defp tcp(host, port) do
    case :gen_tcp.connect(String.to_charlist(host), port, [:binary, active: false], 2_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        {:ok, "#{host}:#{port} reachable"}

      {:error, reason} ->
        {:error, "#{host}:#{port} #{:inet.format_error(reason)}"}
    end
  end

  @srv [{"_sips._tcp", 5061}, {"_sip._tcp", 5060}, {"_sip._udp", 5060}]

  @doc """
  In a cell with two edges, the SRV records of its SIP proxy name (`sip.<base domain>`, what a
  phone set up by hand is given): SIP over TLS, TCP and UDP each list every edge (`:edges`, as
  phones reach them: names or addresses, site A's first) on its port, site A's preferred (the
  lower priority). A warning names what is missing. Not set up on a single server.
  """
  def sip_dns(opts) do
    case {opts[:name], opts[:edges] || []} do
      {name, [_, _ | _] = edges} when is_binary(name) ->
        lookup = opts[:lookup] || (&:inet_res.lookup(String.to_charlist(&1), :in, :srv))
        resolve = opts[:resolve] || (&resolve/1)
        problems = Enum.flat_map(@srv, &srv_problems(&1, name, edges, lookup, resolve))

        if problems == [],
          do: {:ok, "#{name}: every edge listed"},
          else: {:warning, Enum.join(problems, "; ")}

      _ ->
        {:not_configured, "one edge"}
    end
  end

  defp srv_problems({service, port}, name, edges, lookup, resolve) do
    records = lookup.("#{service}.#{name}")

    # Each edge's priority in this record set (nil when it is not there on the right port).
    prios = for edge <- edges, do: Enum.find_value(records, &prio_of(&1, edge, port, resolve))

    missing =
      for {edge, nil} <- Enum.zip(edges, prios), do: "#{service}.#{name}: no #{edge}:#{port}"

    [first | rest] = prios

    if missing == [] and Enum.any?(rest, &(&1 <= first)),
      do: ["#{service}.#{name}: #{hd(edges)} not preferred"],
      else: missing
  end

  defp prio_of({prio, _weight, port, target}, edge, port, resolve) do
    target = to_string(target)
    if edge in [target | resolve.(target)], do: prio
  end

  defp prio_of(_record, _edge, _port, _resolve), do: nil

  defp resolve(host) do
    case :inet.getaddrs(String.to_charlist(host), :inet) do
      {:ok, ips} -> Enum.map(ips, &to_string(:inet.ntoa(&1)))
      _ -> []
    end
  end

  @order [:ok, :not_configured, :warning, :error]
  @doc "The worst of several statuses."
  def worst([]), do: :ok
  def worst(statuses), do: Enum.max_by(statuses, &Enum.find_index(@order, fn s -> s == &1 end))
end
