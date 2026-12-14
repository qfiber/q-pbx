defmodule QPBX.Web.EmergencyWarnings do
  @moduledoc """
  What could stop emergency calls, for platform admins (#60): a country companies are in with no
  emergency route; an emergency route whose trunk is switched off, deleted, or down (the trunk
  monitor, `QPBX.Edge.trunk_status/0`). The platform dashboard, the numbering page and the
  `emergency` health check (whose alert reaches platform admins) show the same list.

  shortcut: no warning yet for a trunk that sends no location while its companies have
  locations; it comes with the location sent with the call (E-3, #61) and carrier addresses
  (E-4, #62).
  """
  use Gettext, backend: QPBX.Web.Gettext
  alias QPBX.{Core, Edge}

  @type warning ::
          {:no_routes, String.t()}
          | {:trunk_off, map()}
          | {:trunk_down, map(), String.t() | nil}

  @doc "The warnings: from Core's emergency coverage and the trunks' up/down view."
  @spec list(map(), map()) :: [warning()]
  def list(coverage \\ Core.emergency_coverage(), trunks \\ Edge.trunk_status()) do
    Enum.map(coverage.uncovered, &{:no_routes, &1}) ++
      Enum.flat_map(coverage.routes, &route(&1, trunks))
  end

  defp route(%{trunk_enabled: false} = r, _trunks), do: [{:trunk_off, r}]

  defp route(r, trunks) do
    case trunks[r.trunk_id] do
      %{up: false} = t -> [{:trunk_down, r, t[:reason]}]
      _ -> []
    end
  end

  @doc "A warning in words (the reader's language)."
  @spec text(warning()) :: String.t()
  def text({:no_routes, cc}),
    do:
      gettext(
        "Companies in country +%{cc} have no emergency route: their emergency calls cannot go out.",
        cc: cc
      )

  def text({:trunk_off, r}),
    do:
      gettext(
        "Emergency number %{number} (+%{cc}) goes through trunk %{trunk}, which is switched off or deleted.",
        number: r.number,
        cc: r.country_code,
        trunk: r.trunk_name || "?"
      )

  def text({:trunk_down, r, reason}),
    do:
      gettext(
        "Emergency number %{number} (+%{cc}) goes through trunk %{trunk}, which is down (%{reason}).",
        number: r.number,
        cc: r.country_code,
        trunk: r.trunk_name || "?",
        reason: reason || gettext("not answering")
      )
end
