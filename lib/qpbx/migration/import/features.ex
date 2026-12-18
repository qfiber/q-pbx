defmodule QPBX.Migration.Import.Features do
  @moduledoc """
  Import steps (`QPBX.Migration.Import`): queues (their failover set by
  `Import.Wiring`), conference rooms and paging groups, each matched by number. Queue
  strategies: `ringall` all at once, `leastrecent` longest idle, `fewestcalls` fewest calls,
  `rrmemory`, `rrordered` and `random` round robin, others longest idle (noted). Members who log
  in and out in FreePBX (dynamic) are agents like the others here, who log out by feature code.
  """
  import QPBX.Migration.Import,
    only: [create: 6, exists: 5, num: 2, real: 1, renumbered: 2]

  alias QPBX.Core

  @strategies %{
    "ringall" => "ring_all",
    "leastrecent" => "longest_idle",
    "fewestcalls" => "fewest_calls",
    "rrmemory" => "round_robin",
    "rrordered" => "round_robin",
    "random" => "round_robin"
  }

  def queues(st) do
    existing = Map.new(Core.list_queues(st.scope), &{&1.number, &1})

    Enum.reduce(st.model.queues, st, fn q, st ->
      label = "#{q.number} #{q.name}"

      case existing[num(st, q.number)] do
        %{} = found -> exists(st, :queue, q.number, found.id, label)
        nil -> queue(st, q, label)
      end
    end)
  end

  defp queue(st, q, label) do
    {members, notes} = members(Enum.uniq(q.members ++ q.dynamic), st)
    music = q.music && st.ids.prompt[{:music, q.music}]

    notes =
      notes ++
        if(Map.has_key?(@strategies, q.strategy || "ringall"),
          do: [],
          else: ["strategy #{q.strategy} is longest idle here"]
        ) ++
        if(q.dynamic == [],
          do: [],
          else: ["agents who logged in and out: #{Enum.join(q.dynamic, ", ")}"]
        ) ++
        if(q.join_announcement, do: ["its join announcement is not carried over"], else: []) ++
        Map.get(q, :notes, []) ++
        renumbered(st, q.number)

    attrs = %{
      name: String.slice(q.name, 0, 80),
      number: num(st, q.number),
      strategy: @strategies[q.strategy || "ringall"] || "longest_idle",
      ring_seconds: clamp(q.ring_seconds, 15, 5, 120),
      max_wait_seconds: clamp(q.max_wait_seconds, 300, 10, 7200),
      wrapup_seconds: clamp(q.wrapup_seconds, 10, 0, 600),
      announce_seconds: q.announce_seconds && clamp(q.announce_seconds, 60, 20, 600),
      hold_prompt_id: real(music),
      members: members
    }

    create(
      st,
      :queue,
      q.number,
      label,
      fn -> Core.create_queue(st.scope, attrs, st.actor) end,
      notes
    )
  end

  defp members(numbers, st) do
    Enum.reduce(numbers, {[], []}, fn n, {acc, notes} ->
      case st.ids.extension[n] do
        nil -> {acc, notes ++ ["member #{n} is not an extension in the backup: left out"]}
        id -> {acc ++ [%{extension_id: real(id)}], notes}
      end
    end)
  end

  defp clamp(nil, default, _lo, _hi), do: default
  defp clamp(n, default, _lo, _hi) when n <= 0, do: default
  defp clamp(n, _default, lo, hi), do: n |> max(lo) |> min(hi)

  ## Conferences

  def conferences(st) do
    existing = Map.new(Core.list_conferences(st.scope), &{&1.number, &1})

    Enum.reduce(st.model.conferences, st, fn c, st ->
      label = "#{c.number} #{c.name}"

      case existing[num(st, c.number)] do
        %{} = found -> exists(st, :conference, c.number, found.id, label)
        nil -> conference(st, c, label)
      end
    end)
  end

  defp conference(st, c, label) do
    attrs = %{
      name: String.slice(c.name, 0, 80),
      number: num(st, c.number),
      pin: c.pin,
      moderator_pin: c.admin_pin,
      # FreePBX's `w` option: wait for the leader (admin) before the room starts.
      wait_for_moderator: String.contains?(c.options || "", "w")
    }

    {attrs, notes} = usable_pins(attrs)
    notes = if(c.pin || c.admin_pin, do: ["PINs"], else: []) ++ notes ++ renumbered(st, c.number)

    create(
      st,
      :conference,
      c.number,
      label,
      fn -> Core.create_conference(st.scope, attrs, st.actor) end,
      notes
    )
  end

  # A PIN the room refuses (too easy to guess) is replaced by a new one, in the report.
  defp usable_pins(attrs) do
    errors = Core.change_conference(%Core.Conference{}, attrs).errors

    Enum.reduce([pin: "PIN", moderator_pin: "moderator PIN"], {attrs, []}, fn {k, what}, {a, n} ->
      if attrs[k] && errors[k] do
        pin = Integer.to_string(100_000 + :rand.uniform(899_999))

        {Map.put(a, k, pin),
         n ++ ["its #{what} was refused (too easy to guess); new #{what}: #{pin}"]}
      else
        {a, n}
      end
    end)
  end

  ## Paging

  def paging(st) do
    existing = Map.new(Core.list_paging_groups(st.scope), &{&1.number, &1})

    Enum.reduce(st.model.paging, st, fn p, st ->
      label = "#{p.number} #{p.name}"

      case existing[num(st, p.number)] do
        %{} = found -> exists(st, :paging, p.number, found.id, label)
        nil -> paging_group(st, p, label)
      end
    end)
  end

  defp paging_group(st, p, label) do
    {members, notes} = members(p.members, st)

    notes =
      notes ++
        if(p.duplex, do: ["two-way paging is one-way here (intercom *47 talks back)"], else: []) ++
        renumbered(st, p.number)

    attrs = %{
      name: String.slice(p.name, 0, 80),
      number: num(st, p.number),
      extension_ids: Enum.map(members, & &1.extension_id)
    }

    create(
      st,
      :paging,
      p.number,
      label,
      fn -> Core.create_paging_group(st.scope, attrs, st.actor) end,
      notes
    )
  end
end
