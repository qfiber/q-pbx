defmodule QPBX.Migration.Import do
  @moduledoc """
  Carries a parsed FreePBX backup (`QPBX.Migration.FreePBX.Parse`) into a tenant, through Core's
  and Telephony's public functions only. `run(scope, model, actor, apply?)`: with `apply?`
  false nothing is written and the report says what would happen (the dry run); with true the
  same steps are taken. The result is `%{items: [item], stopped: false}` (true: `QPBX.Migration.Stop`) in the order of the steps, each
  `%{kind, name, status, notes, id}`: status `:new` (created, or would be), `:exists` (already
  there by number or name: left as it is, and used for destinations), `:partial` (created with
  something left out, said in the notes), `:skipped` (not carried over, said why).

  A number of the backup that is an emergency number here gets another (`Import.Renumber`); the
  steps refer to everything by its FreePBX number, so destinations and members follow.

  Steps: recordings used by IVRs and announcements, the hold music (the company's, and each
  other class a number or queue plays), and extensions with their devices, mailboxes, greetings,
  follow-me, forwarding and do not disturb (`Import.Extensions`); ring groups, IVRs,
  announcements, holidays, time conditions and day/night switches without destinations
  (`Import.Routing`); queues, conference rooms and paging groups (`Import.Features`); then their
  destinations and the tenant's numbers (`Import.Wiring`); last blocked numbers, contacts,
  parking, and the trunks it leaves to the platform (`Import.Company`), and the outbound routes
  as dial rules (`Import.DialRules`).
  This module keeps the run's state and the helpers the steps share.
  """
  alias QPBX.Core
  alias QPBX.Migration.Stop

  alias QPBX.Migration.Import.{
    Company,
    DialRules,
    Extensions,
    Features,
    Renumber,
    Routing,
    Wiring
  }

  def run(scope, model, actor, apply?),
    do: Stop.run(fn -> steps(scope, model, actor, apply?) end)

  defp steps(scope, model, actor, apply?) do
    %{
      scope: scope,
      actor: actor,
      apply: apply?,
      rule: Core.number_rule(scope),
      # The PBX the model came from, for the report's words.
      source: Map.get(model, :source, "FreePBX"),
      items: [],
      # FreePBX reference => Q-PBX id (`:planned` in a dry run).
      ids: %{
        extension: %{},
        ring_group: %{},
        ivr: %{},
        announcement: %{},
        time_condition: %{},
        queue: %{},
        conference: %{},
        paging: %{},
        prompt: %{}
      },
      # Ids this run created (only those get destinations).
      created: [],
      # Backup numbers that are emergency numbers here => their new numbers.
      renumber: Renumber.map(model, Core.emergency_numbers(scope.tenant_id)),
      model: Routing.prepare(model)
    }
    |> Extensions.prompts()
    |> Extensions.hold_music()
    |> Extensions.music_classes()
    |> Extensions.extensions()
    |> Routing.ring_groups()
    |> Routing.ivrs()
    |> Routing.announcements()
    |> Routing.time_conditions()
    |> Features.queues()
    |> Features.conferences()
    |> Features.paging()
    |> Wiring.destinations()
    |> Wiring.dids()
    |> Company.blocked()
    |> Company.contacts()
    |> Company.parking()
    |> Company.platform()
    |> DialRules.outside_prefix()
    |> DialRules.routes()
    |> left()
    |> then(&%{items: Enum.reverse(&1.items)})
  end

  # What the backup holds that no step takes, as the source's parser named it.
  defp left(st) do
    Enum.reduce(Map.get(st.model, :left, []), st, fn {kind, name, why}, st ->
      item(st, kind, name, :skipped, [why])
    end)
  end

  ## Shared by the steps

  @doc false
  # Creates through `fun` (or plans it in a dry run) and reports it.
  def create(st, kind, ref, label, fun, notes \\ [])

  def create(%{apply: false} = st, kind, ref, label, _fun, notes),
    do: st |> put_id(kind, ref, :planned) |> item(kind, label, status(notes), notes)

  def create(st, kind, ref, label, fun, notes) do
    case fun.() do
      {:ok, rec} ->
        %{put_id(st, kind, ref, rec.id) | created: [rec.id | st.created]}
        |> item(kind, label, status(notes), notes, rec.id)

      {:error, reason} ->
        item(st, kind, label, :skipped, [errors(reason)])
    end
  end

  @doc false
  def exists(st, kind, ref, id, label),
    do: st |> put_id(kind, ref, id) |> item(kind, label, :exists, [])

  @doc false
  def put_id(st, kind, ref, id), do: %{st | ids: Map.update!(st.ids, kind, &Map.put(&1, ref, id))}

  @doc false
  def item(st, kind, name, status, notes, id \\ nil),
    do: %{
      st
      | items: [%{kind: kind, name: name, status: status, notes: notes, id: id} | st.items]
    }

  @doc false
  # Notes found later (destinations) join the item of that record.
  def annotate(st, id, notes) do
    items =
      Enum.map(st.items, fn
        %{id: ^id} = i -> %{i | notes: i.notes ++ notes, status: :partial}
        i -> i
      end)

    %{st | items: items}
  end

  # Notes that only say what was copied do not make an item partial.
  @plain ["voicemail", "greetings", "greeting", "PINs", "agents who", "day/night", "open except"]

  @doc false
  def status(notes) do
    if Enum.all?(notes, fn n -> Enum.any?(@plain, &String.starts_with?(n, &1)) end),
      do: :new,
      else: :partial
  end

  @doc false
  # The number a backup number has here (another when it is an emergency number here).
  def num(st, n), do: Map.get(st.renumber, n, n)

  @doc false
  def renumbered(st, n, also \\ "") do
    case st.renumber[n] do
      nil -> []
      new -> ["#{n} is an emergency number here: it is #{new} now#{also}"]
    end
  end

  @doc false
  def real(:planned), do: nil
  def real(id), do: id

  @doc false
  # As dialled, else as carriers often deliver a national number (without its prefix: FreePBX
  # keeps DIDs the way the carrier sent them), else as an international one without the +.
  def to_e164(n, rule) do
    n = String.replace(to_string(n), ~r/[\s\-().]/, "")

    [n, (rule.national_prefix || "") <> n, "+" <> n]
    |> Enum.uniq()
    |> Enum.find_value(:error, &ok_or_nil(Core.Numbers.to_e164(&1, rule)))
  end

  defp ok_or_nil({:ok, _} = ok), do: ok
  defp ok_or_nil(_), do: nil

  @doc false
  def e164(nil, _rule, _what), do: {nil, []}

  def e164(n, rule, what) do
    case to_e164(n, rule) do
      {:ok, e} -> {e, []}
      :error -> {nil, ["#{what} #{n} is not a phone number: left out"]}
    end
  end

  @doc false
  def numbers(list, rule, what) do
    Enum.reduce(list, {[], []}, fn n, {acc, notes} ->
      case e164(n, rule, what) do
        {nil, note} -> {acc, notes ++ note}
        {e, _} -> {acc ++ [e], notes}
      end
    end)
  end

  @doc false
  def errors(%Ecto.Changeset{} = cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", inspect(v)) end)
    end)
    |> Enum.map_join("; ", fn {k, v} -> "#{k} #{inspect(v)}" end)
  end

  def errors(other), do: inspect(other)
end
