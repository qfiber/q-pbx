defmodule QPBX.Migration.Import.RouteLimits do
  @moduledoc """
  What limits an outbound route of the backup, carried onto its dial rules (#88), for
  `QPBX.Migration.Import.DialRules`:

    * its time group: a time condition of its own ("<route> hours"), the rules holding while it
      is open;
    * its PINs (route password, PIN sets): the rules' PINs, named after the set;
    * a pattern's caller ID match: rules for the extensions whose numbers it matches, instead of
      everyone;
    * digits a pattern prepends: on the company's route carrying those numbers (its digits to
      take off and add), when that route sends numbers as they are.
  """
  import QPBX.Migration.Import, only: [errors: 1]

  alias QPBX.Core
  alias QPBX.Core.{DialPattern, DialRule, Numbers}
  alias QPBX.Migration.Import.Routing

  @doc "The route's time condition: `{st, id | :planned | nil, notes}`."
  def time(st, %{time_group: false}), do: {st, nil, []}

  def time(st, %{times: []} = r),
    do: {st, nil, ["its time group #{r.name} has no times: allowed at all hours"]}

  def time(st, r) do
    name = String.slice("#{r.name} hours", 0, 80)
    {rules, notes} = Routing.rules(r.times)
    existing = Core.list_time_conditions(st.scope)

    case Enum.find(existing, &(&1.name == name)) do
      %{id: id} ->
        {st, id, notes}

      nil when not st.apply ->
        {st, :planned, notes}

      nil ->
        code = Enum.find(1..99, &(&1 not in Enum.map(existing, fn tc -> tc.code end)))
        attrs = %{name: name, code: code, rules: rules}

        case Core.create_time_condition(st.scope, attrs, st.actor) do
          {:ok, tc} -> {%{st | created: [tc.id | st.created]}, tc.id, notes}
          {:error, e} -> {st, nil, ["its times: #{errors(e)}: allowed at all hours"]}
        end
    end
  end

  @doc "The route's PINs as a rule's (`[%{name, pin}]`) and notes on any left out."
  def pins(st, %{pins: pins}) do
    numbered =
      pins
      |> Enum.group_by(& &1.set)
      |> Enum.flat_map(fn {set, list} ->
        list
        |> Enum.with_index(1)
        |> Enum.map(fn {p, n} -> {String.slice("#{set || "Route PIN"} #{n}", 0, 40), p.pin} end)
      end)

    Enum.reduce(numbered, {[], []}, fn {name, pin}, {ok, notes} ->
      if pin_ok?(st, name, pin),
        do: {ok ++ [%{name: name, pin: pin}], notes},
        else: {ok, notes ++ ["PIN #{name} is too short or too easy to guess here: left out"]}
    end)
  end

  def pins(_st, _r), do: {[], []}

  # Core's own check of one PIN (length, not too easy to guess).
  defp pin_ok?(st, name, pin) do
    attrs = %{pattern: "+.", action: "allow", pins: [%{name: name, pin: pin}]}
    Core.change_dial_rule(%DialRule{tenant_id: st.scope.tenant_id}, attrs, st.rule).valid?
  end

  @doc """
  Who a pattern's rule is for: `[{target_type, target_id}]` (`{"extension", :planned}` in a dry
  run) and notes. A caller ID match takes the extensions whose numbers it matches.
  """
  def targets(_st, %{cid: nil}), do: {[{"tenant", nil}], []}

  def targets(st, %{cid: cid} = p) do
    with {:ok, re} <- asterisk_regex(cid),
         [_ | _] = found <-
           for({n, id} <- st.ids.extension, Regex.match?(re, n), do: {"extension", id}) do
      {found, []}
    else
      [] -> {[], ["#{p.pass} only for callers #{cid}: no extension matches, left out"]}
      {:error, _} -> {[], ["#{p.pass} only for callers #{cid}: not a pattern, left out"]}
    end
  end

  # An Asterisk pattern (`_1XX`, `_NXX.`, a plain number) as a regex.
  # Only digit classes pass through as they are; anything else from the backup is escaped.
  # sobelow_skip ["DOS.Regex"]
  defp asterisk_regex("_" <> pattern) do
    body =
      ~r/\[[0-9-]+\]|./u
      |> Regex.scan(pattern)
      |> Enum.map_join(fn
        ["X"] -> "[0-9]"
        ["N"] -> "[2-9]"
        ["Z"] -> "[1-9]"
        ["."] -> ".+"
        ["!"] -> ".*"
        ["[" <> _ = class] -> class
        [c] -> Regex.escape(c)
      end)

    # A class written backwards in the backup ([5-1]) is no pattern: the route is left out.
    Regex.compile("\\A" <> body <> "\\z")
  end

  defp asterisk_regex(number), do: Regex.compile("\\A" <> Regex.escape(number) <> "\\z")

  @doc """
  A pattern's prepended digits on the company's route for its numbers: that route then sends
  them in national form after those digits. Returns the notes (none when carried).
  """
  def prepend(_st, %{prepend: nil}), do: []

  def prepend(st, p) do
    national = st.rule.national_prefix
    routes = Core.list_routes(st.scope)

    with true <- (national != "" and String.starts_with?(p.pass, national)) || :not_national,
         {:ok, compiled} <- DialPattern.compile(p.pass, st.rule),
         {:ok, e164} <- example_number(compiled, st.rule),
         %{} = route <- Numbers.select_route(e164, Enum.filter(routes, & &1.enabled)) do
      put_on(st, route, p, %{
        strip_digits: 1 + String.length(st.rule.country_code),
        add_prefix: p.prepend <> national
      })
    else
      :not_national ->
        ["#{p.prepend} put before #{p.pass} (not a national number) is left out"]

      nil ->
        [
          "#{p.prepend} put before #{p.pass}: no route of the company carries those numbers yet, so it is left out"
        ]

      _ ->
        ["#{p.prepend} put before #{p.pass} is left out"]
    end
  end

  # An example of the numbers a pattern takes that is a number here (`0XXXXXXXX`'s first, 012345678, is not).
  defp example_number(compiled, rule) do
    compiled
    |> DialPattern.examples(rule)
    |> Enum.map(&Numbers.to_e164(String.replace(&1, ~r/[^\d+]/, ""), rule))
    |> Enum.find(:error, &match?({:ok, _}, &1))
  end

  defp put_on(st, route, p, attrs) do
    cond do
      route.strip_digits == attrs.strip_digits and route.add_prefix == attrs.add_prefix ->
        []

      route.strip_digits != 0 or route.add_prefix != "" ->
        [
          "#{p.prepend} put before #{p.pass}: the route #{route.name} already changes numbers, so it is left out"
        ]

      not st.apply ->
        []

      true ->
        case Core.update_route(st.scope, route, attrs, st.actor) do
          {:ok, _} -> []
          {:error, e} -> ["#{p.prepend} put before #{p.pass}: #{errors(e)}"]
        end
    end
  end
end
