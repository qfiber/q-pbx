defmodule QPBX.Directory do
  @moduledoc """
  Public API of the directory (#9, `docs/DIRECTORY.md`): the small server in front of several
  cells that knows which they are, and a cell's membership of one. An installation is neither
  unless told so. See `lib/qpbx/directory/README.md`.
  """
  use Boundary, deps: [QPBX.Repo, QPBX.Core], exports: [Cell, Membership, Heartbeat, Reservations]

  require Logger
  alias QPBX.Core.Leader
  alias QPBX.Directory.{Authority, Cells, Heartbeat, Index, Membership}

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

  @doc """
  Removes a cell by name, audited: its certificate (or unused token) stops working at once, and its
  names go with it.
  """
  defdelegate remove_cell(name, actor), to: Cells, as: :remove

  @doc """
  A cell joins with its token and its certificate request (DER): `{:ok, certificate, authority}`,
  both DER, or `{:error, :invalid_token | :invalid_request}`; a refused request leaves the token
  usable.
  """
  defdelegate accept_cell(token, request), to: Cells, as: :accept

  @doc """
  Notes a sign of life from the cell with this certificate, URL-escaped PEM as nginx gives it:
  `{:ok, cell}`, or `{:error, :unknown_cell}` for any that is not a cell's here.
  """
  defdelegate cell_seen(escaped_pem), to: Cells, as: :seen

  @doc "The cell a name is in (`kind` and `value` as in `QPBX.Core.Reservations`), or nil."
  defdelegate lookup(kind, value), to: Index

  @doc """
  Reserves names for a cell, all or none: `{:ok, taken}` (`[]`: reserved) or
  `{:error, :invalid_request}`.
  """
  defdelegate reserve_names(cell, entries, ticket), to: Index, as: :reserve

  @doc "Releases a cell's own names among `entries`."
  defdelegate release_names(cell, entries, ticket), to: Index, as: :release

  @doc "A page of a cell's whole list of names; the `last` one ends it: `{:ok, taken}` as above."
  defdelegate replace_names(cell, entries, ticket, last), to: Index, as: :replace

  @doc """
  The certificate (PEM) of the directory's own authority, made if there is none yet: nginx checks
  the cells' certificates against it. Never its key.
  """
  @spec authority_certificate() :: String.t()
  def authority_certificate,
    do: :public_key.pem_encode([{:Certificate, Authority.get().certificate, :not_encrypted}])

  ## On a cell

  @doc """
  Joins the directory at `address` with the token from its invitation, audited, and starts the
  heartbeat on the cell's leader. Joining again replaces the membership. In the running app only.
  """
  @spec join(String.t(), String.t(), term()) :: {:ok, Membership.t()} | {:error, String.t()}
  def join(address, token, actor) do
    with {:ok, membership} <- Membership.join(address, token, actor) do
      start_heartbeat()
      {:ok, membership}
    end
  end

  # The cell has joined whatever comes of this: a leader that starts later reads the membership.
  defp start_heartbeat do
    case Leader.run(Leader, :start_child, [Heartbeat]) do
      {:ok, _} -> :ok
      {:error, :running} -> :ok
      other -> heartbeat_waits(other)
    end
  catch
    _kind, reason -> heartbeat_waits(reason)
  end

  defp heartbeat_waits(reason),
    do: Logger.warning("directory heartbeat starts with the next leader: #{inspect(reason)}")

  @doc "This cell's membership with its last success and last error, or nil."
  defdelegate membership(), to: Membership, as: :get
end
