defmodule QPBX.Migration.FreePBX.Import.DialRules do
  @moduledoc """
  Import step (`QPBX.Migration.FreePBX.Import`): outbound routes as the company's dial rules.
  In FreePBX a number no route matches cannot be called; here a number no rule matches is
  allowed. So each route's patterns become rules that allow them, for everyone, and one rule
  blocks every other outside number (`+.`; the most exact pattern wins, so the routes' patterns
  go through). The trunk, caller ID and digits a route strips or prepends are the platform's
  here (phones dial the number itself), and a route's PIN, times and caller ID match are not
  carried over; each is noted. Emergency routes take nothing: emergency numbers never meet
  dial rules. Rules already there (by pattern) are left alone.
  """
  import QPBX.Migration.FreePBX.Import, only: [item: 5, item: 6, errors: 1]

  alias QPBX.Core

  @rest "+."

  def routes(st) do
    have = MapSet.new(Core.list_dial_rules(st.scope), &{&1.target_type, &1.pattern})
    {st, allowed} = Enum.reduce(st.model.routes, {st, 0}, &route(&2, &1, have))

    if allowed > 0, do: rest(st, have), else: st
  end

  defp route({st, n}, %{emergency: true} = r, _have),
    do:
      {item(st, :route, r.name, :skipped, [
         "emergency calls go out through the platform's emergency route, always"
       ]), n}

  defp route({st, n}, r, have) do
    {notes, ids, taken, fresh} =
      Enum.reduce(r.patterns, {[], [], 0, 0}, &pattern(&1, &2, r, st, have))

    notes =
      notes ++
        if(r.pin, do: ["its PIN is not carried over"], else: []) ++
        if(r.time_group, do: ["its times are not carried over: allowed at all hours"], else: [])

    status =
      cond do
        taken == 0 -> :skipped
        fresh == 0 -> :exists
        notes == [] -> :new
        true -> :partial
      end

    {item(st, :route, r.name, status, notes, List.first(ids)), n + taken}
  end

  # Taken: the pattern is a rule now (fresh: made, or to be made, by this run).
  defp pattern(p, {notes, ids, taken, fresh}, r, st, have) do
    notes = notes ++ pattern_notes(p)
    attrs = %{target_type: "tenant", pattern: p.pass, action: "allow", name: name(r.name)}
    # Core's changeset checks the pattern and gives it as it is stored.
    cs = Core.change_dial_rule(%Core.DialRule{tenant_id: st.scope.tenant_id}, attrs, st.rule)

    cond do
      MapSet.member?(have, {"tenant", Ecto.Changeset.get_field(cs, :pattern)}) ->
        {notes, ids, taken + 1, fresh}

      not cs.valid? ->
        {notes ++ ["pattern #{p.pass} is not one this server reads: left out"], ids, taken, fresh}

      not st.apply ->
        {notes, ids, taken + 1, fresh + 1}

      true ->
        case Core.create_dial_rule(st.scope, attrs, st.actor) do
          {:ok, rule} -> {notes, ids ++ [rule.id], taken + 1, fresh + 1}
          {:error, e} -> {notes ++ ["pattern #{p.pass}: " <> errors(e)], ids, taken, fresh}
        end
    end
  end

  defp pattern_notes(p) do
    if(p.prefix,
      do: ["phones dialled #{p.prefix} before #{p.pass}: here they dial the number alone"],
      else: []
    ) ++
      if(p.prepend,
        do: ["#{p.prepend} put before #{p.pass} is the platform's trunk's to do"],
        else: []
      ) ++
      if p.cid, do: ["#{p.pass} only for callers #{p.cid}: allowed for everyone"], else: []
  end

  defp rest(st, have) do
    label = "every other outside number blocked, as no route took it"
    attrs = %{target_type: "tenant", pattern: @rest, action: "block", name: "Not a FreePBX route"}

    cond do
      MapSet.member?(have, {"tenant", @rest}) -> item(st, :dial_rule, label, :exists, [])
      not st.apply -> item(st, :dial_rule, label, :new, [])
      true -> created(st, label, Core.create_dial_rule(st.scope, attrs, st.actor))
    end
  end

  defp created(st, label, {:ok, rule}), do: item(st, :dial_rule, label, :new, [], rule.id)
  defp created(st, label, {:error, r}), do: item(st, :dial_rule, label, :skipped, [errors(r)])

  defp name(route), do: String.slice("FreePBX route #{route}", 0, 80)
end
