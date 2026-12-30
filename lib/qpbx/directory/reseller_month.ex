defmodule QPBX.Directory.ResellerMonth do
  @moduledoc "On the directory: a reseller that was let into a cell at some time in a month, with its name then (`QPBX.Directory.Resellers.noted/2`)."
  use Ecto.Schema

  @primary_key false
  schema "directory_reseller_months" do
    field :cell_id, :binary_id, primary_key: true
    field :reseller_id, :binary_id, primary_key: true
    # Its first day.
    field :month, :date, primary_key: true
    field :name, :string
    # The cell's name: one invited anew has another id.
    field :cell, :string
  end
end
