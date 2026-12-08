defmodule QPBX.Notify.Push.Fields do
  @moduledoc """
  The push message's fields as the Meow relay contract allows them (`docs/mobile-architecture.md`
  5.2 in Meow), for both senders: the gateway (`Push.Gateway`) and UnifiedPush (`Push.WebPush`).
  """

  @doc "An extension or SIP login: at most 64 of A-Z a-z 0-9 . _ + * -."
  def extension(e),
    do: e |> to_string() |> String.replace(~r/[^A-Za-z0-9._+*-]/, "") |> String.slice(0, 64)

  @doc "A caller number: at most 64 of A-Z a-z 0-9 + * # . _ @ : ( ) - and space; \"\" for none."
  def caller_number(nil), do: ""

  def caller_number(n),
    do: n |> to_string() |> String.replace(~r/[^A-Za-z0-9+*#._@:() -]/, "") |> String.slice(0, 64)

  @doc "Text without control characters, at most `max` characters; nil stays nil."
  def text(nil, _), do: nil

  def text(t, max),
    do: t |> to_string() |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.slice(0, max)
end
