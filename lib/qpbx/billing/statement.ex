defmodule QPBX.Billing.Statement do
  @moduledoc """
  What a customer (a reseller, or a company without one) owes for a month: a section per company
  with its lines, then the discount. A `draft` is worked out again when asked; an `approved` one
  has its number and never changes. Names and prices are copies, so it reads the same later.
  """
  use Ecto.Schema

  defmodule Line do
    @moduledoc """
    A charge: `kind` `plan` (the month), `extensions` or `minutes` (of a destination `class`).
    `amount` is `quantity` × `price`, times `days` of `month_days` for the plan and extensions;
    `used` is how many there were, what the plan includes counted too.
    """
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :kind, :string
      field :plan, :string
      field :class, :string
      field :days, :integer
      field :month_days, :integer
      field :used, :integer
      field :quantity, :integer
      field :price, :decimal
      field :amount, :decimal
    end

    @type t :: %__MODULE__{}
  end

  defmodule Section do
    @moduledoc "One company's lines on a statement."
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :tenant_id, :binary_id
      field :name, :string
      field :total, :decimal
      embeds_many :lines, QPBX.Billing.Statement.Line
    end

    @type t :: %__MODULE__{}
  end

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "billing_statements" do
    # The month's first day.
    field :month, :date
    field :tenant_id, :binary_id
    field :reseller_id, :binary_id
    field :customer_name, :string
    field :currency, :string
    embeds_many :sections, Section, on_replace: :delete
    field :subtotal, :decimal
    field :discount_percent, :decimal
    field :discount, :decimal
    field :total, :decimal
    field :status, :string, default: "draft"

    # Beside an approved one of the same month: for companies whose days came after it (`docs/BILLING.md`).
    field :further, :boolean, default: false

    # Its companies with nothing to charge when it was made: a price set later brings them on no further one.
    field :free, {:array, :binary_id}
    # Given on approval, one after the other.
    field :number, :integer
    field :approved_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}
end
