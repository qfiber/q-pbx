defmodule QPBX.Firewall do
  @moduledoc """
  Public API of the firewall area: allow and block lists applied to nftables through `qpbx-fwd`.
  See `lib/qpbx/firewall/README.md`.
  """
  use Boundary, deps: [QPBX.Repo, QPBX.Core, QPBX.Events], exports: [Entry, Sync]

  alias QPBX.Core.IP
  alias QPBX.Events
  alias QPBX.Events.FirewallChanged
  alias QPBX.Firewall.{AdminAccess, Entry, Sets, Store, Sync}

  defdelegate list_entries(opts \\ []), to: Store, as: :list
  defdelegate get_entry!(id), to: Store, as: :get!

  def change_entry(attrs \\ %{}), do: Entry.changeset(%Entry{}, attrs)

  @doc "Whether a company's entries, written here from another cell, are such as a company may add."
  @spec tenant_entries_valid?(String.t()) :: boolean()
  def tenant_entries_valid?(tenant_id), do: Enum.all?(Store.list(tenant_id: tenant_id), &valid?/1)

  # One that ran out is none any more, and no reason to refuse.
  defp valid?(%{cidr: cidr, family: family} = entry) do
    attrs = Map.take(entry, ~w(level tenant_id kind scope cidr reason)a)
    cs = Entry.changeset(%Entry{}, attrs)
    cs.valid? and match?(%{cidr: ^cidr, family: ^family}, cs.changes)
  end

  @doc """
  Adds an entry (audited) and tells every node to apply it. With `client_ip` (the address of the
  person making the change), refuses `{:error, :admin_lockout}` when that address could no
  longer reach the platform administration afterwards.
  """
  def create_entry(attrs, actor, client_ip \\ nil),
    do: Store.create(attrs, actor, client_ip) |> notify("create")

  @doc """
  Removes an entry (audited). Refuses `{:error, :last_management_entry}`, and with `client_ip`
  `{:error, :admin_lockout}` as `create_entry/3` does.
  """
  def delete_entry(%Entry{} = entry, actor, client_ip \\ nil),
    do: Store.delete(entry, actor, client_ip) |> notify("delete")

  @doc """
  Whether `ip` may reach the platform administration (pages, login, platform API keys): see
  `QPBX.Firewall.AdminAccess`. Everyone while no platform allow entry has scope `admin`.
  """
  def admin_allowed?(ip) when is_tuple(ip), do: AdminAccess.allowed?(ip, Store.active_entries())

  @doc """
  Whether `ip` is on the platform allowlist for `scope` ("ssh", "sip", "https" or "mail"), directly
  or through an "all" entry. Scope "login" (never blocked by the sign-in limits) only matches
  "login" entries: "all" does not imply it.
  """
  def allowlisted?(ip, scope) when is_tuple(ip) do
    scopes = if scope == "login", do: ["login"], else: [scope, "all"]

    Store.active_entries()
    |> Enum.any?(fn e ->
      e.level == "platform" and e.kind == "allow" and e.scope in scopes and
        IP.in_cidr?(ip, e.cidr)
    end)
  end

  @doc """
  Blocks SIP from one address for `seconds` (automatic bans from the edge). Never blocks an
  address on the platform SIP allowlist, nor an office IP of `office_tenant_id` (the tenant the
  failed logins were for, when known): returns `{:ok, :allowlisted}` or `{:ok, :office_ip}`
  instead. Another tenant's office IP is blocked like any address. Extends an existing ban.
  Broadcasts `FirewallChanged`.
  """
  def ban(ip, reason, seconds, actor, office_tenant_id \\ nil)
      when is_binary(ip) and seconds > 0 do
    case IP.parse(ip) do
      {:ok, tuple} ->
        if office_ip?(tuple, office_tenant_id),
          do: {:ok, :office_ip},
          else: block(ip, "sip", reason, seconds, actor)

      _ ->
        {:error, :invalid_address}
    end
  end

  @doc """
  Blocks one address for `scope` ("sip", "mail" or "https") for `seconds`, as an automatic entry
  ("auto: ..."). `{:ok, :allowlisted}` when it is on the platform allowlist for that scope. Extends
  an existing block. Broadcasts `FirewallChanged`.
  """
  def block(ip, scope, reason, seconds, actor) when is_binary(ip) and seconds > 0 do
    with {:ok, tuple} <- IP.parse(ip),
         {:ok, canonical, _fam, _len} <- IP.parse_cidr(ip) do
      if allowlisted?(tuple, scope),
        do: {:ok, :allowlisted},
        else: canonical |> Store.ban(scope, reason, until(seconds), actor) |> notify("ban")
    else
      _ -> {:error, :invalid_address}
    end
  end

  @doc "Removes the automatic SIP block of an address (a lifted ban); manual entries stay."
  def unban(ip, actor) when is_binary(ip) do
    with {:ok, canonical, _, _} <- IP.parse_cidr(ip) do
      deleted =
        for e <- Store.list(level: "platform"),
            e.kind == "block" and e.scope == "sip" and e.cidr == canonical and
              String.starts_with?(e.reason, "auto: "),
            do: Store.delete(e, actor)

      if deleted != [], do: notify({:ok, nil}, "unban")
      :ok
    end
  end

  defp until(seconds),
    do: DateTime.utc_now() |> DateTime.add(seconds) |> DateTime.truncate(:second)

  @doc "Whether `ip` is inside an office IP entry of the tenant `tenant_id` (nil: never)."
  def office_ip?(_ip, nil), do: false

  def office_ip?(ip, tenant_id) when is_tuple(ip) do
    Store.active_entries()
    |> Enum.any?(
      &(&1.level == "tenant" and &1.tenant_id == tenant_id and &1.kind == "allow" and
          IP.in_cidr?(ip, &1.cidr))
    )
  end

  @doc "Reconciles this node now; returns `%{at, errors, skipped}`."
  defdelegate sync_now(), to: Sync, as: :run_now
  defdelegate sync_status(), to: Sync, as: :status

  @doc "The `-sets` flag value for `qpbx-fwd` (used by the Ansible role)."
  defdelegate helper_sets_flag(), to: Sets, as: :flag

  defp notify({:ok, _} = ok, reason) do
    Events.publish(%FirewallChanged{at: DateTime.utc_now(), reason: reason})
    ok
  end

  defp notify(error, _reason), do: error
end
