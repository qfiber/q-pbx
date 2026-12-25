defmodule QPBX.Directory do
  @moduledoc """
  Public API of the directory (#9, `docs/DIRECTORY.md`): the small server in front of several
  cells that knows which they are, and a cell's membership of one. An installation is neither
  unless told so. See `lib/qpbx/directory/README.md`.
  """
  use Boundary, deps: [QPBX.Repo, QPBX.Core], exports: [Cell, Membership, Heartbeat]

  alias QPBX.Directory.{Cells, Membership}

  @doc "Whether this installation is the directory (`QPBX_DIRECTORY=true`)."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:qpbx, __MODULE__, [])[:enabled] == true

  ## On the directory

  @doc """
  Invites a cell (`name`, `address`: its `https://` address), audited: `{:ok, cell, token}`. The
  token works once, for a day, and is not kept.
  """
  defdelegate invite_cell(attrs, actor), to: Cells, as: :invite

  @doc "Every cell, joined or only invited, by name."
  defdelegate list_cells(), to: Cells, as: :list

  @doc "Removes a cell by name, audited: its certificate (or unused token) stops working at once."
  defdelegate remove_cell(name, actor), to: Cells, as: :remove

  @doc """
  A cell joins with its token and its certificate request (DER): `{:ok, certificate, authority}`,
  both DER, or `{:error, :invalid_token | :invalid_request}`; a refused request leaves the token
  usable.
  """
  defdelegate accept_cell(token, request), to: Cells, as: :accept

  @doc "Notes a sign of life from the cell whose certificate has this fingerprint."
  defdelegate cell_seen(fingerprint), to: Cells, as: :seen

  ## On a cell

  @doc """
  Joins the directory at `address` with the token from its invitation, audited, and starts the
  heartbeat on the cell's leader. Joining again replaces the membership. In the running app only.
  """
  @spec join(String.t(), String.t(), term()) :: {:ok, Membership.t()} | {:error, String.t()}
  def join(address, token, actor) do
    with {:ok, membership} <- Membership.join(address, token, actor) do
      QPBX.Core.Leader.start_child(QPBX.Directory.Heartbeat)
      {:ok, membership}
    end
  end

  @doc "This cell's membership with its last success and last error, or nil."
  defdelegate membership(), to: Membership, as: :get
end
