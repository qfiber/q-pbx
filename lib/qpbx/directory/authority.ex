defmodule QPBX.Directory.Authority do
  @moduledoc "The directory's own certificate authority (one row), made when first needed."
  use Ecto.Schema
  alias QPBX.Directory.X509
  alias QPBX.Repo

  @type t :: %__MODULE__{}

  @primary_key {:id, :boolean, autogenerate: false}
  schema "directory_authority" do
    field :certificate, :binary
    field :private_key, QPBX.Core.Encrypted.Binary, redact: true
    timestamps(type: :utc_datetime)
  end

  @spec get() :: t()
  def get, do: Repo.get(__MODULE__, true) || create()

  # Two at once: the first row stays, both use it.
  defp create do
    key = X509.new_key()

    Repo.insert!(
      %__MODULE__{id: true, certificate: X509.authority(key), private_key: key},
      on_conflict: :nothing
    )

    Repo.get!(__MODULE__, true)
  end
end
