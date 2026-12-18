defmodule QPBX.Provisioning.VoipText do
  @moduledoc """
  Fanvil's text configuration format, shared by Fanvil phones and the Alcatel SP2503G (a phone
  made on Fanvil's design): `<<VOIP CONFIG FILE>>Version:2.0002`, modules in `<...>` lines, one
  `Name :value` a line with the name padded to 19 characters (longer names are cut there, which
  is how the format spells them), `<<END OF FILE>>` last.

  What both brands write the same way: the time zone (`Time Zone` in quarter hours from UTC,
  summer time by week from the POSIX rule, week 5 the last, day 0 Sunday) and the function keys
  (`Fkey<n> Type`: 0 none, 1 a memory key such as BLF, 2 a line; a BLF key's value
  `<ext>@1/bc<ext>`: account 1, "BLF/NEW CALL", the number it calls), both read from an Alcatel
  SP2503G's exported configuration and named the same in Fanvil's templates.
  """
  alias QPBX.Provisioning.PosixTz

  @doc """
  The file: `sections` in order, each `{module, settings}` (`"GLOBAL CONFIG MODULE"`), or
  `{module, heading, settings}` with a `--Heading--` line; a section without settings is left out.
  """
  @spec file([{String.t(), list()} | {String.t(), String.t(), list()}]) :: String.t()
  def file(sections) do
    body = sections |> Enum.map(&section/1) |> List.flatten()
    # No blank line between the last module and the end.
    body = if List.last(body) == "", do: Enum.drop(body, -1), else: body

    [String.pad_trailing("<<VOIP CONFIG FILE>>Version:2.0002", 61), "" | body]
    |> Kernel.++(["<<END OF FILE>>"])
    |> Enum.map_join(&(&1 <> "\n"))
  end

  defp section({_module, []}), do: []
  defp section({_module, _heading, []}), do: []
  defp section({module, settings}), do: ["<#{module}>", lines(settings), ""]

  defp section({module, heading, settings}),
    do: ["<#{module}>", String.pad_trailing("--#{heading}--", 19) <> ":", lines(settings), ""]

  @doc """
  The organization's time zone and summer time from its POSIX rule; nothing (the phone keeps
  its own) for a rule this cannot express.
  """
  @spec time(String.t() | nil) :: [{String.t(), String.t()}]
  def time(rule) do
    case PosixTz.parts(rule) do
      {minutes, summer} ->
        [
          {"Time Zone", Integer.to_string(div(minutes, 15))},
          {"Time Zone Name", "UTC" <> offset(minutes)}
        ] ++ summer(summer)

      nil ->
        []
    end
  end

  defp offset(minutes) do
    sign = if minutes < 0, do: "-", else: "+"
    h = Integer.to_string(div(abs(minutes), 60))
    if rem(minutes, 60) == 0, do: sign <> h, else: "#{sign}#{h}:#{rem(abs(minutes), 60)}"
  end

  defp summer([start, stop]),
    do:
      [{"Enable DST", "1"}, {"DST Min Offset", "60"}] ++
        transition("Start", start) ++ transition("End", stop)

  defp summer(nil), do: [{"Enable DST", "0"}]

  defp transition(which, {month, week, day, hour}),
    do: [
      {"DST #{which} Mon", Integer.to_string(month)},
      {"DST #{which} Week", Integer.to_string(week)},
      {"DST #{which} Wday", Integer.to_string(day)},
      {"DST #{which} Hour", Integer.to_string(hour)}
    ]

  @doc """
  The function keys Q-PBX manages (`QPBX.Provisioning.Settings`' keys), the first `count`: every
  one written, so a key cleared in the portal is cleared on the phone. Nothing when unmanaged.
  """
  @spec keys([QPBX.Provisioning.Settings.key()] | nil, non_neg_integer()) :: [
          {String.t(), String.t()}
        ]
  def keys(nil, _count), do: []

  def keys(keys, count) do
    keys
    |> Enum.take(count)
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {key, n} ->
      {type, value, title} =
        case key do
          {:blf, ext, label} -> {"1", "#{ext}@1/bc#{ext}", label}
          :line -> {"2", "SIP1", ""}
          :none -> {"0", "", ""}
        end

      [{"Fkey#{n} Type", type}, {"Fkey#{n} Value", value}, {"Fkey#{n} Title", title}]
    end)
  end

  # A value never spans lines: a line break in a name would start a setting of its own.
  defp lines(settings),
    do:
      for(
        {k, v} <- settings,
        do:
          String.pad_trailing(String.slice(k, 0, 19), 19) <>
            ":" <> String.replace(to_string(v), ~r/[\r\n]/, " ")
      )
end
