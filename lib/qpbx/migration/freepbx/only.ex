defmodule QPBX.Migration.FreePBX.Only do
  @moduledoc """
  One company's part of a FreePBX backup that served several (`QPBX.Migration.freepbx_import/4`
  with `only`): `%{extensions: [numbers], ring_groups: [numbers], dids: [numbers as FreePBX
  keeps them], ivrs: [names], announcements: [names], time_conditions: [names]}`. A kind left out takes nothing; a ring
  group keeps only members that are this company's extensions or outside numbers. Recordings,
  mailboxes and greetings follow what is kept (the import reads them through it).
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
          Enum.filter(model.time_conditions, &(&1.name in set(only, :time_conditions)))
    }
  end

  defp set(only, key),
    do:
      only
      |> Map.get(key, Map.get(only, to_string(key), []))
      |> List.wrap()
      |> MapSet.new(&to_string/1)

  # As FreePBX writes an outside number in a group: a trailing # or a leading 0 or +.
  defp outside?(m), do: String.ends_with?(m, "#") or String.starts_with?(m, ["0", "+"])
end
