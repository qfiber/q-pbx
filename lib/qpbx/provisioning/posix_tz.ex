defmodule QPBX.Provisioning.PosixTz do
  @moduledoc """
  A time zone (`Asia/Jerusalem`) as the POSIX rule phones take (Grandstream P64), from the
  system's tzdata: the last line of the zone file (`IST-2IDT,M3.4.4/26,M10.5.0`). Written the
  way the phone writes its own: every transition time as hh:mm:ss, a time of 24:00 or later as
  the next day (`M3.4.4/26` is `M3.4.5/02:00:00`), and numeric names (`<+04>`) as letters.
  """

  @doc "The rule for `tz`, or nil (no such zone, or a rule this cannot rewrite)."
  @spec rule(String.t() | nil, String.t()) :: String.t() | nil
  def rule(tz, root \\ "/usr/share/zoneinfo")

  # sobelow_skip ["Traversal.FileModule"]
  # The zone name is letters, digits, _ + - and / only (no dots): it stays under root.
  def rule(tz, root) when is_binary(tz) do
    with true <- Regex.match?(~r/\A[A-Za-z0-9_+\-]+(\/[A-Za-z0-9_+\-]+)*\z/, tz),
         {:ok, data} <- File.read(Path.join(root, tz)),
         "TZif" <> _ <- data,
         [last | _] <- data |> String.trim_trailing() |> String.split("\n") |> Enum.reverse(),
         true <- last != "" and String.printable?(last) do
      rewrite(last)
    else
      _ -> nil
    end
  end

  def rule(_tz, _root), do: nil

  @doc """
  A rule's parts for phones that take them apart (#82): `{minutes, summer}`, the offset from UTC
  in minutes (east of UTC positive, the way people write it) and the summer time transitions as
  `[{month, week, day, hour}, {month, week, day, hour}]` (week 5 the last, day 0 Sunday, as in
  `Mm.w.d`), or nil without summer time; nil for no rule.
  """
  @spec parts(String.t() | nil) ::
          {integer(), [{pos_integer(), pos_integer(), 0..6, 0..23}] | nil} | nil
  def parts(rule) do
    with true <- is_binary(rule),
         [_, sign, h | m] <- Regex.run(~r/\A[A-Za-z]+([+-]?)(\d+)(?::(\d+))?/, rule) do
      # POSIX counts west of UTC as positive.
      minutes =
        (String.to_integer(h) * 60 + String.to_integer(List.first(m, "0"))) *
          if(sign == "-", do: 1, else: -1)

      {minutes, summer(rule)}
    else
      _ -> nil
    end
  end

  # `Mm.w.d/hh:mm:ss` (`rewrite/1` has moved a time past midnight to the next day).
  defp summer(rule) do
    case Regex.scan(~r/,M(\d+)\.(\d)\.(\d)\/(\d+):/, rule, capture: :all_but_first) do
      [_, _] = both ->
        for t <- both, do: t |> Enum.map(&String.to_integer/1) |> List.to_tuple()

      _ ->
        nil
    end
  end

  @doc false
  def rewrite(rule) do
    [zone | transitions] = String.split(rule, ",")
    # The first numeric name is standard time's, the second summer time's.
    zone = Enum.reduce(["LST", "LDT"], zone, &String.replace(&2, ~r/<[^>]+>/, &1, global: false))

    if Enum.all?(transitions, &Regex.match?(~r/\AM\d+\.\d\.\d(\/-?\d+(:\d+){0,2})?\z/, &1)),
      do: Enum.join([zone | Enum.map(transitions, &transition/1)], ",")
  end

  # Mm.w.d[/time]: the time as hh:mm:ss; 24:00 or later on the next day (not past Saturday,
  # which would change the week it counts in: left as it is then).
  defp transition(t) do
    [date | time] = String.split(t, "/")

    [h, m, s] =
      time |> List.first("2") |> String.split(":") |> Enum.map(&String.to_integer/1) |> pad()

    ["M" <> month, week, day] = String.split(date, ".")
    day = String.to_integer(day)

    {day, h} = if h >= 24 and day < 6, do: {day + 1, h - 24}, else: {day, h}

    "M#{month}.#{week}.#{day}/" <>
      Enum.map_join([h, m, s], ":", &(&1 |> Integer.to_string() |> String.pad_leading(2, "0")))
  end

  defp pad([h]), do: [h, 0, 0]
  defp pad([h, m]), do: [h, m, 0]
  defp pad(hms), do: hms
end
