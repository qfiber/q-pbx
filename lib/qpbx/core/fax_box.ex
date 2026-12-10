defmodule QPBX.Core.FaxBox do
  @moduledoc """
  A fax box (`QPBX.Core.FaxBoxes`): where faxes to a number go. A destination like an IVR
  (`QPBX.Core.Destination` kind `fax_box`); its faxes are kept by `QPBX.Fax`, emailed as PDF to
  its recipients, and shown to the tenant's admins and to the users it names. `allowed_senders`
  may send faxes from it by email (`QPBX.Fax.ByMail`): addresses, or whole domains.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Formats

  @domain ~r/\A([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*\z/

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "fax_boxes" do
    field :tenant_id, :binary_id
    field :name, :string
    field :email_recipients, {:array, :string}, default: []
    field :allowed_senders, {:array, :string}, default: []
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
      [
        :name,
        :email_recipients,
        :allowed_senders,
        :user_ids,
        :retention_days,
        :retry_attempts,
        :retry_minutes
      ],
      empty_values: [""]
    )
    |> update_change(:name, &String.trim/1)
    |> update_change(:email_recipients, &tidy/1)
    |> update_change(:allowed_senders, &(&1 |> tidy() |> domains()))
    |> update_change(:user_ids, &Enum.uniq/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_length(:email_recipients, max: 10)
    |> validate_change(:email_recipients, fn :email_recipients, list ->
      if Enum.all?(list, &Formats.email?/1),
        do: [],
        else: [email_recipients: "must be valid email addresses"]
    end)
    |> validate_length(:allowed_senders, max: 200)
    |> validate_change(:allowed_senders, &allowed_senders/2)
    |> validate_number(:retention_days, greater_than_or_equal_to: 1, less_than_or_equal_to: 3650)
    |> validate_number(:retry_attempts, greater_than_or_equal_to: 1, less_than_or_equal_to: 10)
    |> validate_number(:retry_minutes, greater_than_or_equal_to: 1, less_than_or_equal_to: 120)
    |> unique_constraint(:name,
      name: :fax_boxes_tenant_id_name_index,
      message: "is already in use"
    )
  end

  # Everyone has an address there: allowing the whole domain would let anyone fax at the
  # organization's cost.
  @public_mail ~w(gmail.com googlemail.com outlook.com hotmail.com live.com msn.com yahoo.com
                  ymail.com icloud.com me.com mac.com aol.com proton.me protonmail.com gmx.com
                  gmx.net gmx.de web.de mail.com mail.ru yandex.com yandex.ru zoho.com qq.com
                  163.com walla.co.il walla.com 012.net.il netvision.net.il bezeqint.net)

  defp allowed_senders(field, list) do
    cond do
      public = Enum.find(list, &(&1 in @public_mail)) ->
        [
          {field,
           {"%{domain} is a public mail service: list the addresses instead", domain: public}}
        ]

      Enum.all?(list, &(Formats.email?(&1) or &1 =~ @domain)) ->
        []

      true ->
        [{field, "must be email addresses or domains"}]
    end
  end

  # "@acme.com" is how people write a whole domain.
  defp domains(list) when is_list(list),
    do: list |> Enum.map(&String.replace_prefix(&1, "@", "")) |> Enum.uniq()

  defp domains(other), do: other

  # One address a line, or separated by commas or spaces.
  defp tidy(list) when is_list(list),
    do:
      list
      |> Enum.flat_map(&String.split(&1, ~r/[\s,;]+/, trim: true))
      |> Enum.map(&String.downcase/1)
      |> Enum.uniq()

  defp tidy(other), do: other
end
