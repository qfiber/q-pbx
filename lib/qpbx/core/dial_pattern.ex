defmodule QPBX.Core.DialPattern do
  @moduledoc """
  Dial-rule patterns written the way people dial (`QPBX.Core.DialRules`), compiled against a
  tenant's `NumberRule` so that the local and the E.164 forms of a number are one rule.

  Syntax: digits; `X` any digit; `N` 2-9 and `Z` 1-9 (as in FreePBX); `[2-9]`, `[135]` or
  `[2-489]` one of those digits; a final `.` one or more digits of anything. Spaces, dashes and brackets are
  ignored. A pattern starts with `+` (E.164), an international prefix (`00`: numbers abroad,
  never the home country unless its code follows), the national prefix (`0`: numbers at home)
  or, when the rule has an area code, a local number.

  Compiled: `tokens` (after the `+`), `open` (a final `.`), `abroad` (the home country excluded).
  """
  alias QPBX.Core.{NumberRule, Numbers}

  defstruct [:source, :tokens, :open, :abroad, :home]

  @type t :: %__MODULE__{}

  @doc "The pattern as stored: separators removed, letters upper case."
  def normalize(text) when is_binary(text),
    # A dash inside brackets is a range ([2-4]), elsewhere a separator.
    do: text |> String.replace(~r/[\s()]|-(?![^\[]*\])/, "") |> String.upcase()

  def normalize(_), do: ""

  @doc """
  `{:ok, pattern}` or `{:error, {message, bindings}}` (a validation message, translated by the
  portal like a changeset error).
  """
  def compile(text, %NumberRule{} = rule) do
    source = normalize(text)

    with {:ok, plus?, tokens, open} <- tokenize(source),
         {:ok, tokens, abroad} <- to_e164(plus?, tokens, rule) do
      {:ok,
       %__MODULE__{
         source: source,
         tokens: tokens,
         open: open,
         abroad: abroad,
         home: rule.country_code
       }}
    end
  end

  defp tokenize(""), do: {:error, {"enter a pattern", []}}
  defp tokenize("+" <> rest), do: tokens(rest, true)
  defp tokenize(s), do: tokens(s, false)

  defp tokens(s, plus?) do
    {body, open} =
      if String.ends_with?(s, "."), do: {String.slice(s, 0..-2//1), true}, else: {s, false}

    case scan(body, []) do
      {:ok, []} when not open -> {:error, {"enter a pattern", []}}
      {:ok, tokens} -> {:ok, plus?, tokens, open}
      :error -> {:error, {"use digits, X, N, Z, [2-9] and a dot at the end only", []}}
    end
  end

  defp scan("", acc), do: {:ok, Enum.reverse(acc)}
  defp scan(<<d, rest::binary>>, acc) when d in ?0..?9, do: scan(rest, [{:digit, d} | acc])
  defp scan("X" <> rest, acc), do: scan(rest, [{:set, ?0..?9} | acc])
  defp scan("N" <> rest, acc), do: scan(rest, [{:set, ?2..?9} | acc])
  defp scan("Z" <> rest, acc), do: scan(rest, [{:set, ?1..?9} | acc])

  defp scan("[" <> rest, acc) do
    with [all, inner] <- Regex.run(~r/\A([\d-]+)\]/, rest),
         {:ok, set} <- bracket(inner) do
      scan(drop(rest, all), [{:set, set} | acc])
    else
      _ -> :error
    end
  end

  defp scan(_, _acc), do: :error

  # [2-4] a range, [238] those digits, [2-489] both at once (as FreePBX writes them).
  defp bracket(<<lo, ?-, hi>>) when lo in ?0..?9 and hi in ?0..?9 and lo <= hi, do: {:ok, lo..hi}
  defp bracket(inner), do: bracket_digits(inner, [])

  defp bracket_digits(<<lo, ?-, hi, rest::binary>>, acc)
       when lo in ?0..?9 and hi in ?0..?9 and lo <= hi,
       do: bracket_digits(rest, acc ++ Enum.to_list(lo..hi))

  defp bracket_digits(<<d, rest::binary>>, acc) when d in ?0..?9,
    do: bracket_digits(rest, acc ++ [d])

  defp bracket_digits("", [_ | _] = acc), do: {:ok, acc |> Enum.uniq() |> Enum.sort()}
  defp bracket_digits(_, _acc), do: :error

  defp drop(s, prefix), do: binary_part(s, byte_size(prefix), byte_size(s) - byte_size(prefix))

  # The digits written before the first wildcard decide which kind of number it is.
  defp to_e164(true, tokens, _rule), do: {:ok, tokens, false}

  defp to_e164(false, tokens, rule) do
    lead =
      for({:digit, d} <- Enum.take_while(tokens, &match?({:digit, _}, &1)), into: "", do: <<d>>)

    intl = Enum.find(by_length(rule.international_prefixes), &String.starts_with?(lead, &1))

    national =
      rule.national_prefix not in [nil, ""] and String.starts_with?(lead, rule.national_prefix)

    cc = digits(rule.country_code)

    cond do
      intl ->
        rest = Enum.drop(tokens, String.length(intl))
        {:ok, rest, not String.starts_with?(drop(lead, intl), rule.country_code)}

      national ->
        {:ok, cc ++ Enum.drop(tokens, String.length(rule.national_prefix)), false}

      rule.area_code not in [nil, ""] ->
        {:ok, cc ++ digits(rule.area_code) ++ tokens, false}

      true ->
        {:error,
         {"start with %{national} for numbers at home, %{international} for numbers abroad, or +",
          start_hint(rule)}}
    end
  end

  defp digits(s), do: for(<<d <- s>>, do: {:digit, d})
  defp by_length(prefixes), do: Enum.sort_by(prefixes || [], &(-String.length(&1)))

  defp start_hint(%NumberRule{} = rule),
    do: [national: rule.national_prefix || "", international: hd(rule.international_prefixes)]

  @doc "Whether an E.164 number matches."
  def matches?(%__MODULE__{} = p, "+" <> digits) do
    chars = String.to_charlist(digits)
    n = length(p.tokens)

    not (p.abroad and String.starts_with?(digits, p.home)) and
      if(p.open, do: length(chars) > n, else: length(chars) == n) and
      Enum.zip(p.tokens, chars) |> Enum.all?(&fits?/1)
  end

  def matches?(_, _), do: false

  defp fits?({{:digit, d}, c}), do: d == c
  defp fits?({{:set, set}, c}), do: c in set

  @doc """
  How exact a pattern is, for "the most exact pattern wins": the digits it fixes, then a fixed
  length over an open one, then digits limited by a range.
  """
  def specificity(%__MODULE__{} = p) do
    fixed = Enum.count(p.tokens, &match?({:digit, _}, &1))
    limited = Enum.count(p.tokens, &(match?({:set, _}, &1) and &1 != {:set, ?0..?9}))
    {fixed, if(p.open, do: 0, else: 1), limited}
  end

  @doc "Two numbers the pattern matches, written the way the tenant dials them."
  # Any number at all: one at home, one abroad.
  def examples(%__MODULE__{tokens: [], abroad: false}, %NumberRule{} = rule),
    do: [
      Numbers.display("+" <> rule.country_code <> "31234567", rule),
      Numbers.display("+441234567890", rule)
    ]

  def examples(%__MODULE__{} = p, %NumberRule{} = rule) do
    for filler <- [~c"1234567890", ~c"9876543210"] do
      # The wildcards take the filler's digits in turn.
      {body, _} =
        Enum.map_reduce(p.tokens, filler, fn
          {:digit, d}, rest -> {d, rest}
          t, [c | rest] -> {pick(t, c, filler == ~c"1234567890"), rest ++ [c]}
        end)

      tail = if p.open, do: Enum.take(filler, 7), else: []
      # A pattern for numbers abroad that fixes no country: a foreign country code first.
      lead = if p.abroad and body == [], do: ~c"44", else: []
      Numbers.display("+" <> List.to_string(lead ++ body ++ tail), rule)
    end
    |> Enum.uniq()
  end

  defp pick({:digit, d}, _c, _low), do: d

  defp pick({:set, set}, c, _low) when is_struct(set, Range),
    do: if(c in set, do: c, else: set.first)

  defp pick({:set, set}, c, low),
    do: if(c in set, do: c, else: if(low, do: hd(set), else: List.last(set)))
end
