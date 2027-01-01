defmodule QPBX.Release do
  @moduledoc """
  Commands for the release CLI, run with `bin/qpbx eval`. They start only the database and the
  vault, never the web server, so they work next to a running node.

      bin/qpbx eval 'QPBX.Release.migrate()'
      bin/qpbx eval 'QPBX.Release.create_platform_admin("ops@example.com", "Ops")'
      bin/qpbx eval 'QPBX.Release.setup_link("user@example.com")'
  """
  use Boundary,
    top_level?: true,
    deps: [
      QPBX.Repo,
      QPBX.Core,
      QPBX.Directory,
      QPBX.Firewall,
      QPBX.Web,
      QPBX.Migration,
      QPBX.Moves,
      QPBX.Notify,
      QPBX.Storage,
      QPBX.Telephony
    ]

  alias QPBX.Core.KeyProvider

  @app :qpbx
  @actor {:system, "cli"}
  @on_directory "this account is on the directory of the cells: run this there"

  @doc """
  Runs migrations. In production they connect as the schema owner
  (`MIGRATION_DATABASE_URL`, from the root-only `/etc/qpbx/migrate.env` that only `qpbx migrate`
  reads); the app itself connects as a role without schema rights.
  """
  def migrate do
    load()
    as_owner()

    for repo <- Application.fetch_env!(@app, :ecto_repos),
        do: {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
  end

  @doc """
  The installer's first administrator: created with their setup link printed when no account
  has the address yet; otherwise prints `exists` and issues nothing (a run again must not hand
  out a working link to an account that is set up).
  """
  def first_platform_admin(email, name) do
    with_db(fn ->
      case QPBX.Core.find_account_by_email(email) do
        nil -> create_platform_admin(email, name)
        # The directory's, who has no password here.
        %{from_directory: true} -> create_platform_admin(email, name)
        _ -> IO.puts("exists")
      end
    end)
  end

  @doc "Creates a platform admin and prints their setup link."
  def create_platform_admin(email, name) do
    with_db(fn ->
      case QPBX.Core.create_platform_admin(%{email: email, name: name}, @actor) do
        {:ok, admin} -> print_link(admin)
        {:error, cs} -> fail(inspect(cs.errors))
      end
    end)
  end

  @doc """
  Adds management IPs (platform allow, scope ssh) if the database has none yet. Run by the
  Ansible role after install with the inventory's management IPs, so the first sync never
  removes the SSH access the base ruleset was seeded with.
  """
  def seed_management_ips(cidrs) when is_list(cidrs) do
    with_db(fn ->
      existing = QPBX.Firewall.list_entries(level: "platform")

      if Enum.any?(existing, &QPBX.Firewall.Entry.management?/1),
        do: IO.puts("management IPs already present; nothing to do"),
        else: Enum.each(cidrs, &add_management_ip/1)
    end)
  end

  defp add_management_ip(cidr) do
    attrs = %{
      level: "platform",
      kind: "allow",
      scope: "ssh",
      cidr: cidr,
      reason: "management IP from Ansible inventory"
    }

    case QPBX.Firewall.create_entry(attrs, {:system, "ansible"}) do
      {:ok, e} -> IO.puts("added #{e.cidr}")
      {:error, cs} -> fail("#{cidr}: #{inspect(cs.errors)}")
    end
  end

  @doc """
  Wraps the current local master key (`QPBX_CLOAK_KEY`) with the key service named by
  `QPBX_KEY_PROVIDER` and its settings (`QPBX.Core.KeyProvider.from_env/1`), checks it unwraps
  again, and prints the blob for the server to keep in place of the plain key. Data stays
  readable: the key itself does not change.
  """
  def wrap_master_key do
    load()
    {:ok, _} = Application.ensure_all_started(:req)
    opts = KeyProvider.from_env()
    key = Base.decode64!(System.fetch_env!("QPBX_CLOAK_KEY"))

    with {:ok, blob} <- KeyProvider.wrap(key, opts),
         {:ok, ^key} <- KeyProvider.unwrap(blob, opts) do
      IO.puts(blob)
    else
      {:ok, _} -> fail("the key service gave back another key")
      {:error, reason} -> fail("the key service refused: #{inspect(reason)}")
    end
  end

  @doc "Ends every session of the platform admin or tenant user with this email (CLI revocation)."
  def revoke_sessions(email) do
    with_db(fn ->
      case QPBX.Core.find_account_by_email(email) do
        nil ->
          fail("no account with email #{email}")

        account ->
          {:ok, n} = QPBX.Core.revoke_sessions(account, @actor)
          IO.puts("ended #{n} sessions")
      end
    end)
  end

  @doc """
  The platform's country and time zone on a new server (the installer's answers, or the
  inventory's `qpbx_country` and `qpbx_timezone`; empty leaves it to the portal). `country`: a
  listed one's two letters, else a calling code; other letters set nothing (the portal asks).
  What is set already stays.
  """
  def first_settings(country, timezone) do
    with_db(fn ->
      rule = QPBX.Core.number_rule(%QPBX.Core.Scope{kind: :platform})
      if country != "" and rule.country_code == nil, do: first_country(country)

      if timezone != "" and QPBX.Core.platform_settings().default_timezone == nil,
        do:
          %{default_timezone: timezone}
          |> QPBX.Core.update_platform_settings(@actor)
          |> saved("time zone #{timezone}")
    end)
  end

  defp first_country(country) do
    calling_code = if country =~ ~r/\A\d+\z/, do: %{country_code: country}

    case QPBX.Core.number_format_of(country) || calling_code do
      nil ->
        IO.puts("#{country} is not a country listed here: set it in the portal")

      format ->
        %QPBX.Core.Scope{kind: :platform}
        |> QPBX.Core.put_number_rule(format, @actor)
        |> saved("country #{country}")
    end
  end

  defp saved({:ok, _}, what), do: IO.puts("set #{what}")

  defp saved({:error, :directory}, what),
    do: IO.puts("#{what}: the directory of the cells sets it")

  defp saved({:error, cs}, what), do: fail("#{what}: #{inspect(cs.errors)}")

  ## Upgrades (`qpbx upgrade`, `qpbx-upgrade` in the app role)

  @doc "Prints the automatic update setting and its hour: `all 3`."
  def auto_update do
    with_db(fn ->
      s = QPBX.Core.platform_settings()
      IO.puts("#{s.auto_update} #{s.auto_update_hour}")
    end)
  end

  @doc "Sets automatic updates (`off`, `notify`, `security`, `all`) and their hour (the installer)."
  def set_auto_update(mode, hour) do
    with_db(fn ->
      case QPBX.Core.update_platform_settings(
             %{auto_update: mode, auto_update_hour: hour},
             @actor
           ) do
        {:ok, _} -> :ok
        {:error, cs} -> fail(inspect(cs.errors))
      end
    end)
  end

  @doc "Fails (exit 1) while a database migration is not applied (the upgrade's health check)."
  def check_migrations do
    load()

    # As the app's own role: `qpbx eval` has no owner password, and only the owner may create
    # the migrations table, so it is only read.
    {:ok, pending, _} =
      Ecto.Migrator.with_repo(QPBX.Repo, fn repo ->
        repo
        |> Ecto.Migrator.migrations([Ecto.Migrator.migrations_path(repo)],
          skip_table_creation: true
        )
        |> Enum.count(fn {state, _, _} -> state != :up end)
      end)

    if pending > 0, do: fail("#{pending} migrations not applied")
  end

  @doc """
  In the running app (`qpbx rpc`): an upgrade failed and was rolled back (`upgrade_failed`,
  `release_available` is notice that `version` is out). `qpbx rpc 'QPBX.Release.upgrade_alert(...)'`.
  """
  def upgrade_alert("upgrade_failed", version, message) do
    {:ok, _} =
      QPBX.Notify.raise_alert(%{
        kind: "upgrade_failed",
        key: "upgrade_failed",
        title: "Upgrade to #{version} failed and was rolled back",
        message: message
      })

    :ok
  end

  def upgrade_alert("release_available", version, message) do
    {:ok, _} =
      QPBX.Notify.raise_alert(%{
        kind: "release_available",
        key: "release_available:" <> version,
        title: "Q-PBX #{version} is available",
        message: message
      })

    :ok
  end

  @doc "In the running app: an upgrade to `version` passed; resolves the upgrade alerts."
  def upgrade_done(version) do
    QPBX.Notify.resolve_alert_key(nil, "upgrade_failed")
    QPBX.Notify.resolve_alert_key(nil, "release_available:" <> version)
    :ok
  end

  @doc """
  In the running app (`bin/qpbx rpc`): drains a media server (`true`: its calls go on, no new
  ones reach it) or puts it back (`false`), then prints every media server.
  """
  def media_drain(host, draining?) do
    with :ok <- QPBX.Telephony.drain_media(host, draining?, {:system, "qpbx rpc"}),
         do: media_servers()
  end

  @doc """
  Prints the backups set up in the portal as one JSON line (keys and password included), for
  the root command `qpbx-backup-config portal`; fails when none are saved.
  """
  def backup_settings do
    with_db(fn ->
      case QPBX.Repo.get(QPBX.Core.BackupSettings, true) do
        nil -> fail("no backups set up in the portal")
        s -> s |> QPBX.Core.BackupSettings.to_config() |> Jason.encode!() |> IO.puts()
      end
    end)
  end

  @doc "Prints where this server's own logs go as one JSON line, for the root command `qpbx-log-export`."
  def log_export_settings do
    with_db(fn ->
      s = QPBX.Core.platform_settings()

      %{
        on: s.syslog_server_logs,
        host: s.syslog_host,
        port: QPBX.Core.PlatformSettings.syslog_port(s),
        transport: s.syslog_transport,
        ca_pem: s.syslog_ca_pem
      }
      |> Jason.encode!()
      |> IO.puts()
    end)
  end

  @doc "In the running app (`bin/qpbx rpc`): prints each media server, drained, connected."
  def media_servers do
    for m <- QPBX.Telephony.media_servers() do
      IO.puts(
        "#{m.host}\t#{if m.draining, do: "drained", else: "active"}\t" <>
          if(m.connected, do: "connected", else: "not connected")
      )
    end

    :ok
  end

  @doc """
  Prints every address of companies and resellers, one per line (for their certificates); after one that comes from another
  cell that cell's host, which passes the certificate authority's question on while the address leads there.
  """
  def list_sip_domains do
    with_db(fn ->
      coming = QPBX.Moves.coming_domains()

      for d <- Enum.uniq(QPBX.Core.certificate_domains() ++ Map.keys(coming)),
          do: IO.puts(String.trim_trailing("#{d} #{coming[d]}"))

      :ok
    end)
  end

  @doc "Prints a fresh setup link for an existing platform admin or tenant user (email)."
  def setup_link(email) do
    with_db(fn ->
      case QPBX.Core.find_account_by_email(email) do
        nil -> fail("no account with email #{email}")
        account -> print_link(account)
      end
    end)
  end

  @doc """
  Removes two-factor authentication (app, recovery codes and passkeys) from an account (email):
  it sets two-factor up again at its next sign-in.
  """
  def reset_two_factor(email) do
    with_db(fn ->
      with %{} = account <- QPBX.Core.find_account_by_email(email),
           {:ok, _} <- QPBX.Core.reset_totp(account, @actor) do
        IO.puts("two-factor removed from #{email}; it is set up again at the next sign-in")
      else
        nil -> fail("no account with email #{email}")
        {:error, :directory_account} -> fail(@on_directory)
        {:error, reason} -> fail(inspect(reason))
      end
    end)
  end

  @doc "Lifts the portal's sign-in block on an address (blocked after failed sign-ins)."
  def unblock_sign_in(ip) do
    with_db(fn ->
      with {:ok, addr} <- QPBX.Core.IP.parse(ip),
           :ok <- QPBX.Core.login_unblock(addr) do
        {:ok, _} = QPBX.Core.audit(@actor, "login.unblocked", nil, %{ip: ip})
        IO.puts("sign-in from #{ip} unblocked")
      else
        :error -> fail("#{ip} is not an address")
        {:error, :not_found} -> fail("#{ip} is not blocked")
      end
    end)
  end

  defp print_link(account) do
    case QPBX.Core.issue_setup_link(account, @actor) do
      {:ok, token} -> IO.puts(QPBX.Web.setup_url(account, token))
      {:error, :directory_account} -> fail(@on_directory)
    end
  end

  @spec fail(String.t()) :: no_return()
  defp fail(message) do
    IO.puts(:stderr, "error: " <> message)
    System.halt(1)
  end

  # Outside a running node (bin/qpbx eval): start only what the commands need. Firewall changes
  # made here reach nftables through the live node's 60 s reconcile.
  defp with_db(fun) do
    load()
    # plug_crypto: its key cache (an ETS table) is needed to sign setup links.
    # req: the vault may fetch its key from AWS KMS.
    {:ok, _} = Application.ensure_all_started([:cloak_ecto, :phoenix_pubsub, :plug_crypto, :req])

    case Supervisor.start_link([], strategy: :one_for_one, name: QPBX.Release.Sup) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    {:ok, _, _} =
      Ecto.Migrator.with_repo(QPBX.Repo, fn _repo ->
        Enum.each([QPBX.Core.Vault, {Phoenix.PubSub, name: QPBX.PubSub}], &start_child/1)

        fun.()
      end)
  end

  defp start_child(child) do
    case Supervisor.start_child(QPBX.Release.Sup, child) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end
  end

  defp load, do: Application.load(@app)

  # Only this short-lived process connects as the schema owner; with_repo/3 does not take
  # connection options, so the repo's configuration is changed here.
  defp as_owner do
    if url = System.get_env("MIGRATION_DATABASE_URL") do
      config = Application.get_env(@app, QPBX.Repo, [])
      Application.put_env(@app, QPBX.Repo, Keyword.put(config, :url, url))
    end
  end

  @doc """
  Files kept on this server moved to the S3 store, after it became the backend (`qpbx cluster`
  runs it): `bin/qpbx rpc 'QPBX.Release.files_to_s3()'` prints how many.
  """
  def files_to_s3 do
    %{moved: moved, failed: failed} = QPBX.Storage.move_to_s3()
    IO.puts("moved: #{moved}, failed: #{failed}")
  end

  @doc """
  Imports a FreePBX backup into the tenant with `slug` (`QPBX.Migration`), printing what carries
  over; with `apply` false (the default) it only says what would happen. Run it in the running
  app, which stores the audio and tells call control: `bin/qpbx rpc
  'QPBX.Release.freepbx_import("acme", "/var/lib/qpbx/import/backup.tar.gz")'`, then again with
  `, true`. The file must be readable by the app's user.
  """
  defdelegate freepbx_import(slug, path, apply \\ false, only \\ nil), to: QPBX.Release.Import

  @doc """
  The same for a FusionPBX export of one domain (`priv/migration/fusionpbx-export.sh`):
  `bin/qpbx rpc 'QPBX.Release.fusionpbx_import("acme", "/var/lib/qpbx/import/export.tar.gz")'`.
  """
  defdelegate fusionpbx_import(slug, path, apply \\ false, only \\ nil), to: QPBX.Release.Import

  @doc """
  The same for a 3CX version 20 backup made without a password:
  `bin/qpbx rpc 'QPBX.Release.threecx_import("acme", "/var/lib/qpbx/import/backup.zip")'`.
  """
  defdelegate threecx_import(slug, path, apply \\ false, only \\ nil), to: QPBX.Release.Import

  @doc """
  On the directory (`docs/DIRECTORY.md`): invites a cell and prints its token, shown once:
  `bin/qpbx rpc 'QPBX.Release.directory_invite("cell-1", "https://cell-1.example.com")'`.
  The name of a removed cell only with `:same_cell` after the address, when it is that cell: its first
  comparison frees the names it no longer has. With `:first_cell` instead an existing installation that hands up its
  plans, settings and resellers to this new directory when it joins (`docs/DIRECTORY.md`).
  """
  defdelegate directory_invite(name, address, same \\ nil),
    to: QPBX.Release.Directory,
    as: :invite

  @doc """
  On the directory (`bin/qpbx rpc`): prints each cell, invited, joined or removed, how many names it
  holds and when it was last seen.
  """
  defdelegate directory_cells(), to: QPBX.Release.Directory, as: :cells

  @doc """
  On the directory (`bin/qpbx rpc`): removes a cell; its certificate stops working at once. Its names
  stay taken: `directory_invite/3` with the same name and `:same_cell` gives them back to it when it joins.
  """
  defdelegate directory_remove(name), to: QPBX.Release.Directory, as: :remove

  @doc "On the directory (`bin/qpbx rpc`): frees the names of a removed cell, which is gone for good."
  defdelegate directory_release(name), to: QPBX.Release.Directory, as: :release

  @doc """
  On the directory: prints its authority's certificate (PEM), made if there is none yet, never its
  key; Ansible gives it to nginx: `bin/qpbx eval 'QPBX.Release.directory_authority()'`.
  """
  def directory_authority, do: print_on_directory(&QPBX.Directory.authority_certificate/0)

  @doc """
  On the directory: prints a new certificate and its key for its nginx, by which the cells know it;
  Ansible runs it when there is none: `bin/qpbx eval 'QPBX.Release.directory_front_certificate()'`.
  """
  def directory_front_certificate, do: print_on_directory(&QPBX.Directory.front_certificate/0)

  defp print_on_directory(pem) do
    with_db(fn ->
      if why = QPBX.Directory.not_the_directory(), do: fail(why), else: IO.write(pem.())
    end)
  end

  @doc """
  On a cell: joins the directory with the token it printed, asked for or read from standard input:
  `bin/qpbx rpc 'QPBX.Release.directory_join("https://directory.example.com")'`. With the token of a first cell it shows
  what it will hand up and asks for a yes; `:yes` after the address, in a script, gives it. Cut off, run it again: it goes on
  without a token.
  """
  defdelegate directory_join(address, answer \\ nil), to: QPBX.Release.Directory, as: :join

  @doc """
  On a cell (`bin/qpbx rpc`): leaves its directory, also one that is lost or has removed the cell. What was
  copied from it is the cell's own from then on; no name is freed or changed.
  """
  defdelegate directory_leave(), to: QPBX.Release.Directory, as: :leave

  @doc "On a cell (`bin/qpbx rpc`): prints its directory, the last success and the last error."
  defdelegate directory_status(), to: QPBX.Release.Directory, as: :status
end
