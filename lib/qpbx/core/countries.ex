defmodule QPBX.Core.Countries do
  @moduledoc """
  How phones work in a country: its calling code, the prefixes people dial, and the ring tone
  callers hear. A starting point for a number format (`QPBX.Core.NumberRule`), never a default
  in force: the platform picks its country, then changes what it likes. A country not listed is
  typed by hand.

  Codes and prefixes: Google's libphonenumber metadata. Tones: FreeSWITCH's `vars.xml`, in its
  tone language (`%(on ms, off ms, Hz...)`); a country it does not list has none here.
  """

  # {code, calling code, national prefix, international prefixes, ring tone}
  @list [
    {"AE", "971", "0", ~w(00), nil},
    {"AT", "43", "0", ~w(00), nil},
    {"AU", "61", "0", ~w(0011), "%(400,200,383,417);%(400,2000,383,417)"},
    {"BE", "32", "0", ~w(00), "%(1000,3000,425)"},
    {"CA", "1", "1", ~w(011), "%(2000,4000,440,480)"},
    {"CH", "41", "0", ~w(00), nil},
    {"CN", "86", "0", ~w(00), "%(1000,4000,450)"},
    {"CY", "357", "", ~w(00), "%(1500,3000,425)"},
    {"CZ", "420", "", ~w(00), "%(1000,4000,425)"},
    {"DE", "49", "0", ~w(00), "%(1000,4000,425)"},
    {"DK", "45", "", ~w(00), "%(1000,4000,425)"},
    {"DZ", "213", "0", ~w(00), "%(1500,3500,425)"},
    {"EG", "20", "0", ~w(00), "%(2000,1000,475,375)"},
    {"ES", "34", "", ~w(00), "%(1500,3000,425)"},
    {"FI", "358", "0", ~w(00), "%(1000,4000,425)"},
    {"FR", "33", "0", ~w(00), "%(1500,3500,440)"},
    {"GB", "44", "0", ~w(00), "%(400,200,400,450);%(400,2000,400,450)"},
    {"GR", "30", "", ~w(00), nil},
    {"HK", "852", "", ~w(00), "%(400,200,440,480);%(400,3000,440,480)"},
    {"HU", "36", "06", ~w(00), "%(1250,3750,425)"},
    {"IE", "353", "0", ~w(00), nil},
    {"IL", "972", "0", ~w(00 012 013 014 015 016 017 018 019), "%(1000,3000,400)"},
    {"IN", "91", "0", ~w(00), "%(400,200,425,375);%(400,2000,425,375)"},
    {"IT", "39", "", ~w(00), nil},
    {"JO", "962", "0", ~w(00), nil},
    {"JP", "81", "0", ~w(010), "%(1000,2000,420,380)"},
    {"KR", "82", "0", ~w(001 002 005 006 008 009), "%(1000,2000,440,480)"},
    {"NL", "31", "0", ~w(00), nil},
    {"NO", "47", "", ~w(00), nil},
    {"NZ", "64", "0", ~w(00), nil},
    {"PK", "92", "0", ~w(00), "%(1000,2000,400)"},
    {"PL", "48", "", ~w(00), "%(1000,4000,425)"},
    {"PS", "970", "0", ~w(00), nil},
    {"PT", "351", "", ~w(00), nil},
    {"RO", "40", "0", ~w(00), "%(1850,4150,475,425)"},
    {"RS", "381", "0", ~w(00), "%(1000,4000,425)"},
    {"RU", "7", "8", ~w(810), "%(800,3200,425)"},
    {"SA", "966", "0", ~w(00), "%(1200,4600,425)"},
    {"SE", "46", "0", ~w(00), nil},
    {"TR", "90", "0", ~w(00), "%(2000,4000,450)"},
    {"US", "1", "1", ~w(011), "%(2000,4000,440,480)"},
    {"ZA", "27", "0", ~w(00), nil}
  ]

  # Sent to the carrier as dialled: service numbers, star numbers, 1599, 1700 and 1-800.
  @special %{"IL" => ~w(1XX *XXXX 1599XXXXXX 1700XXXXXX 180XXXXXXX)}

  # Where the country is not listed or its tone is not known: ITU-T E.180's recommended one.
  @itu_tone "%(1000,4000,425)"

  @doc """
  An E.164 number split into a listed country's calling code and the national number:
  `{"972", "35551234"}` for `+97235551234`, or nil when no listed code starts it (calling codes
  never start one another, so the first match is the country's).
  """
  def split("+" <> digits) do
    Enum.find_value(@list, fn {_, cc, _, _, _} ->
      if String.starts_with?(digits, cc),
        do: {cc, binary_part(digits, byte_size(cc), byte_size(digits) - byte_size(cc))}
    end)
  end

  def split(_), do: nil

  @doc "The countries' two-letter codes."
  def codes, do: for({code, _, _, _, _} <- @list, do: code)

  @doc "The countries whose ring tone is known."
  def with_tone, do: for({code, _, _, _, tone} <- @list, tone, do: code)

  @doc "A country's number format as attributes for `NumberRule.changeset/2`, or nil."
  def number_format(code) do
    with {code, cc, national, intl, _} <- List.keyfind(@list, code, 0) do
      %{
        country_code: cc,
        national_prefix: national,
        international_prefixes: intl,
        special_numbers: Map.get(@special, code, [])
      }
    end
  end

  @doc """
  What a caller hears while phones ring, in FreeSWITCH's tone language: the country chosen for
  it (`ring_tone` of the number format), else the one its calling code belongs to.
  """
  def ring_tone(%{ring_tone: chosen} = rule) when is_binary(chosen),
    do: tone(&(elem(&1, 0) == chosen)) || ring_tone(%{rule | ring_tone: nil})

  def ring_tone(%{country_code: cc}), do: tone(&(elem(&1, 1) == cc)) || @itu_tone

  defp tone(match?), do: with({_, _, _, _, t} <- Enum.find(@list, match?), do: t)
end
