defmodule QPBX.Web.EmergencyWarnings do
  @moduledoc """
  What could stop emergency calls, for platform admins (#60): a country companies are in with no
  emergency route; an emergency route whose trunk is switched off, deleted, or down (the trunk
  monitor, `QPBX.Edge.trunk_status/0`). The platform dashboard, the numbering page and the
  `emergency` health check (whose alert reaches platform admins) show the same list.

  A company number (extension, group and so on) that is also an emergency number of its country,
  made before the route: its phones reach the emergency service instead.

  The caller's location: a route whose trunk sends none while companies of its country have
  locations (#61), or whose carrier keeps addresses by number while some of their numbers have
  none (#62).
  """
  use Gettext, backend: QPBX.Web.Gettext
  alias QPBX.{Core, Edge}

  @type warning ::
          {:no_routes, String.t()}
          | {:trunk_off, map()}
          | {:trunk_down, map(), String.t() | nil}
          | {:no_location_sent, map()}
          | {:numbers_unaddressed, map(), pos_integer()}
          | {:inside_number, String.t(), [String.t()]}

  @doc "The warnings: from Core's emergency coverage and the trunks' up/down view."
  @spec list(map(), map()) :: [warning()]
  def list(coverage \\ Core.emergency_coverage(), trunks \\ Edge.trunk_status()) do
    Enum.map(coverage.uncovered, &{:no_routes, &1}) ++
      Enum.flat_map(coverage.routes, &(route(&1, trunks) ++ location(&1, coverage))) ++
      for(c <- Map.get(coverage, :clashes, []), do: {:inside_number, c.tenant, c.numbers})
  end

  defp route(%{trunk_enabled: false} = r, _trunks), do: [{:trunk_off, r}]

  defp route(r, trunks) do
    case trunks[r.trunk_id] do
      %{up: false} = t -> [{:trunk_down, r, t[:reason]}]
      _ -> []
    end
  end

  # The caller's location (#61, #62): companies of the route's country have locations its trunk
  # never sends, or numbers the carrier keeps no address for.
  defp location(%{trunk_enabled: false}, _coverage), do: []

  defp location(%{trunk_location: "none"} = r, coverage),
    do: if(r.country_code in coverage.located, do: [{:no_location_sent, r}], else: [])

  defp location(%{trunk_location: "by_number"} = r, coverage) do
    case coverage.unaddressed[r.country_code] do
      n when is_integer(n) and n > 0 -> [{:numbers_unaddressed, r, n}]
      _ -> []
    end
  end

  defp location(_r, _coverage), do: []

  @doc "A warning in words (the reader's language)."
  @spec text(warning()) :: String.t()
  def text({:no_location_sent, r}),
    do:
      gettext(
        "Emergency number %{number} (+%{cc}) goes through trunk %{trunk}, which sends no location, though companies there have locations: set how the trunk carries it.",
        number: r.number,
        cc: r.country_code,
        trunk: r.trunk_name || "?"
      )

  def text({:numbers_unaddressed, r, n}),
    do:
      ngettext(
        "Trunk %{trunk}'s carrier keeps an address for each number (emergency number %{number}, +%{cc}), but %{count} company number has none: give it a location with that call-back number, or the company a default.",
        "Trunk %{trunk}'s carrier keeps an address for each number (emergency number %{number}, +%{cc}), but %{count} company numbers have none: give them a location with that call-back number, or their companies a default.",
        n,
        number: r.number,
        cc: r.country_code,
        trunk: r.trunk_name || "?"
      )

  def text({:inside_number, tenant, numbers}),
    do:
      gettext(
        "Company %{company} has %{numbers} inside, also an emergency number of its country: its phones dialling it reach the emergency service. Give it another number.",
        company: tenant,
        numbers: Enum.join(numbers, ", ")
      )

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
