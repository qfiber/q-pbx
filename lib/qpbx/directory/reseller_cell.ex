defmodule QPBX.Directory.ResellerCell do
  @moduledoc "On the directory: a cell a reseller may be in (`QPBX.Directory.Resellers`), and what it has there (`ResellerUse`)."
  use Ecto.Schema

  @primary_key false
  schema "directory_reseller_cells" do
    field :reseller_id, :binary_id, primary_key: true
    field :cell_id, :binary_id, primary_key: true
    # As the cell said last.
    field :tenants, :integer, default: 0
    field :extensions, :integer, default: 0
    field :numbers, :integer, default: 0
  end
end
