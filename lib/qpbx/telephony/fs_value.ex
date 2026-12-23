defmodule QPBX.Telephony.FsValue do
  @moduledoc """
  What FreeSWITCH gives as text (events, call records). A caller's name comes from outside in any
  encoding, and FreeSWITCH cuts some in the middle of a letter: bytes that are not UTF-8 are
  dropped, since neither PostgreSQL nor JSON takes them.
  """

  @doc "A URL-encoded value."
  @spec decode(term) :: String.t()
  def decode(value),
    do:
      value
      |> to_string()
      |> URI.decode()
      |> String.replace_invalid("")
      |> String.replace("\0", "")

  @doc "A JSON document."
  @spec json(binary) :: {:ok, term} | {:error, Jason.DecodeError.t()}
  def json(body), do: body |> String.replace_invalid("") |> Jason.decode()
end
