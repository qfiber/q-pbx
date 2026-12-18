defmodule QPBX.Migration.FusionPBX.Dest do
  @moduledoc """
  FusionPBX destinations in the import model's terms. FusionPBX sends a call on with a dialplan
  application, nearly always `transfer <number> XML <domain>`; the number says what it reaches.
  `index/1` maps each number of the domain to what it is; `action/3` turns an application and its
  data into `{:extension, n}`, `{:voicemail, n}` (`*99<n>`), `{:ring_group, n}`, `{:ivr, n}`,
  `{:time_condition, n}` (a call flow: `"dn<n>"`), `{:queue, n}`, `{:conference, n}`, `:hangup`,
  `{:left, text}` (a paging group, which no call is sent to here) or `{:unsupported, text}`.
  """

  # Time conditions are dialplans of FusionPBX's Time Conditions app.
  @time_conditions "4b821450-926b-175a-af93-a03c441818b1"

  @doc "The Time Conditions app's id in `v_dialplans`."
  def time_conditions_app, do: @time_conditions

  @doc "number => destination, from the export's tables (`rows`: table name => rows)."
  def index(rows) do
    take = fn table, field, to ->
      for r <- rows.(table), n = r[field], do: {to_string(n), to.(r)}
    end

    (take.("v_call_center_queues", "queue_extension", &{:queue, &1["queue_extension"]}) ++
       take.(
         "v_conference_centers",
         "conference_center_extension",
         &{:conference, &1["conference_center_extension"]}
       ) ++
       take.("v_conferences", "conference_extension", &{:conference, &1["conference_extension"]}) ++
       take.(
         "v_paging_groups",
         "paging_group_extension",
         &{:left,
          "the paging group #{&1["paging_group_extension"]} #{&1["paging_group_name"]}: a call cannot be sent to a paging group here"}
       ) ++
       take.(
         "v_call_flows",
         "call_flow_extension",
         &{:time_condition, "dn#{&1["call_flow_extension"]}"}
       ) ++
       for(
         d <- rows.("v_dialplans"),
         d["app_uuid"] == @time_conditions,
         n = d["dialplan_number"],
         do: {n, {:time_condition, n}}
       ) ++
       take.("v_ivr_menus", "ivr_menu_extension", &{:ivr, &1["ivr_menu_extension"]}) ++
       take.("v_ring_groups", "ring_group_extension", &{:ring_group, &1["ring_group_extension"]}) ++
       take.("v_extensions", "extension", &{:extension, &1["extension"]}))
    |> Map.new()
  end

  @doc "An application and its data (`transfer 101 XML dental`) as a destination."
  def action(app, data, index)

  def action("transfer", data, index) when is_binary(data) do
    case String.split(data, " ", trim: true) do
      ["*99" <> box | _] -> {:voicemail, box}
      ["hangup" | _] -> :hangup
      [n | _] -> index[n] || {:unsupported, n}
      _ -> nil
    end
  end

  def action("hangup", _data, _index), do: :hangup
  def action(app, _data, _index) when app in [nil, ""], do: nil
  def action(app, data, _index), do: {:unsupported, String.trim("#{app} #{data}")}
end
