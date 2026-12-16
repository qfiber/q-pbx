defmodule QPBX.Web.CallFlow do
  @moduledoc """
  A phone number's routing as a tree (the call-flow editor, `QPBX.Web.Tenant.CallFlowLive`),
  and changes to it. Built from the tenant's records (`data/1`); every change goes through
  the same Core functions as the forms.

  A node is `%{kind, id, label, slots: [slot]}`; a slot (a place a call can be sent) is
  `%{ref, label, node}` where `ref` names what to change: `{"did", id}`, `{"tc_open", id}`,
  `{"tc_closed", id}`, `{"ivr_key", id, key}`, `{"ivr_add", id}` (the next free key),
  `{"ivr_timeout", id}`, `{"ivr_invalid", id}`, `{"rg_no_answer", id}`, `{"q_overflow", id}`, `{"an_next", id}`,
  `{"va_fallback", id}`. A record already on the
  way from the number is shown as `%{kind: "loop", ...}`, not expanded again.
  """
  use Gettext, backend: QPBX.Web.Gettext
  alias QPBX.Core

  @keys ~w(1 2 3 4 5 6 7 8 9 0 * #)

  @doc "Everything a tree needs, read once."
  def data(scope) do
    %{
      extensions: Map.new(Core.list_extensions(scope), &{&1.id, &1}),
      ring_groups: Map.new(Core.list_ring_groups(scope), &{&1.id, &1}),
      time_conditions: Map.new(Core.list_time_conditions(scope), &{&1.id, &1}),
      ivrs: Map.new(Core.list_ivrs(scope), &{&1.id, &1}),
      announcements: Map.new(Core.list_announcements(scope), &{&1.id, &1}),
      voice_agents: Map.new(Core.list_voice_agents(scope), &{&1.id, &1}),
      fax_boxes: Map.new(Core.list_fax_boxes(scope), &{&1.id, &1}),
      conferences: Map.new(Core.list_conferences(scope), &{&1.id, &1}),
      queues: Map.new(Core.list_queues(scope), &{&1.id, &1})
    }
  end

  @doc "The tree under a number."
  def tree(did, data) do
    %{
      kind: "did",
      id: did.id,
      label: did.number,
      slots: [
        slot({"did", did.id}, gettext("Calls go to"), dest(did, :destination), data, [])
      ]
    }
  end

  @fields (for p <- ~w(destination open closed timeout invalid no_answer overflow next fallback)a,
               into: %{} do
             {p, Enum.map(~w(type id number), &String.to_atom("#{p}_#{&1}"))}
           end)

  defp dest(rec, prefix) do
    [type, id, number] = Enum.map(@fields[prefix], &Map.get(rec, &1))
    %{type: type, id: id, number: number}
  end

  defp slot(ref, label, d, data, path), do: %{ref: ref, label: label, node: node(d, data, path)}

  defp node(%{type: nil}, _data, _path), do: nil

  defp node(%{type: type, id: id} = d, data, path) do
    if {type, id} in path,
      do: %{kind: "loop", type: type, id: id, label: name(d, data), slots: []},
      else: expand(d, data, [{type, id} | path])
  end

  defp expand(%{type: "time_condition", id: id} = d, data, path) do
    case data.time_conditions[id] do
      nil ->
        missing(d)

      tc ->
        %{
          kind: "time_condition",
          id: id,
          label: tc.name,
          slots: [
            slot({"tc_open", id}, gettext("When open"), dest(tc, :open), data, path),
            slot({"tc_closed", id}, gettext("When closed"), dest(tc, :closed), data, path)
          ]
        }
    end
  end

  defp expand(%{type: "ivr", id: id} = d, data, path) do
    case data.ivrs[id] do
      nil -> missing(d)
      ivr -> ivr_node(ivr, data, path)
    end
  end

  defp expand(%{type: "announcement", id: id} = d, data, path) do
    case data.announcements[id] do
      nil ->
        missing(d)

      a ->
        %{
          kind: "announcement",
          id: id,
          label: a.name,
          slots: [slot({"an_next", id}, gettext("After it"), dest(a, :next), data, path)]
        }
    end
  end

  defp expand(%{type: "voice_agent", id: id} = d, data, path) do
    case data.voice_agents[id] do
      nil ->
        missing(d)

      a ->
        fallback = dest(a, :fallback)
        label = gettext("When it does not answer")

        %{
          kind: "voice_agent",
          id: id,
          label: a.name,
          slots: [slot({"va_fallback", id}, label, fallback, data, path)]
        }
    end
  end

  defp expand(%{type: "ring_group", id: id} = d, data, path) do
    case data.ring_groups[id] do
      nil ->
        missing(d)

      g ->
        %{
          kind: "ring_group",
          id: id,
          label: g.name,
          members: Enum.map(g.members, &member(&1, data)),
          slots: [
            slot(
              {"rg_no_answer", id},
              gettext("When nobody answers"),
              dest(g, :no_answer),
              data,
              path
            )
          ]
        }
    end
  end

  defp expand(%{type: "queue", id: id} = d, data, path) do
    case data.queues[id] do
      nil ->
        missing(d)

      q ->
        %{
          kind: "queue",
          id: id,
          label: q.name,
          members: Enum.map(q.members, &((e = data.extensions[&1.extension_id]) && ext_label(e))),
          slots: [
            slot(
              {"q_overflow", id},
              gettext("After the longest wait"),
              dest(q, :overflow),
              data,
              path
            )
          ]
        }
    end
  end

  defp expand(d, data, _path), do: %{kind: d.type, id: d.id, label: name(d, data), slots: []}

  defp ivr_node(ivr, data, path) do
    id = ivr.id
    options = Enum.sort_by(ivr.options, fn o -> Enum.find_index(@keys, &(&1 == o.key)) end)

    keys =
      for o <- options do
        dest = %{type: o.type, id: o.id, number: o.number}
        slot({"ivr_key", id, o.key}, gettext("Key %{key}", key: o.key), dest, data, path)
      end

    add =
      if length(ivr.options) < length(@keys),
        do: [%{ref: {"ivr_add", id}, label: gettext("Add a key"), node: nil}],
        else: []

    %{
      kind: "ivr",
      id: id,
      label: ivr.name,
      slots:
        keys ++
          add ++
          [
            slot({"ivr_timeout", id}, gettext("No key pressed"), dest(ivr, :timeout), data, path),
            slot({"ivr_invalid", id}, gettext("Wrong keys"), dest(ivr, :invalid), data, path)
          ]
    }
  end

  defp missing(d),
    do: %{kind: "missing", type: d.type, id: d.id, label: gettext("(removed)"), slots: []}

  defp member(%{type: "extension", extension_id: id}, data),
    do: (e = data.extensions[id]) && ext_label(e)

  defp member(%{number: n}, _data), do: n

  @doc "A destination's name for the diagram."
  def name(%{type: "extension", id: id}, data), do: ext_name(data.extensions[id])

  def name(%{type: "voicemail", id: id}, data),
    do: gettext("Voicemail of %{ext}", ext: ext_name(data.extensions[id]))

  def name(%{type: "ring_group", id: id}, data), do: record_name(data.ring_groups[id])
  def name(%{type: "time_condition", id: id}, data), do: record_name(data.time_conditions[id])
  def name(%{type: "ivr", id: id}, data), do: record_name(data.ivrs[id])
  def name(%{type: "announcement", id: id}, data), do: record_name(data.announcements[id])
  def name(%{type: "voice_agent", id: id}, data), do: record_name(data.voice_agents[id])
  def name(%{type: "fax_box", id: id}, data), do: record_name(data.fax_boxes[id])
  def name(%{type: "conference", id: id}, data), do: record_name(data.conferences[id])
  def name(%{type: "queue", id: id}, data), do: record_name(data.queues[id])
  def name(%{type: "external", number: n}, _data), do: n
  def name(%{type: "hangup"}, _data), do: gettext("Hang up")
  def name(_, _), do: "?"

  defp ext_name(nil), do: gettext("(removed)")
  defp ext_name(e), do: ext_label(e)

  @doc """
  "101 Reception", isolated from the text around it (U+2068 ... U+2069): inside an Arabic
  sentence the number and the name would otherwise be reordered.
  """
  def ext_label(e), do: "\u2068#{e.number} #{e.name}\u2069"
  defp record_name(nil), do: gettext("(removed)")
  defp record_name(r), do: r.name

  @doc """
  Sends the calls of a slot to `dest` (`%{type, id}`; type nil: nowhere). Returns `:ok` or
  `{:error, message}`.
  """
  def assign(scope, ref, dest, actor) do
    result = change(scope, ref, dest, actor)

    case result do
      {:ok, _} -> :ok
      {:error, %Ecto.Changeset{} = cs} -> {:error, first_error(cs)}
      {:error, other} -> {:error, inspect(other)}
    end
  end

  defp change(scope, {"did", id}, dest, actor),
    do:
      Core.set_did_destination(scope, Core.get_did!(scope, id), attrs("destination", dest), actor)

  defp change(scope, {"tc_" <> side, id}, dest, actor) when side in ["open", "closed"] do
    tc = Core.get_time_condition!(scope, id)
    Core.update_time_condition(scope, tc, attrs(side, dest), actor)
  end

  defp change(scope, {"rg_no_answer", id}, dest, actor),
    do:
      Core.update_ring_group(
        scope,
        Core.get_ring_group!(scope, id),
        attrs("no_answer", dest),
        actor
      )

  defp change(scope, {"q_overflow", id}, dest, actor),
    do: Core.update_queue(scope, Core.get_queue!(scope, id), attrs("overflow", dest), actor)

  defp change(scope, {"an_next", id}, dest, actor),
    do:
      Core.update_announcement(
        scope,
        Core.get_announcement!(scope, id),
        attrs("next", dest),
        actor
      )

  defp change(scope, {"va_fallback", id}, dest, actor),
    do:
      Core.update_voice_agent(
        scope,
        Core.get_voice_agent!(scope, id),
        attrs("fallback", dest),
        actor
      )

  defp change(scope, {"ivr_" <> what, id}, dest, actor) when what in ["timeout", "invalid"],
    do: Core.update_ivr(scope, Core.get_ivr!(scope, id), attrs(what, dest), actor)

  defp change(scope, {"ivr_key", id, key}, dest, actor),
    do: set_key(scope, Core.get_ivr!(scope, id), key, dest, actor)

  defp change(scope, {"ivr_add", id}, dest, actor),
    do: add_key(scope, Core.get_ivr!(scope, id), dest, actor)

  defp attrs(prefix, dest),
    do: %{"#{prefix}_type" => dest[:type], "#{prefix}_id" => dest[:id], "#{prefix}_number" => nil}

  # A key's destination; nowhere removes the key.
  defp set_key(scope, ivr, key, dest, actor) do
    options =
      for o <- ivr.options,
          o.key != key or dest[:type],
          do:
            if(o.key == key,
              do: option(key, Map.put(dest, :opt_out, o.opt_out)),
              else: option(o.key, Map.from_struct(o))
            ),
          into: []

    Core.update_ivr(scope, ivr, %{"options" => options}, actor)
  end

  defp add_key(scope, ivr, dest, actor) do
    taken = Enum.map(ivr.options, & &1.key)

    case Enum.find(@keys, &(&1 not in taken)) do
      nil ->
        {:error, gettext("every key is used")}

      key ->
        Core.update_ivr(
          scope,
          ivr,
          %{
            "options" =>
              Enum.map(ivr.options, &option(&1.key, Map.from_struct(&1))) ++ [option(key, dest)]
          },
          actor
        )
    end
  end

  defp option(key, d),
    do: %{
      "key" => key,
      "type" => d[:type],
      "id" => d[:id],
      "number" => d[:number],
      "opt_out" => d[:opt_out]
    }

  defp first_error(cs) do
    case Ecto.Changeset.traverse_errors(cs, &QPBX.Web.CoreComponents.translate_error/1)
         |> flatten() do
      [{field, msg} | _] -> "#{field}: #{msg}"
      [] -> gettext("That change was refused.")
    end
  end

  defp flatten(map) when is_map(map),
    do: Enum.flat_map(map, fn {k, v} -> v |> List.wrap() |> Enum.flat_map(&flat(k, &1)) end)

  defp flat(k, msg) when is_binary(msg), do: [{k, msg}]
  defp flat(_k, map) when is_map(map), do: flatten(map)
  defp flat(_k, _), do: []
end
