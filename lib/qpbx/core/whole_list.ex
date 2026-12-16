defmodule QPBX.Core.WholeList do
  @moduledoc "A record's embedded list (menu keys, open hours) given whole, by the API or a form."
  import Ecto.Changeset

  @doc """
  `Ecto.Changeset.cast_embed/3` (its options) for the list `field`: what is given is the whole list, not merged with the saved one. None left is cast against the saved one, so that
  removing the last is a change.
  """
  def cast(cs, field, opts) do
    whole = cast_embed(%{cs | data: Map.put(cs.data, field, [])}, field, opts)
    if get_field(whole, field) == [], do: cast_embed(cs, field, opts), else: whole
  end
end
