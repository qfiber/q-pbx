defmodule QPBX.Directory.Authority do
  @moduledoc "The directory's own certificate authority (one row), made when first needed."
  use Ecto.Schema
  alias QPBX.Directory.X509
  alias QPBX.Repo

  @type t :: %__MODULE__{}

  # A cell's nginx takes a client's address from this subject only (`ansible/roles/nginx`).
  @front "Q-PBX directory front"

  @primary_key {:id, :boolean, autogenerate: false}
  schema "directory_authority" do
    field :certificate, :binary
    field :private_key, QPBX.Core.Encrypted.Binary, redact: true
    timestamps(type: :utc_datetime)
  end

  @spec get() :: t()
  def get, do: Repo.get(__MODULE__, true) || create()

  @doc """
  A new key and certificate (PEM) that the directory's nginx shows to the cells. No cell's name has
  capitals or spaces, so none of their certificates carries this subject. Not kept.
  """
  @spec front() :: String.t()
  def front do
    key = X509.new_key()
    certificate = X509.issue(@front, X509.public(key), get().private_key)

    :public_key.pem_encode([
      {:Certificate, certificate, :not_encrypted},
      {:ECPrivateKey, key, :not_encrypted}
    ])
  end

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
