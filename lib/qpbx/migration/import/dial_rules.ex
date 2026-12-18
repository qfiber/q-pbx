defmodule QPBX.Migration.Import.DialRules do
  @moduledoc """
  Import step (`QPBX.Migration.Import`): outbound routes as the company's dial rules.
  In FreePBX a number no route matches cannot be called, and here a number no rule allows is
  blocked; so each route's patterns become rules that allow them, for everyone. A rule already
  allowing every outside number (`+.`, as companies made before that had) is named in the
  report, since FreePBX's limits hold only once it goes. The digits phones dial before a number
  (a pattern's prefix) become the company's outside-line prefix (#87) when every route uses the
  same one (`outside_prefix/1`; a FusionPBX model names it itself), required as there; else they
  are noted. The trunk, caller ID and digits a route prepends are the platform's
  here, and a route's PIN, times and caller ID match are not
  carried over; each is noted. Emergency routes take nothing: emergency numbers never meet
  dial rules. Rules already there (by pattern) are left alone.
  """
  import QPBX.Migration.Import, only: [item: 5, item: 6, errors: 1]

  alias QPBX.Core

  @doc "The outside-line prefix every route uses, set for the company (#87)."
  def outside_prefix(st) do
    case Map.get(st.model, :outside_prefix) || common_prefix(st.model.routes) do
      nil -> st
      prefix -> prefix_kept(set_prefix(st, prefix), prefix)
    end
  end

  # Set (or already so): the routes' notes leave it out.
  defp prefix_kept(%{items: [%{status: s} | _]} = st, prefix) when s in [:new, :exists],
    do: Map.put(st, :outside_prefix, prefix)

  defp prefix_kept(st, _prefix), do: st

  # The one prefix of every pattern of every route but emergency ones; nil if any differs.
  defp common_prefix(routes) do
    case routes
         |> Enum.reject(& &1.emergency)
         |> Enum.flat_map(& &1.patterns)
         |> Enum.uniq_by(& &1.prefix) do
      [%{prefix: p}] when is_binary(p) -> p
      _ -> nil
    end
  end

  defp set_prefix(st, prefix) do
    have = Core.call_settings(st.scope)
    label = "outside-line prefix #{prefix}"

    clash =
      for kind <- [:extensions, :ring_groups, :queues, :conferences, :paging],
          %{number: n} when is_binary(n) <- Map.get(st.model, kind, []),
          String.starts_with?(n, prefix),
          do: n

    cond do
      have.outside_prefix == prefix ->
        item(st, :call_settings, label, :exists, [])

      have.outside_prefix ->
        item(st, :call_settings, label, :skipped, [
          "the company's prefix is #{have.outside_prefix}: left as it is"
        ])

      clash != [] ->
        item(st, :call_settings, label, :skipped, [
          "numbers here start with it (#{Enum.join(clash, ", ")}): phones dial outside numbers alone"
        ])

      not st.apply ->
        item(st, :call_settings, label, :new, [])

      true ->
        attrs = %{outside_prefix: prefix, outside_prefix_only: true}

        case Core.save_call_settings(st.scope, attrs, st.actor) do
          {:ok, s} -> item(st, :call_settings, label, :new, [], s.id)
          {:error, e} -> item(st, :call_settings, label, :skipped, [errors(e)])
        end
    end
  end

  def routes(st) do
    rules = Core.list_dial_rules(st.scope)
    have = MapSet.new(rules, &{&1.target_type, &1.pattern})
    {st, allowed} = Enum.reduce(st.model.routes, {st, 0}, &route(&2, &1, have))

    everything =
      Enum.find(
        rules,
        &(&1.target_type == "tenant" and &1.pattern == "+." and &1.action == "allow")
      )

    if allowed > 0 and everything,
      do:
        item(st, :dial_rule, everything.name || "+.", :partial, [
          "it allows every outside number, so the routes' limits do not hold: remove it to keep them"
        ]),
      else: st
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
    notes = notes ++ pattern_notes(p, st[:outside_prefix])
    attrs = %{target_type: "tenant", pattern: p.pass, action: "allow", name: name(st, r.name)}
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

  defp pattern_notes(p, outside_prefix) do
    if(p.prefix && p.prefix != outside_prefix,
      do: ["phones dialled #{p.prefix} before #{p.pass}: here they dial the number alone"],
      else: []
    ) ++
      if(p.prepend,
        do: ["#{p.prepend} put before #{p.pass} is the platform's trunk's to do"],
        else: []
      ) ++
      if p.cid, do: ["#{p.pass} only for callers #{p.cid}: allowed for everyone"], else: []
  end

  defp name(st, route), do: String.slice("#{st.source} route #{route}", 0, 80)
end
