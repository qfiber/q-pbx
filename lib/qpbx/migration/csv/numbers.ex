defmodule QPBX.Migration.CSV.Numbers do
  @moduledoc """
  Phone numbers from a CSV file, a row each, in either scope:

  - platform: `number, trunk, reseller, company, destination_type, destination`. Adds the number to
    the carrier trunk (by name) and gives it to the company (its slug or name; empty keeps it with
    the platform, or in the pool of the reseller named), then points it where the row says. A number already here for the same
    company only gets its destination; one held for another company is not touched.
  - tenant: `number, destination_type, destination`. Points the company's numbers.

  `destination_type` is one of `Core.Did.destination_types/0` (or `none`: calls are refused);
  `destination` names the target: an extension's number (extension, voicemail), a ring group's
  number or name, an IVR's, announcement's, AI voice agent's, time condition's or fax box's name, an outside number (external);
  nothing for hangup and none. Numbers and outside numbers are read as the company's numbering
  plan takes them (national, international, E.164).
  """
  import QPBX.Migration.CSV.Rows
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Migration.{CSV, Stop}

  @tenant_columns ~w(number destination_type destination)
  @platform_columns ~w(number trunk reseller company destination_type destination)

  def columns(%Scope{kind: :platform}), do: @platform_columns
  def columns(%Scope{kind: :tenant}), do: @tenant_columns

  def template(%Scope{kind: :platform}) do
    CSV.line(@platform_columns) <>
      CSV.line(["+442079460121", "carrier-a", "", "acme", "extension", "101"]) <>
      CSV.line(["+442079460122", "carrier-a", "", "acme", "ring_group", "Sales"]) <>
      CSV.line(["+442079460123", "carrier-a", "my-reseller", "", "", ""])
  end

  def template(%Scope{kind: :tenant}) do
    CSV.line(@tenant_columns) <>
      CSV.line(~w(+442079460121 extension 101)) <>
      CSV.line(~w(+442079460122 ivr Main)) <>
      CSV.line(~w(+442079460123 external +447700900123))
  end

  def run(%Scope{kind: :platform} = scope, rows, actor, apply?) do
    ctx = %{
      trunks: Map.new(Core.list_trunks(scope), &{String.downcase(&1.name), &1.id}),
      tenants: by_name(Core.list_tenants()),
      resellers: by_name(Enum.map(Core.list_resellers(), &elem(&1, 0))),
      dids: Map.new(Core.list_dids(scope), &{&1.number, &1}),
      rule: Core.number_rule(scope)
    }

    scope
    |> new(actor, apply?)
    |> Map.put(:targets, %{})
    |> columns(rows, @platform_columns)
    |> then(&Enum.reduce(rows, &1, fn r, st -> platform_row(st, r, ctx) end))
    |> report()
  end

  def run(%Scope{kind: :tenant} = scope, rows, actor, apply?) do
    ctx = %{dids: Map.new(Core.list_dids(scope), &{&1.number, &1}), rule: Core.number_rule(scope)}

    scope
    |> new(actor, apply?)
    |> Map.put(:targets, %{})
    |> columns(rows, @tenant_columns)
    |> then(&Enum.reduce(rows, &1, fn r, st -> tenant_row(st, r, ctx) end))
    |> report()
  end

  defp by_name(records) do
    records
    |> Enum.flat_map(&[{String.downcase(&1.slug), &1}, {String.downcase(&1.name), &1}])
    |> Map.new()
  end

  ## Platform rows

  defp platform_row(st, r, ctx) do
    raw = get(r, "number")
    tenant = ctx.tenants[String.downcase(get(r, "company"))]
    rule = if tenant, do: Core.number_rule(tscope(tenant.id)), else: ctx.rule
    once(st, r, raw, rule, &platform_number(&1, r, raw, &2, tenant, rule, ctx))
  end

  defp platform_number(st, r, raw, number, tenant, rule, ctx) do
    with {:ok, trunk_id} <- trunk(ctx, get(r, "trunk")),
         :ok <- company(get(r, "company"), tenant),
         {:ok, reseller_id} <- reseller(ctx, get(r, "reseller")),
         {:ok, st, dest} <- destination(st, r, tenant && tenant.id, rule) do
      case ctx.dids[number] do
        nil ->
          add(st, raw, did_attrs(number, trunk_id, reseller_id, tenant), dest)

        %{tenant_id: tid} = did when not is_nil(tenant) and tid == tenant.id ->
          point(st, did, raw, dest, :exists)

        _ ->
          refused(st, r, raw, {:error, "already here for another company or none"})
      end
    else
      other -> refused(st, r, raw, other)
    end
  end

  defp trunk(ctx, name) do
    case ctx.trunks[String.downcase(name)] do
      nil -> {:error, "trunk: #{inspect(name)} is not a trunk"}
      id -> {:ok, id}
    end
  end

  defp company("", _tenant), do: :ok
  defp company(_name, %{}), do: :ok

  defp company(name, nil),
    do: {:error, "company: #{inspect(name)} is not a company (its slug or name)"}

  defp reseller(_ctx, ""), do: {:ok, nil}

  defp reseller(ctx, name) do
    case ctx.resellers[String.downcase(name)] do
      nil -> {:error, "reseller: #{inspect(name)} is not a reseller (its short name or name)"}
      r -> {:ok, r.id}
    end
  end

  defp did_attrs(number, trunk_id, reseller_id, tenant),
    do: %{
      number: number,
      trunk_id: trunk_id,
      reseller_id: reseller_id,
      tenant_id: tenant && tenant.id
    }

  defp add(%{apply: false} = st, raw, _attrs, dest),
    do: item(st, :did, raw, :new, dest_notes(dest))

  defp add(st, raw, attrs, dest) do
    case st.scope |> Core.create_did(attrs, st.actor) |> Stop.at(st, :did, raw) do
      {:ok, did} -> point(st, did, raw, dest, :new)
      {:error, cs} -> item(st, :did, raw, :skipped, [errors(cs)])
    end
  end

  ## Tenant rows

  defp tenant_row(st, r, ctx) do
    raw = get(r, "number")
    once(st, r, raw, ctx.rule, &tenant_number(&1, r, raw, &2, ctx))
  end

  defp tenant_number(st, r, raw, number, ctx) do
    with %{} = did <- ctx.dids[number] || {:error, "not one of this company's numbers"},
         :ok <- has_type(r),
         {:ok, st, dest} <- destination(st, r, st.scope.tenant_id, ctx.rule) do
      point(st, did, raw, dest, :new)
    else
      other -> refused(st, r, raw, other)
    end
  end

  # The number read, and a row with a number already seen refused, before the rest of the row.
  defp once(st, r, raw, rule, fun) do
    with {:ok, number} <- number(raw, rule),
         {:new, st} <- seen(st, number, r.line) do
      fun.(st, number)
    else
      other -> refused(st, r, raw, other)
    end
  end

  defp has_type(r) do
    if get(r, "destination_type") == "",
      do: {:error, "destination_type is empty (none refuses the calls)"},
      else: :ok
  end

  ## Shared

  defp number(raw, rule) do
    case phone(raw, rule) do
      {:ok, n} -> {:ok, n}
      :error -> {:error, "number: #{inspect(raw)} is not a phone number"}
    end
  end

  defp refused(st, r, raw, {:again, first}),
    do: item(st, :did, raw, :skipped, ["line #{r.line}: number also on line #{first}"])

  defp refused(st, r, raw, {:error, msg}),
    do: item(st, :did, raw, :skipped, ["line #{r.line}: #{msg}"])

  # nil: the row leaves the destination as it is.
  defp point(st, did, label, nil, status),
    do: item(st, :did, label, status, ["no destination given"], did.id)

  defp point(%{apply: false} = st, did, label, dest, status),
    do: item(st, :did, label, status, dest_notes(dest), did.id)

  defp point(st, did, label, dest, status) do
    case Core.set_did_destination(tscope(did.tenant_id), did, dest.attrs, st.actor) do
      {:ok, _} ->
        item(st, :did, label, status, dest_notes(dest), did.id)

      {:error, :backup_number} ->
        item(
          st,
          :did,
          label,
          :partial,
          ["a backup number follows its main number: destination not set"],
          did.id
        )

      {:error, cs} ->
        item(st, :did, label, :partial, ["destination not set: " <> errors(cs)], did.id)
    end
  end

  defp dest_notes(nil), do: []
  defp dest_notes(dest), do: ["to #{dest.label}"]

  defp tscope(tid), do: %Scope{kind: :tenant, tenant_id: tid}

  # `{:ok, st, nil}` when the row names none (platform rows may leave it).
  defp destination(st, r, tid, rule) do
    case {String.downcase(get(r, "destination_type")), get(r, "destination")} do
      {"", ""} ->
        {:ok, st, nil}

      {_, _} when is_nil(tid) ->
        {:error, "a destination needs a company"}

      {type, _} when type in ["none", "hangup"] ->
        attrs = %{destination_type: if(type == "none", do: nil, else: "hangup")}
        {:ok, st, %{attrs: attrs, label: type}}

      {"external", v} ->
        external(st, v, rule)

      {type, v} ->
        if type in Core.Did.destination_types(),
          do: record(st, tid, type, v),
          else:
            {:error,
             "destination_type: #{inspect(type)} is not one of #{Enum.join(Core.Did.destination_types() ++ ["none"], ", ")}"}
    end
  end

  defp external(st, v, rule) do
    case phone(v, rule) do
      {:ok, n} ->
        {:ok, st, %{attrs: %{destination_type: "external", destination_number: n}, label: v}}

      :error ->
        {:error, "destination: #{inspect(v)} is not a phone number"}
    end
  end

  defp record(st, tid, type, v) do
    {st, targets} = targets(st, tid)

    case targets[{type, String.downcase(v)}] do
      nil ->
        {:error,
         "destination: no #{String.replace(type, "_", " ")} #{inspect(v)} in this company"}

      id ->
        {:ok, st,
         %{
           attrs: %{destination_type: type, destination_id: id},
           label: "#{String.replace(type, "_", " ")} #{v}"
         }}
    end
  end

  # Each company's targets, read once per run: {type, number or lowercased name} => id.
  defp targets(st, tid) do
    case st.targets[tid] do
      nil ->
        s = tscope(tid)

        t =
          Enum.flat_map(
            Core.list_extensions(s),
            &[{{"extension", &1.number}, &1.id}, {{"voicemail", &1.number}, &1.id}]
          ) ++
            Enum.flat_map(
              Core.list_ring_groups(s),
              &[
                {{"ring_group", &1.number}, &1.id},
                {{"ring_group", String.downcase(&1.name)}, &1.id}
              ]
            ) ++
            Enum.map(Core.list_ivrs(s), &{{"ivr", String.downcase(&1.name)}, &1.id}) ++
            Enum.map(
              Core.list_announcements(s),
              &{{"announcement", String.downcase(&1.name)}, &1.id}
            ) ++
            Enum.map(
              Core.list_voice_agents(s),
              &{{"voice_agent", String.downcase(&1.name)}, &1.id}
            ) ++
            Enum.map(
              Core.list_time_conditions(s),
              &{{"time_condition", String.downcase(&1.name)}, &1.id}
            ) ++
            Enum.map(Core.list_fax_boxes(s), &{{"fax_box", String.downcase(&1.name)}, &1.id}) ++
            Enum.flat_map(
              Core.list_queues(s),
              &[{{"queue", &1.number}, &1.id}, {{"queue", String.downcase(&1.name)}, &1.id}]
            ) ++
            Enum.flat_map(
              Core.list_conferences(s),
              &[
                {{"conference", &1.number}, &1.id},
                {{"conference", String.downcase(&1.name)}, &1.id}
              ]
            )

        t = Map.new(t)
        {%{st | targets: Map.put(st.targets, tid, t)}, t}

      t ->
        {st, t}
    end
  end
end
