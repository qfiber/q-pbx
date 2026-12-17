defmodule QPBX.Core.Formats do
  @moduledoc """
  The shapes of typed values checked in more than one place: an email address, and a short
  number dialled inside a tenant (extension, ring group, parking); numbers within limits.
  """
  import Ecto.Changeset

  # Anchored with \A and \z: `$` would let a trailing newline through.
  @email ~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/
  # 2 to 6 digits, not starting with 0 (0 dials out in most countries) or * (feature codes).
  @short ~r/\A[1-9]\d{1,5}\z/

  @doc "An email address, roughly: something@something.tld, no spaces."
  def email?(value), do: is_binary(value) and Regex.match?(@email, value)

  @doc "A tenant's short number: 2 to 6 digits, not starting with 0."
  def short_number?(value), do: is_binary(value) and Regex.match?(@short, value)

  def validate_email(cs, field, message \\ "must be a valid email"),
    do: validate_format(cs, field, @email, message: message)

  def validate_short_number(cs, field),
    do: validate_format(cs, field, @short, message: "must be 2 to 6 digits, not starting with 0")

  @doc "Numbers within limits: `[field: {least, most}]`."
  def validate_ranges(cs, ranges) do
    Enum.reduce(ranges, cs, fn {field, {min, max}}, cs ->
      validate_number(cs, field, greater_than_or_equal_to: min, less_than_or_equal_to: max)
    end)
  end
end
