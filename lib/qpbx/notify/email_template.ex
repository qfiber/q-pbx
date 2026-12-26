defmodule QPBX.Notify.EmailTemplate do
  @moduledoc "A reworded email (`QPBX.Notify.EmailTemplates`): subject and text for a kind and language."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "email_templates" do
    field :kind, :string
    field :locale, :string
    field :subject, :string
    field :body, :string
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(t, attrs) do
    t
    |> cast(attrs, [:subject, :body])
    |> update_change(:subject, &String.trim/1)
    |> validate_required([:subject, :body])
    |> validate_length(:subject, max: 200)
    |> validate_length(:body, max: 5000)
    |> validate_format(:subject, ~r/\A[^\r\n]*\z/, message: "must be one line")
  end
end
