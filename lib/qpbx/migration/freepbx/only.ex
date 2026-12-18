defmodule QPBX.Migration.FreePBX.Only do
  @moduledoc """
  One company's part of a FreePBX backup that served several (`QPBX.Migration.freepbx_import/4`
  with `only`): `%{extensions: [numbers], ring_groups: [numbers], dids: [numbers as FreePBX
  keeps them], ivrs: [names], announcements: [names], time_conditions: [names], queues: [numbers],
  conferences: [numbers], paging: [numbers], daynight: [names], contacts: [group names],
  blocked: true, parking: true}`. A kind left out takes nothing; a ring group, queue or paging
  group keeps only members that are this company's extensions (or, in a ring group, outside
  numbers). Trunks and routes are not listed. Recordings, mailboxes and greetings follow what is
  kept (the import reads them through it).
  """

  def apply(model, nil), do: model

  def apply(model, only) do
    exts = set(only, :extensions)
    groups = set(only, :ring_groups)

    %{
      model
      | extensions: Enum.filter(model.extensions, &(&1.number in exts)),
        ring_groups:
          for(
            g <- model.ring_groups,
            g.number in groups,
            do: %{g | members: Enum.filter(g.members, &(&1 in exts or outside?(&1)))}
          ),
        dids: Enum.filter(model.dids, &(&1.number in set(only, :dids))),
        ivrs: Enum.filter(model.ivrs, &(&1.name in set(only, :ivrs))),
        announcements:
          Enum.filter(Map.get(model, :announcements, []), &(&1.name in set(only, :announcements))),
        time_conditions:
          Enum.filter(model.time_conditions, &(&1.name in set(only, :time_conditions))),
        queues:
          for(
            q <- model.queues,
            q.number in set(only, :queues),
            do: %{
              q
              | members: Enum.filter(q.members, &(&1 in exts)),
                dynamic: Enum.filter(q.dynamic, &(&1 in exts))
            }
          ),
        conferences: Enum.filter(model.conferences, &(&1.number in set(only, :conferences))),
        paging:
          for(
            p <- model.paging,
            p.number in set(only, :paging),
            do: %{p | members: Enum.filter(p.members, &(&1 in exts))}
          ),
        daynight: Enum.filter(model.daynight, &(&1.name in set(only, :daynight))),
        contacts: Enum.filter(model.contacts, &(&1.group in set(only, :contacts))),
        blocked: if(flag(only, :blocked), do: model.blocked, else: []),
        parking: if(flag(only, :parking), do: model.parking),
        trunks: [],
        routes: []
    }
  end

  defp flag(only, key), do: Map.get(only, key, Map.get(only, to_string(key))) in [true, "true"]

  defp set(only, key),
    do:
      only
      |> Map.get(key, Map.get(only, to_string(key), []))
      |> List.wrap()
      |> MapSet.new(&to_string/1)

  # As FreePBX writes an outside number in a group: a trailing # or a leading 0 or +.
  defp outside?(m), do: String.ends_with?(m, "#") or String.starts_with?(m, ["0", "+"])
end
