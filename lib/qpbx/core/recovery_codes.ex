defmodule QPBX.Core.RecoveryCodes do
  @moduledoc """
  2FA recovery codes: ten single-use codes handed to a person when 2FA is set up (and when they
  ask for new ones), for signing in without their phone. Shown once; stored as SHA-256 (each is
  50 random bits, so a slow hash adds nothing). A code is typed at the 2FA step in place of the
  6-digit code; using one removes it.
  """
  @count 10
  @alphabet ~c"abcdefghjkmnpqrstuvwxyz23456789"

  @doc "New codes, as shown (`xxxxx-xxxxx`), and their hashes to store."
  def generate do
    codes = for _ <- 1..@count, do: code()
    {codes, Enum.map(codes, &hash/1)}
  end

  @doc "True for text shaped like a recovery code (not a 6-digit TOTP code)."
  def shaped?(text), do: String.length(normalize(text)) == 10

  @doc "The stored hashes without the one matching `text`: `{:ok, rest}` or `:error`."
  def take(hashes, text) do
    h = hash(text)

    case Enum.find(hashes, &Plug.Crypto.secure_compare(&1, h)) do
      nil -> :error
      found -> {:ok, List.delete(hashes, found)}
    end
  end

  defp code do
    {a, b} = 10 |> chars([]) |> Enum.split(5)
    "#{a}-#{b}"
  end

  # Random characters from the strong generator; values beyond the alphabet are drawn again,
  # so every character is equally likely.
  defp chars(0, acc), do: acc

  defp chars(n, acc) do
    <<v::5, _::3>> = :crypto.strong_rand_bytes(1)

    if v < length(@alphabet),
      do: chars(n - 1, [Enum.at(@alphabet, v) | acc]),
      else: chars(n, acc)
  end

  defp hash(text), do: :crypto.hash(:sha256, normalize(text)) |> Base.encode16(case: :lower)
  defp normalize(text), do: text |> String.downcase() |> String.replace(~r/[^a-z0-9]/, "")
end
