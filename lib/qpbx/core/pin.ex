defmodule QPBX.Core.Pin do
  @moduledoc """
  PINs typed on a phone (voicemail mailboxes, conference rooms): 4 to 10 digits, not the
  obvious ones scanners try first, stored as an Argon2 hash.
  """
  import Ecto.Changeset

  @doc """
  Checks the virtual `field` (a PIN typed in) and, when valid, puts its hash in `hash_field`
  and drops the PIN from the changes.
  """
  @spec put_hash(Ecto.Changeset.t(), atom(), atom()) :: Ecto.Changeset.t()
  def put_hash(cs, field, hash_field) do
    cs =
      cs
      |> validate_format(field, ~r/\A\d{4,10}\z/, message: "4 to 10 digits")
      |> validate_change(field, fn ^field, pin ->
        if weak?(pin), do: [{field, "too easy to guess"}], else: []
      end)

    case cs do
      %{valid?: true, changes: %{^field => pin}} ->
        cs |> put_change(hash_field, Argon2.hash_pwd_salt(pin)) |> delete_change(field)

      cs ->
        cs
    end
  end

  @doc "Whether `pin` matches `hash` (the same work when there is no hash)."
  @spec ok?(String.t() | nil, String.t() | nil) :: boolean()
  def ok?(hash, pin) when is_binary(hash) and is_binary(pin), do: Argon2.verify_pass(pin, hash)
  def ok?(_, _), do: Argon2.no_user_verify() && false

  defp weak?(pin) do
    length(Enum.uniq(String.graphemes(pin))) == 1 or
      String.contains?("01234567890", pin) or String.contains?("09876543210", pin)
  end
end
