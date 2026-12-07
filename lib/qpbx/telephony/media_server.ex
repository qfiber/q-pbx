defmodule QPBX.Telephony.MediaServer do
  @moduledoc "A media server the app drives (`media_servers`; Kamailio's dispatcher set 0)."
  use Ecto.Schema

  @primary_key {:host, :string, autogenerate: false}
  schema "media_servers" do
    field :draining, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end
end
