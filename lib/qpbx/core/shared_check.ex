defmodule QPBX.Core.SharedCheck do
  @moduledoc """
  What a copy of a directory's settings (`QPBX.Core.SharedSettings`) may never do to a cell's own: make a
  refused call allowed, an expensive number cheap or a risky class not risky. Compares what is decided
  about calls before the copy and after it, in its transaction; what came from the directory is the
  directory's to change.
  """
  import Ecto.Query

  alias QPBX.Core.{CountrySpecialNumbers, DestinationClass, NumberClass, NumberRule, Plan}
  alias QPBX.Core.{Reseller, Tenant}
  alias QPBX.Repo

  @named 5
  @plan [:class_minutes, :allowed_destination_classes, :features, :usage_thresholds]

  @doc "What is decided about calls now: `check/1` takes it after the copy."
  @spec today() :: map()
  def today do
    classes = Repo.all(DestinationClass)
    {platform, countries} = countries()
    lists = Map.new(Repo.all(CountrySpecialNumbers), &{&1.country_code, &1})

    %{
      classes: Map.new(classes, &{&1.key, &1}),
      home: Enum.find(classes, & &1.home),
      abroad: Enum.find(classes, & &1.abroad),
      prefixes: Map.new(Repo.all(NumberClass), &{&1.prefix, &1}),
      countries: countries,
      special: special(lists, platform),
      plans:
        Repo.all(from p in Plan, where: p.id in subquery(from t in Tenant, select: t.plan_id)),
      resellers:
        Repo.all(
          from r in Reseller, where: r.id in subquery(from t in Tenant, select: t.reseller_id)
        )
    }
  end

  @doc "`:ok`, or what the directory lacks, for its admin to add or change there."
  @spec check(map()) :: :ok | {:refused, String.t()}
  def check(before) do
    now = today()

    case [
           prefixes(before, now),
           unlisted(before, now),
           risky(before, now),
           order(before, now),
           special_numbers(before, now),
           plans(before, now),
           resellers(before, now)
         ]
         |> Enum.reject(&is_nil/1) do
      [] -> :ok
      wrong -> {:refused, Enum.join(wrong, "; ")}
    end
  end

  # The platform's rule and the countries companies are in, the platform's while there is none.
  defp countries do
    rules = Repo.all(NumberRule)
    platform = Enum.find(rules, &is_nil(&1.tenant_id))
    companies = for %{tenant_id: "" <> _} = r <- rules, do: r.country_code
    follow? = Repo.aggregate(Tenant, :count) > length(companies)

    used = if platform && (follow? or companies == []), do: [platform.country_code], else: []

    {platform,
     %{all: Enum.uniq(companies ++ used), used: if(follow?, do: used, else: []) ++ companies}}
  end

  # As `QPBX.Core.Numbering.rule/1`: the platform's country has its list in the number format.
  defp special(lists, platform) do
    all = Map.new(lists, fn {country, l} -> {country, {l.numbers, not l.from_directory}} end)

    if platform do
      {_, own?} = Map.get(all, platform.country_code, {[], false})

      Map.put(
        all,
        platform.country_code,
        {platform.special_numbers, own? or not platform.from_directory}
      )
    else
      all
    end
  end

  ## Prefixes: each one listed before or after stands for the numbers that match no longer one

  defp prefixes(before, now) do
    before.prefixes
    |> Map.merge(now.prefixes)
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&(moved(&1, before, now) |> Enum.take(1)))
    |> named("prefixes", "list them there with the class they have here")
  end

  defp moved(prefix, before, now) do
    for default <- defaults(prefix, before.countries.all),
        {was, own?} = class_of(prefix, before, default),
        {is, _} = class_of(prefix, now, default),
        own? and was != is,
        match?(%{from_directory: false}, before.prefixes[prefix]) or
          looser?(was, is, before, now),
        do: "#{prefix} is #{was} here and #{is} on the directory"
  end

  defp class_of(prefix, at, default) do
    case Enum.find_value(byte_size(prefix)..2//-1, &at.prefixes[binary_part(prefix, 0, &1)]) do
      nil -> {at[default].key, not at[default].from_directory}
      row -> {row.class, not row.from_directory}
    end
  end

  # At home for companies in its country, abroad for the others; a short one is both.
  defp defaults(prefix, countries) do
    Enum.flat_map(countries, fn country ->
      cond do
        String.starts_with?(prefix, "+" <> country) -> [:home]
        String.starts_with?("+" <> country, prefix) -> [:home, :abroad]
        true -> [:abroad]
      end
    end)
    |> Enum.uniq()
    |> then(&if(&1 == [], do: [:home, :abroad], else: &1))
  end

  defp looser?(was, is, before, now) do
    {old, new} = {now.classes[was] || before.classes[was], now.classes[is]}

    (before.classes[was].risky and not new.risky) or place(new) < place(old) or
      Enum.any?(
        before.plans,
        &(is in &1.allowed_destination_classes and was not in &1.allowed_destination_classes)
      )
  end

  ## Classes

  defp unlisted(before, now) do
    for {field, where} <- [home: "at home", abroad: "abroad"],
        %{from_directory: false, key: was} <- [before[field]],
        now[field].key != was do
      "those #{where} are #{was} here and #{now[field].key} on the directory"
    end
    |> named("numbers of no prefix", "choose the same class for them there")
  end

  defp risky(before, now) do
    for {key, %{risky: true, from_directory: false}} <- before.classes,
        match?(%{risky: false}, now.classes[key]) do
      key
    end
    |> named("classes risky here and not on the directory", "mark them there")
  end

  # Numbers rung at once are admitted on their costliest class.
  defp order(before, now) do
    kept = for {key, c} <- before.classes, there = now.classes[key], do: {c, there}

    for {a, a_there} <- kept, {b, b_there} <- kept, place(a) < place(b) do
      if place(a_there) > place(b_there) and not (a.from_directory and b.from_directory),
        do: "#{b.key} is after #{a.key} here and before it on the directory"
    end
    |> Enum.filter(& &1)
    |> named("order of classes", "give them the same order there")
  end

  # As `QPBX.Core.DestinationClasses.list/0`.
  defp place(class), do: {class.position, class.key}

  ## Special numbers, which skip a plan's classes

  defp special_numbers(before, now) do
    first? = match?(%{from_directory: false}, before.home)

    countries = Enum.sort(Enum.uniq(before.countries.used ++ Map.keys(before.special)))

    for(
      country <- countries,
      {was, own?} = Map.get(before.special, country, {[], first?}),
      {is, _} = Map.get(now.special, country, {[], false}),
      own? and (was != [] or country in before.countries.used),
      text = differ(was -- is, is -- was),
      do: "country #{country}: #{text}"
    )
    |> named("special numbers", "make the lists alike")
  end

  defp differ([], []), do: nil
  defp differ(gone, []), do: "#{few(gone)} only here"
  defp differ([], new), do: "#{few(new)} only on the directory"
  defp differ(gone, new), do: differ(gone, []) <> ", " <> differ([], new)

  ## Plans: after leaving a directory its plans are the cell's own, with the same ids

  defp plans(before, now) do
    after_copy = for %{from_directory: true} = p <- now.plans, into: %{}, do: {p.id, p}

    fields = Plan.limits() ++ @plan

    for(
      %{from_directory: false} = p <- before.plans,
      copy = after_copy[p.id],
      Map.take(p, fields) != Map.take(copy, fields),
      do: p.name
    )
    |> named("plans companies here are on, other than the directory's", "make them alike")
  end

  # The same for its resellers: suspended or limited here since, they are not let go by the copy.
  defp resellers(before, now) do
    after_copy = for %{from_directory: true} = r <- now.resellers, into: %{}, do: {r.id, r}
    decided = &{Map.take(&1, Reseller.limits()), &1.suspended_at != nil}

    for(
      %{from_directory: false} = r <- before.resellers,
      copy = after_copy[r.id],
      decided.(r) != decided.(copy),
      do: r.name
    )
    |> named(
      "resellers of companies here, limited or suspended other than on the directory",
      "make them alike"
    )
  end

  @doc false
  def named([], _what, _advice), do: nil
  def named(all, what, advice), do: "#{what}: #{few(all)}: #{advice}"

  defp few(all) do
    more = length(all) - @named
    shown = all |> Enum.take(@named) |> Enum.join(", ")
    if more > 0, do: "#{shown} and #{more} more", else: shown
  end
end
