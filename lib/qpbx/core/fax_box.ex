defmodule QPBX.Core.FaxBox do
  @moduledoc """
  A fax box (`QPBX.Core.FaxBoxes`): where faxes to a number go. A destination like an IVR
  (`QPBX.Core.Destination` kind `fax_box`); its faxes are kept by `QPBX.Fax`, emailed as PDF to
  its recipients, and shown to the tenant's admins and to the users it names.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "fax_boxes" do
    field :tenant_id, :binary_id
    field :name, :string
    field :email_recipients, {:array, :string}, default: []
    field :user_ids, {:array, :binary_id}, default: []
    field :retention_days, :integer
    field :retry_attempts, :integer, default: 3
    field :retry_minutes, :integer, default: 5
    timestamps(type: :utc_datetime)
  end

  def changeset(box, attrs) do
    box
    |> cast(
      attrs,
      [:name, :email_recipients, :user_ids, :retention_days, :retry_attempts, :retry_minutes],
      empty_values: [""]
    )
    |> update_change(:name, &String.trim/1)
    |> update_change(:email_recipients, &tidy/1)
    |> update_change(:user_ids, &Enum.uniq/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_length(:email_recipients, max: 10)
    |> validate_change(:email_recipients, fn :email_recipients, list ->
      if Enum.all?(list, &Regex.match?(~r/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/, &1)),
        do: [],
        else: [email_recipients: "must be valid email addresses"]
    end)
    |> validate_number(:retention_days, greater_than_or_equal_to: 1, less_than_or_equal_to: 3650)
    |> validate_number(:retry_attempts, greater_than_or_equal_to: 1, less_than_or_equal_to: 10)
    |> validate_number(:retry_minutes, greater_than_or_equal_to: 1, less_than_or_equal_to: 120)
    |> unique_constraint(:name,
      name: :fax_boxes_tenant_id_name_index,
      message: "is already in use"
    )
  end

  # One address a line, or separated by commas or spaces.
  defp tidy(list) when is_list(list),
    do:
      list
      |> Enum.flat_map(&String.split(&1, ~r/[\s,;]+/, trim: true))
      |> Enum.map(&String.downcase/1)
      |> Enum.uniq()

  defp tidy(other), do: other
end
