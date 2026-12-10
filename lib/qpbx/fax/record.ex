defmodule QPBX.Fax.Record do
  @moduledoc "A fax a fax box received, or a fax call that failed there (`QPBX.Fax`)."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "faxes" do
    field :tenant_id, :binary_id
    field :fax_box_id, :binary_id
    field :direction, :string, default: "in"
    field :status, :string
    field :remote_number, :string
    field :remote_station, :string
    field :local_number, :string
    field :pages, :integer, default: 0
    field :duration, :integer
    field :result_code, :string
    field :result_text, :string
    field :ecm, :boolean
    field :storage_key, :string, redact: true
    field :size, :integer
    field :call_id, :binary_id
    field :received_at, :utc_datetime
    field :attempts, :integer, default: 0
    field :original_key, :string, redact: true
    field :filename, :string
    field :sent_by, :string
    field :report_email, :string, redact: true
    # Sent by email (`QPBX.Fax.ByMail`): which message, so that it is faxed once.
    field :message_key, :string, redact: true
    timestamps(type: :utc_datetime)
  end
end
