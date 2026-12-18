defmodule QPBX.Migration.FreePBX.Unread do
  @moduledoc """
  What a FreePBX backup holds in modules the import does not carry, each named in the report
  (kind `other`, skipped), so a platform admin sees what to set up by hand. Only modules a
  company configures are looked at, and only their rows (an installed module with nothing set
  says nothing).
  """

  # {module, path to its rows, what one is called, the field naming one}
  @lists [
    {"Disa", [], "DISA", "displayname"},
    {"Directory", ["directories"], "directory", "dirname"},
    {"Pinsets", ["listPinsets"], "PIN set", "description"},
    {"Dynroute", ["dynroutes"], "dynamic route", "name"},
    {"Miscapps", ["data"], "misc application", "description"},
    {"Callrecording", ["rules"], "call recording rule", "description"},
    {"Allowlist", ["data"], "allowlist number", "number"},
    {"Vmblast", ["tables", "vmblast_groups"], "voicemail blast group", "description"},
    {"Languages", ["languages"], "language route", "description"},
    {"Webcallback", ["tables", "webcallback"], "web callback", "description"},
    {"Extensionroutes", ["tables", "extensionroutes"], "extension route", "description"},
    {"Queueprio", ["tables", "queueprio"], "queue priority", "description"},
    {"Areminder", ["reminders"], "appointment reminder", "description"},
    {"Broadcast", ["tables", "broadcast_groups"], "broadcast group", "name"},
    {"Setcid", ["data"], "set caller ID", "description"},
    {"Callback", ["data"], "callback", "description"}
  ]

  @doc "The modules read for this (besides those the import carries)."
  def modules, do: Enum.map(@lists, &elem(&1, 0)) ++ ~w(Cidlookup Userman Fax)

  @doc "`[{:other, name, note}]` for what `json` (module => data) holds in those modules."
  def items(json) do
    rows = fn m, path ->
      List.wrap(get_in(json, [m, "configs" | path])) |> Enum.filter(&is_map/1)
    end

    for(
      {m, path, what, field} <- @lists,
      r <- rows.(m, path),
      do: {:other, "#{what} #{name(r, field)}", note(m)}
    ) ++
      cid_lookup(rows.("Cidlookup", ["sources"])) ++ users(json) ++ fax(rows.("Fax", ["users"]))
  end

  defp name(r, field), do: to_string(r[field] || r["name"] || r["id"] || "")

  defp note(m), do: "FreePBX's #{m} module is not carried over: set it up again by hand if needed"

  defp cid_lookup(sources) do
    for s <- sources,
        do: {:other, "caller name lookup #{name(s, "description")}", note("Cidlookup")}
  end

  # Portal accounts: invite them (one line, not one per user).
  defp users(json) do
    case get_in(json, ["Userman", "configs", "usermantables", "userman_users"]) do
      [_ | _] = users ->
        [
          {:other, "#{length(users)} FreePBX users",
           "portal accounts are not carried over: invite them"}
        ]

      _ ->
        []
    end
  end

  defp fax(users) do
    case for(u <- users, u["faxenabled"] in ["true", true], do: u["user"]) do
      [] -> []
      on -> [{:other, "fax for #{length(on)} users", "make fax boxes for them here (Fax)"}]
    end
  end
end
