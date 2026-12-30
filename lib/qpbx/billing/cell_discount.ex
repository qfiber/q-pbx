defmodule QPBX.Billing.CellDiscount do
  @moduledoc "On a directory: the percentage off a company without a reseller, as its cell said last (`QPBX.Billing.Source`)."
  use Ecto.Schema

  @primary_key false
  schema "billing_cell_discounts" do
    field :cell_id, :binary_id, primary_key: true
    field :tenant_id, :binary_id, primary_key: true
    field :percent, :decimal
  end
end
