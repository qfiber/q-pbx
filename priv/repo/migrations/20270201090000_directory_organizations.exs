defmodule QPBX.Repo.Migrations.DirectoryOrganizations do
  @moduledoc "The directory asks for each request with `X-Tenant` which cells hold that organization (#9, G-3)."
  use Ecto.Migration

  def change, do: create(index(:directory_entries, [:organization_id, :cell_id]))
end
