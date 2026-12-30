defmodule QPBX.Directory.Cell do
  @moduledoc """
  A cell the directory knows: invited (it has a token), joined (it has a certificate) or removed
  (it keeps its names; invited again it stays removed until it joins).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "directory_cells" do
    field :name, :string
    field :address, :string
    field :token_hash, :binary, redact: true
    field :token_expires_at, :utc_datetime
    field :fingerprint, :string
    field :joined_at, :utc_datetime
    field :last_seen_at, :utc_datetime
    field :removed_at, :utc_datetime

    # The first cell of a new directory (QPBX.Directory.HandUp): "awaited" until it handed up its settings, then "done".
    field :hand_up, :string

    # Resellers an admin took out of it by hand; a cell removed and back has none of its resellers either, but not here.
    field :resellers_out, {:array, :binary_id}, default: []
    # Why it does not take the platform's settings, as it said last (QPBX.Directory.Settings).
    field :settings_error, :string
    # How often it was told that a name is taken, in the hour from taken_since on.
    field :taken_since, :utc_datetime
    field :taken_count, :integer, default: 0
    # Its alerts of no company, as it said last (QPBX.Directory.Watch).
    field :alerts, {:array, :map}, default: [], load_in_query: false
    # The ids of all that are open there.
    field :open_alerts, {:array, :binary_id}, load_in_query: false
    # How many names it holds.
    field :entries, :integer, virtual: true
    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(cell, attrs) do
    cell
    |> cast(attrs, [:name, :address])
    |> validate_required([:name, :address])
    # It names the cell in links and in its certificate.
    |> validate_format(:name, ~r/\A[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\z/)
    |> validate_address()
    |> unique_constraint(:name)
  end

  defp validate_address(cs) do
    with url when is_binary(url) <- get_change(cs, :address),
         {:ok, origin} <- origin(url) do
      put_change(cs, :address, origin)
    else
      nil -> cs
      :error -> add_error(cs, :address, "is not a valid URL")
    end
  end

  @doc "An `https://` address without a path, login or query, as it is kept."
  @spec origin(String.t()) :: {:ok, String.t()} | :error
  def origin(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil} = uri}
      when is_binary(host) and host != "" and uri.path in [nil, "/"] ->
        {:ok, URI.to_string(%{uri | path: nil})}

      _ ->
        :error
    end
  end
end
