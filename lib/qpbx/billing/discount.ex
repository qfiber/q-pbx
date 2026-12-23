defmodule QPBX.Billing.Discount do
  @moduledoc "A percentage off the whole statement of a reseller or of a company without one."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "billing_discounts" do
    field :tenant_id, :binary_id
    field :reseller_id, :binary_id
    field :percent, :decimal
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  def changeset(discount, attrs) do
    discount
    |> cast(attrs, [:percent])
    |> validate_required([:percent])
    |> validate_number(:percent, greater_than: 0, less_than_or_equal_to: 100)
    |> validate_change(:percent, fn f, d ->
      if Decimal.equal?(d, Decimal.round(d, 2)), do: [], else: [{f, "has too many decimals"}]
    end)
    |> unique_constraint(:tenant_id)
    |> unique_constraint(:reseller_id)
  end
end
