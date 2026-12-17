defmodule QPBX.Core.ServerUpdate do
  @moduledoc """
  What one server's last check for operating system updates found (`QPBX.Core.ServerUpdates`).
  `packages`: `%{"name", "old", "new", "security"}`; `restart`: `%{"since", "what"}`, what a
  restart puts in use; `error`: why the last check or reading it failed.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:server, :string, autogenerate: false}
  schema "server_updates" do
    field :name, :string
    field :packages, {:array, :map}, default: []
    field :restart, :map
    field :error, :string
    field :checked_at, :utc_datetime
    # What the admins were told of already, and when they last heard of anything waiting.
    field :told_about, {:array, :string}, default: []
    field :weekly_told_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  def waiting?(%__MODULE__{} = s), do: s.packages != [] or s.restart != nil
  def security(%__MODULE__{} = s), do: for(%{"security" => true} = p <- s.packages, do: p)
end
