defmodule QPBX.Core.FeatureCode do
  @moduledoc "A tenant's own code for a feature (`QPBX.Core.FeatureCodes`), where it differs from the default."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "feature_codes" do
    field :tenant_id, :binary_id
    field :name, :string
    field :code, :string
    timestamps(type: :utc_datetime)
  end
end
