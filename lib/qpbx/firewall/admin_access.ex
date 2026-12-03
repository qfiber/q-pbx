defmodule QPBX.Firewall.AdminAccess do
  @moduledoc """
  Who may reach the platform administration (its pages, its login and platform API keys), from
  the platform entries with scope `admin`. Without any admin allow entry, everyone (as before);
  with one, only addresses inside an admin or `all` allow entry. Admin block entries refuse an
  address either way; an allow entry wins over a block, as everywhere in the firewall.
  """
  alias QPBX.Firewall.CIDR

  @spec allowed?(:inet.ip_address(), [map()]) :: boolean()
  def allowed?(ip, entries) do
    platform = Enum.filter(entries, &(&1.level == "platform"))
    restricted? = Enum.any?(platform, &(&1.kind == "allow" and &1.scope == "admin"))

    cond do
      inside?(platform, ip, "allow", ["admin", "all"]) -> true
      inside?(platform, ip, "block", ["admin"]) -> false
      true -> not restricted?
    end
  end

  defp inside?(entries, ip, kind, scopes),
    do:
      Enum.any?(
        entries,
        &(&1.kind == kind and &1.scope in scopes and CIDR.contains?(&1.cidr, ip))
      )
end
