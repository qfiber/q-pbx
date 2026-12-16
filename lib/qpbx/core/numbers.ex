defmodule QPBX.Core.Numbers do
  @moduledoc """
  Number handling with a tenant's `NumberRule`: what people dial or type into E.164, E.164
  back into the national way of writing it, the destination class of a number, and the number
  a route sends to its carrier. Pure functions; callers load the rule, classes and routes.
  """
  alias QPBX.Core.{NumberRule, OutboundRoute}

  @valid ~r/\A\+[1-9]\d{6,14}\z/

  @doc """
  `{:ok, e164}` or `:error`. Accepts +E.164, an international prefix (00, 012…), the national
  prefix (0), or, when the rule has an area code, a local number without it. Spaces, dashes,
  dots and brackets are ignored.

  Short national forms (1-800, star numbers) are the rule's special numbers (`special?/2`).
  """
  def to_e164(input, %NumberRule{} = rule) when is_binary(input) do
    s = String.replace(input, ~r/[\s\-.()\/]/, "")

    candidate = expand(s, rule)

    if candidate && Regex.match?(@valid, candidate), do: {:ok, candidate}, else: :error
  end

  @doc "How a number is shown to the tenant: national form at home, international prefix abroad."
  def display("+" <> digits = e164, %NumberRule{} = rule) do
    shown =
      if home?(digits, rule),
        do: (rule.national_prefix || "") <> drop(digits, rule.country_code),
        else: hd(rule.international_prefixes) <> digits

    if shown == "", do: e164, else: shown
  end

  def display(other, _rule), do: other

  @doc """
  The destination class, from call control's platform data: the longest matching prefix of
  `classes` (`[{prefix, class}]`), else `home_class` or `abroad_class`.
  """
  def classify("+" <> digits = e164, %NumberRule{} = rule, platform) do
    case platform.classes
         |> Enum.filter(fn {prefix, _} -> String.starts_with?(e164, prefix) end)
         |> Enum.max_by(&String.length(elem(&1, 0)), fn -> nil end) do
      {_, class} -> class
      nil -> if home?(digits, rule), do: platform.home_class, else: platform.abroad_class
    end
  end

  # Before the platform sets its country nothing is at home.
  defp home?(_digits, %NumberRule{country_code: nil}), do: false
  defp home?(digits, rule), do: String.starts_with?(digits, rule.country_code)

  @doc "The first enabled route (by position) with a matching prefix; a route without prefixes matches all."
  def select_route(e164, routes) do
    routes
    |> Enum.filter(& &1.enabled)
    |> Enum.sort_by(& &1.position)
    |> Enum.find(fn r ->
      r.prefixes == [] or Enum.any?(r.prefixes, &String.starts_with?(e164, &1))
    end)
  end

  @doc """
  Whether a dialled number is one of the rule's special numbers (sent to the carrier as
  dialled): a pattern of the same length, digits, `*` and `#` as they are, `X` any digit.
  """
  def special?(dialled, %NumberRule{special_numbers: patterns}) when is_binary(dialled),
    do: Enum.any?(patterns || [], &matches?(&1, dialled))

  def special?(_, _), do: false

  defp matches?(pattern, dialled) do
    String.length(pattern) == String.length(dialled) and
      Enum.zip(String.graphemes(pattern), String.graphemes(dialled))
      |> Enum.all?(fn
        {"X", d} -> d =~ ~r/\A\d\z/
        {c, c} -> true
        _ -> false
      end)
  end

  @doc "The number sent to the carrier: E.164 as is, or the digits after `strip_digits` with `add_prefix` in front."
  def carrier_number(%OutboundRoute{strip_digits: 0, add_prefix: ""}, e164), do: e164

  def carrier_number(%OutboundRoute{strip_digits: n, add_prefix: add}, "+" <> digits),
    do: (add || "") <> String.slice(digits, n..-1//1)

  defp expand("+" <> _ = s, _rule), do: s

  defp expand(s, rule) do
    intl = Enum.find(by_length(rule.international_prefixes), &String.starts_with?(s, &1))

    national =
      rule.national_prefix not in [nil, ""] and String.starts_with?(s, rule.national_prefix)

    cond do
      intl ->
        "+" <> drop(s, intl)

      rule.country_code == nil ->
        nil

      national ->
        "+" <> rule.country_code <> drop(s, rule.national_prefix)

      rule.area_code && Regex.match?(~r/\A[1-9]\d{4,}\z/, s) ->
        "+" <> rule.country_code <> rule.area_code <> s

      true ->
        nil
    end
  end

  defp by_length(prefixes), do: Enum.sort_by(prefixes, &(-String.length(&1)))
  defp drop(s, prefix), do: binary_part(s, byte_size(prefix), byte_size(s) - byte_size(prefix))
end
