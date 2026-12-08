defmodule QPBX.Telephony.Voicemail.Mailbox do
  @moduledoc "An extension's mailbox: PIN (hashed), email for new messages."
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Formats, Pin}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "mailboxes" do
    field :tenant_id, :binary_id
    field :extension_id, :binary_id
    field :enabled, :boolean, default: true
    field :pin, :string, virtual: true, redact: true
    field :pin_hash, :string, redact: true
    field :email, :string
    field :attach_audio, :boolean, default: true
    timestamps(type: :utc_datetime)
  end

  def changeset(mb, attrs) do
    mb
    |> cast(attrs, [:enabled, :pin, :email, :attach_audio])
    |> update_change(:email, &(&1 && String.trim(&1)))
    |> Formats.validate_email(:email)
    |> validate_length(:email, max: 254)
    |> Pin.put_hash(:pin, :pin_hash)
    |> validate_required([:pin_hash], message: "set a PIN")
    |> unique_constraint(:extension_id)
  end

  def pin_ok?(%__MODULE__{pin_hash: hash}, pin), do: Pin.ok?(hash, pin)
  def pin_ok?(_, pin), do: Pin.ok?(nil, pin)
end
