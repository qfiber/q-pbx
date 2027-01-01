defmodule QPBX.Core.SharedSettings do
  @moduledoc """
  What the platform decides once for every cell of a directory (#9, `docs/DIRECTORY.md`): on the
  directory `export/0` gives Core's part, in a cell `put/2` writes it over the cell's own through the
  same changesets as a change typed there, unless `QPBX.Core.SharedCheck` finds a call it would let
  through, and `changeable/0` refuses every other change. A copied row has `from_directory`; the
  others are the cell's own, kept while something uses them.
  """
  import Ecto.Query
  alias Ecto.Changeset

  alias QPBX.Core.{
    Changes,
    CountrySpecialNumbers,
    DestinationClass,
    DestinationClasses,
    NumberClass,
    NumberRule,
    Plan,
    PlatformLimits,
    PlatformSettings,
    Reseller,
    Reservations,
    SharedCheck,
    SharedResellers,
    Tenant
  }

  alias QPBX.Repo

  @settings ~w(billing_currency date_format clock)a
  # The directory's own use.
  @not_limits ~w(id directory_names_per_cell directory_taken_per_hour directory_silent_minutes move_keep_days)a
  @not_rows ~w(id tenant_id from_directory inserted_at updated_at)a
  # What call control hears of a kind (`QPBX.Events.ConfigChanged`); the others are read when needed.
  @announced %{
    "plans" => ["plans"],
    "destination_classes" => ["number_classes", "plans"],
    "number_classes" => ["number_classes"],
    "number_format" => ["number_rules"],
    "special_numbers" => ["number_rules"]
  }

  @type content :: %{String.t() => term()}

  @doc "`{:error, :directory}` in a cell of a directory, where only the directory changes these."
  @spec changeable() :: :ok | {:error, :directory}
  def changeable do
    directory = Application.fetch_env!(:qpbx, Reservations)
    if directory.managed?(), do: {:error, :directory}, else: directory.settings_changing()
  end

  @doc """
  The same for a change of the platform's settings: only a few of them are the directory's; and for a
  reseller: the cell's own from before it joined stays its own.
  """
  @spec changeable(Changeset.t() | Reseller.t()) :: :ok | {:error, :directory}
  def changeable(%Reseller{id: id}) do
    copy? = id == nil or Repo.exists?(from r in Reseller, where: r.id == ^id and r.from_directory)
    with {:error, _} = refused <- changeable(), do: if(copy?, do: refused, else: :ok)
  end

  def changeable(%Changeset{changes: changes}),
    do: if(Enum.any?(@settings, &is_map_key(changes, &1)), do: changeable(), else: :ok)

  @spec export() :: content()
  def export do
    %{
      "plans" => rows(Plan, [:id], [:id]),
      "resellers" => SharedResellers.export(),
      "destination_classes" => rows(DestinationClass, [:key]),
      "number_classes" => rows(NumberClass, [:prefix]),
      "special_numbers" => rows(CountrySpecialNumbers, [:country_code]),
      "number_format" => with(%{} = rule <- rule(), do: fields(rule)),
      "platform_limits" => PlatformLimits.get() |> fields() |> Map.drop(@not_limits),
      "platform_settings" => PlatformSettings |> Repo.get!(true) |> Map.take(@settings)
    }
  end

  @doc "A table's rows for `export/0`, by its key: every field but the cell's own bookkeeping."
  @spec rows(Ecto.Queryable.t(), [atom()], [atom()]) :: [map()]
  def rows(schema, key, more \\ []),
    do: for(row <- Repo.all(from r in schema, order_by: ^key), do: fields(row, more))

  defp fields(%schema{} = row, more \\ []),
    do: Map.take(row, (schema.__schema__(:fields) -- @not_rows) ++ more)

  @doc """
  Writes Core's part of the directory's settings, in the caller's transaction, which it rolls back on an
  error: `{:ok, changed}` as `changed/2`, `{:error, text}` or `{:refused, text}` (`QPBX.Core.SharedCheck`). A kind that is missing, and a
  field unknown here, changes nothing. `billed`: ids of plans and resellers Billing still needs.
  """
  @spec put(content(), [String.t()]) :: {:ok, content()} | {:error | :refused, String.t()}
  def put(content, billed) do
    before = SharedCheck.today()

    with {:ok, changed} <- changed(&export/0, fn -> write_all(content, billed) end),
         :ok <- SharedCheck.check(before),
         do: {:ok, changed}
  end

  @doc false
  def write_all(content, billed) do
    classes = content["destination_classes"]
    prefixes = content["number_classes"]

    with :ok <- one_of_each(classes),
         :ok <- write(DestinationClass, [:key], classes, &DestinationClass.changeset/2),
         :ok <- number_format(content["number_format"], content["special_numbers"]),
         :ok <- special_numbers(content["special_numbers"]),
         :ok <- drop(NumberClass, [:prefix], prefixes),
         :ok <- write(NumberClass, [:prefix], prefixes, &NumberClass.changeset/2),
         {:ok, plans} <- plans(content["plans"]),
         :ok <- SharedResellers.write(content["resellers"], billed),
         # Last: a plan taken from a reseller above may go with it.
         :ok <- drop(Plan, [:id], plans, &(&1.id in billed or plan_used?(&1.id))),
         :ok <- drop_classes(classes),
         :ok <- limits(content["platform_limits"]),
         do: settings(content["platform_settings"], content["prices"])
  end

  @doc """
  Runs `write` and tells which kinds of `export` it changed, each with what is no more: the rows or
  fields as they were.
  """
  @spec changed((-> content()), (-> :ok | {:error | :refused, String.t()})) ::
          {:ok, content()} | {:error | :refused, String.t()}
  def changed(export, write) do
    before = export.()

    with :ok <- write.() do
      {:ok, for({k, now} <- export.(), now != before[k], into: %{}, do: {k, old(before[k], now)})}
    end
  end

  defp old(before, now) when is_list(before), do: before -- now
  defp old(%{} = before, %{} = now), do: Map.reject(before, fn {k, v} -> now[k] == v end)
  defp old(before, _now), do: before

  @doc "Tells call control what `put/2` changed, or of every kind, after the commit."
  @spec announce(content() | :all) :: :ok
  def announce(:all) do
    @announced |> Map.keys() |> announce_kinds()
    SharedResellers.announce(:all)
  end

  def announce(changed) do
    changed |> Map.keys() |> announce_kinds()
    changed |> Map.get("resellers", []) |> SharedResellers.announce()
  end

  defp announce_kinds(kinds) do
    for kind <- kinds |> Enum.flat_map(&Map.get(@announced, &1, [])) |> Enum.uniq(),
        do: Changes.announce({:ok, nil}, nil, kind)
  end

  @doc """
  What was copied is the cell's own from here on, in the caller's transaction. The files nobody needs
  any more, to be deleted after it. `billed`: ids of resellers Billing still needs.
  """
  @spec own([String.t()]) :: [String.t()]
  def own(billed) do
    for schema <- [Plan, DestinationClass, NumberClass, CountrySpecialNumbers, NumberRule],
        do: Repo.update_all(schema, set: [from_directory: false])

    SharedResellers.own(billed)
  end

  @doc """
  Writes the directory's `rows` over a table's with the same `key`. `new`: the record a new row starts
  from, for a key its changeset does not take.
  """
  @spec write(
          module(),
          [atom()],
          term(),
          (struct(), map() -> Changeset.t()),
          (map() -> struct()) | nil
        ) ::
          :ok | {:error, String.t()}
  def write(schema, key, rows, changeset, new \\ nil)
  def write(_schema, _key, nil, _changeset, _new), do: :ok

  def write(schema, key, rows, changeset, new) do
    with :ok <- records(schema, rows) do
      mine = Map.new(Repo.all(schema), &{key_of(&1, key), &1})

      new = new || fn _ -> struct(schema) end
      each(rows, &((mine[key_of(&1, key)] || new.(&1)) |> changeset.(&1) |> save()))
    end
  end

  @doc """
  Removes the rows that are not among the directory's: one that is `used?` stays as the cell's own.
  While the directory has none at all, the cell's own all stay.
  """
  @spec drop(module(), [atom()], term(), (struct() -> boolean())) :: :ok | {:error, String.t()}
  def drop(schema, key, rows, used? \\ fn _ -> false end)
  def drop(_schema, _key, nil, _used?), do: :ok

  def drop(schema, key, rows, used?) do
    with :ok <- records(schema, rows) do
      theirs = MapSet.new(rows, &key_of(&1, key))

      for row <- Repo.all(schema), key_of(row, key) not in theirs, do: gone(row, rows, used?)
      :ok
    end
  end

  defp gone(row, rows, used?) do
    cond do
      used?.(row) -> row |> Changeset.change(from_directory: false) |> Repo.update!()
      row.from_directory or rows != [] -> Repo.delete!(row)
      true -> row
    end
  end

  defp key_of(%_{} = row, key), do: Enum.map(key, &Map.fetch!(row, &1))
  defp key_of(row, key), do: Enum.map(key, &row[Atom.to_string(&1)])

  @doc false
  def records(schema, rows) do
    if is_list(rows) and Enum.all?(rows, &is_map/1),
      do: :ok,
      else: {:error, "#{schema.__schema__(:source)}: not a list of records"}
  end

  @doc false
  def each(rows, fun) do
    Enum.reduce_while(rows, :ok, fn row, :ok ->
      case fun.(row) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc false
  def save(%{data: %schema{}} = cs) do
    if :from_directory in schema.__schema__(:fields),
      do: cs |> Changeset.change(from_directory: true) |> store(),
      else: store(cs)
  end

  @doc false
  def store(%{data: %schema{}} = cs) do
    case Repo.insert_or_update(cs) do
      {:ok, _} ->
        :ok

      {:error, cs} ->
        {:error, "#{schema.__schema__(:source)}: #{Enum.map_join(cs.errors, "; ", &wrong/1)}"}
    end
  end

  defp wrong({field, {text, bindings}}) do
    text =
      Regex.replace(~r/%\{(\w+)\}/, text, fn _, k ->
        to_string(bindings[String.to_existing_atom(k)])
      end)

    "#{field} #{text}"
  end

  ## Destination classes

  # Every number is of some class: exactly one is for those at home, one for those abroad. Taken from
  # the cell's own first.
  defp one_of_each(nil), do: :ok

  defp one_of_each(rows) do
    with :ok <- records(DestinationClass, rows),
         true <- Enum.all?(["home", "abroad"], &one?(rows, &1)) do
      Repo.update_all(DestinationClass, set: [home: false, abroad: false])
      :ok
    else
      false -> {:error, "destination_classes: one for numbers at home and one abroad"}
      error -> error
    end
  end

  defp one?(rows, field), do: Enum.count(rows, &(&1[field] == true)) == 1

  defp drop_classes(rows) do
    before = DestinationClasses.keys()

    with :ok <- drop(DestinationClass, [:key], rows, &DestinationClasses.used?/1),
         do: Enum.each(before -- DestinationClasses.keys(), &DestinationClasses.forget_limits/1)
  end

  ## The number format and special numbers

  defp rule, do: Repo.one(from r in NumberRule, where: is_nil(r.tenant_id))

  # nil too when the directory has not set its own yet.
  defp number_format(nil, _special), do: :ok

  defp number_format(%{} = attrs, special) do
    old = rule()
    if old && !old.from_directory, do: keep_format(old, attrs)

    # Where the directory lists none for the country, the cell's own stay; else they are in its list. Its saved ones for
    # that country are in use there no more than here.
    own = if not listed?(special, attrs["country_code"]), do: own_special(attrs["country_code"])

    none? = attrs["special_numbers"] == []
    if own && !none?, do: Repo.delete!(own)
    attrs = if own && none?, do: %{attrs | "special_numbers" => own.numbers}, else: attrs
    (old || %NumberRule{}) |> NumberRule.changeset(attrs) |> save()
  end

  defp number_format(_, _), do: {:error, "number_rules: not a record"}

  defp listed?(special, country),
    do: is_list(special) and Enum.any?(special, &match?(%{"country_code" => ^country}, &1))

  defp own_special(country) when is_binary(country),
    do: Repo.get_by(CountrySpecialNumbers, country_code: country, from_directory: false)

  defp own_special(_), do: nil

  # Companies that dialled by the cell's own format go on as they were.
  defp keep_format(old, attrs) do
    if old.special_numbers != [] and
         (attrs["special_numbers"] == [] or attrs["country_code"] != old.country_code) do
      (Repo.get_by(CountrySpecialNumbers, country_code: old.country_code) ||
         %CountrySpecialNumbers{country_code: old.country_code})
      |> Changeset.change(numbers: old.special_numbers, from_directory: false)
      |> Repo.insert_or_update!()
    end

    format = Map.delete(attrs, "special_numbers")

    if NumberRule.changeset(old, format).changes != %{} do
      now = DateTime.utc_now(:second)

      kept =
        old |> fields() |> Map.merge(%{special_numbers: [], inserted_at: now, updated_at: now})

      with_own = from r in NumberRule, where: not is_nil(r.tenant_id), select: r.tenant_id

      for id <- Repo.all(from t in Tenant, where: t.id not in subquery(with_own), select: t.id),
          do: NumberRule |> struct!(Map.put(kept, :tenant_id, id)) |> Repo.insert!()
    end
  end

  defp special_numbers(rows) do
    used? = fn row ->
      not row.from_directory and
        Repo.exists?(from r in NumberRule, where: r.country_code == ^row.country_code)
    end

    with :ok <- drop(CountrySpecialNumbers, [:country_code], rows, used?),
         do:
           write(CountrySpecialNumbers, [:country_code], rows, &CountrySpecialNumbers.changeset/2)
  end

  ## Plans

  defp plans(nil), do: {:ok, nil}

  defp plans(rows) do
    with :ok <- records(Plan, rows), {:ok, rows} <- with_ids(Plan, rows) do
      free_names(rows)
      with :ok <- write(Plan, [:id], rows, &plan/2, &%Plan{id: &1["id"]}), do: {:ok, rows}
    end
  end

  @doc false
  def with_ids(schema, rows) do
    ids = for row <- rows, do: Ecto.UUID.cast(row["id"])

    if :error in ids,
      do: {:error, "#{schema.__schema__(:source)}: id is invalid"},
      else: {:ok, Enum.zip_with(rows, ids, fn row, {:ok, id} -> %{row | "id" => id} end)}
  end

  defp plan_used?(id) do
    Repo.exists?(from t in Tenant, where: t.plan_id == ^id) or
      Repo.exists?(from r in Reseller, where: ^id in r.plan_ids)
  end

  # A feature or period of a newer directory is none here.
  defp plan(plan, row) do
    row
    |> known("features", &(&1 in Plan.features()))
    |> known("class_minutes", fn k ->
      Enum.any?(Plan.periods(), &String.ends_with?(k, "_per_" <> &1))
    end)
    |> then(&Plan.changeset(plan, &1))
  end

  defp known(row, field, known?) do
    case row do
      %{^field => %{} = map} -> %{row | field => Map.filter(map, fn {k, _} -> known?.(k) end)}
      _ -> row
    end
  end

  # A name is one plan's. The cell's own gives way; one of the directory's gets its new name after this.
  defp free_names(rows) do
    theirs = Map.new(rows, &{&1["name"], &1["id"]})
    copied = Map.values(theirs)
    plans = Repo.all(Plan)

    for %{name: name, id: id} = plan <- plans, Map.get(theirs, name, id) != id do
      taken = Map.keys(theirs) ++ Enum.map(plans, & &1.name)
      name = if id in copied, do: id, else: own_name(name, taken)
      plan |> Changeset.change(name: name) |> Repo.update!()
    end
  end

  defp own_name(name, taken) do
    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn n ->
      suffix = if n == 1, do: " (this cell)", else: " (this cell #{n})"
      String.slice(name, 0, 100 - String.length(suffix)) <> suffix
    end)
    |> Enum.find(&(&1 not in taken))
  end

  ## Limits and settings

  defp limits(nil), do: :ok

  defp limits(%{} = attrs) do
    PlatformLimits.get()
    |> PlatformLimits.changeset(Map.drop(attrs, Enum.map(@not_limits, &Atom.to_string/1)))
    |> save()
  end

  defp limits(_), do: {:error, "platform_limits: not a record"}

  defp settings(nil, _prices), do: :ok

  # The currency comes with the prices in it: without any, the cell's own prices keep theirs.
  defp settings(%{} = attrs, prices) do
    taken = if prices in [nil, []], do: @settings -- [:billing_currency], else: @settings

    attrs =
      attrs
      |> Map.take(Enum.map(taken, &Atom.to_string/1))
      |> Map.reject(fn {_, v} -> v == nil end)

    PlatformSettings |> Repo.get!(true) |> PlatformSettings.changeset(attrs) |> save()
  end

  defp settings(_, _prices), do: {:error, "platform_settings: not a record"}
end
