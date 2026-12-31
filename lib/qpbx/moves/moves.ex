defmodule QPBX.Moves do
  @moduledoc """
  Public API of the moves area: a company moved from one cell of a directory to another (#10,
  `docs/MOVES.md`). So far: a company read out of a cell and written into another. See
  `lib/qpbx/moves/README.md`.
  """
  use Boundary, deps: [QPBX.Core, QPBX.Repo, QPBX.Storage], exports: []

  alias QPBX.Moves.Company

  defdelegate read(tenant_id, each), to: Company
  defdelegate write(tenant_id, parts, trunks \\ %{}), to: Company
  defdelegate file_keys(tenant_id), to: Company
end
