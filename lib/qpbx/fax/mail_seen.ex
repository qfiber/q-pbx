defmodule QPBX.Fax.MailSeen do
  @moduledoc """
  Which emails became faxes already, as hashes of the message and the number. Kept apart from the
  faxes: a box may keep those for a day, while a signed message proves itself for longer, and
  anyone who was sent a copy could send it in again.
  """
  use Ecto.Schema
  import Ecto.Query, only: [from: 2]
  alias QPBX.Repo

  # A signature is taken within 5 days of the message's Date, before or after it
  # (SIGNED_FOR in priv/fax/mail_check.py).
  @keep_days 11

  @primary_key false
  schema "fax_mail_seen" do
    field :tenant_id, :binary_id, primary_key: true
    field :key, :string, primary_key: true
    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "Notes the message for the number `to`; whether it is the first time."
  def first?(tid, message_key, to) do
    key = :crypto.hash(:sha256, [message_key, ":", to]) |> Base.encode16(case: :lower)
    now = DateTime.utc_now(:second)

    {n, _} =
      Repo.insert_all(__MODULE__, [%{tenant_id: tid, key: key, inserted_at: now}],
        on_conflict: :nothing
      )

    n == 1
  end

  def prune do
    before = DateTime.add(DateTime.utc_now(), -@keep_days, :day)
    Repo.delete_all(from s in __MODULE__, where: s.inserted_at < ^before)
  end
end
