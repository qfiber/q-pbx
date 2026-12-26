defmodule QPBX.Directory.Refusals do
  @moduledoc """
  On a cell: how many names the directory refused an organization within an hour, so that one cannot use
  up what the whole cell is told (`directory_taken_per_organization`, `QPBX.Core.PlatformLimits`). In
  the database: the cell's app servers count together.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.{Core, Repo}

  @primary_key false
  schema "directory_refusals" do
    field :organization_id, :binary_id, primary_key: true
    field :since, :utc_datetime
    field :count, :integer
  end

  @doc "Whether the organization (nil: the platform, never) had its number of this hour."
  @spec spent?(String.t() | nil) :: boolean()
  def spent?(nil), do: false

  def spent?(id) do
    most = Core.platform_limits().directory_taken_per_organization

    Repo.exists?(
      from r in __MODULE__,
        where: r.organization_id == ^id and r.since > ^hour_ago() and r.count >= ^most
    )
  end

  @spec count(String.t() | nil, pos_integer()) :: :ok
  def count(nil, _names), do: :ok

  def count(id, names) do
    Repo.delete_all(from r in __MODULE__, where: r.since <= ^hour_ago())
    row = %{organization_id: id, since: DateTime.utc_now(:second), count: names}

    Repo.insert_all(__MODULE__, [row],
      on_conflict: [inc: [count: names]],
      conflict_target: :organization_id
    )

    :ok
  end

  defp hour_ago, do: DateTime.add(DateTime.utc_now(:second), -3600)
end
