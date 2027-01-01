defmodule QPBX.Directory do
  @moduledoc """
  Public API of the directory (#9, `docs/DIRECTORY.md`): the small server in front of several
  cells that knows which they are, and a cell's membership of one. An installation is neither
  unless told so. See `lib/qpbx/directory/README.md`.
  """
  use Boundary,
    deps: [
      QPBX.Repo,
      QPBX.Core,
      QPBX.Billing,
      QPBX.Notify,
      QPBX.Telephony
    ],
    exports: [Cell, Membership, Heartbeat, Reservations, Watch]

  require Logger
  alias QPBX.Billing
  alias QPBX.Core
  alias QPBX.Core.Leader
  alias QPBX.Directory.{Authority, BillingDays, Cells, Heartbeat, Index, Membership}

  alias QPBX.Directory.{
    Answers,
    CallShares,
    Cell,
    Client,
    HandUp,
    History,
    Moves,
    MoveSwitch,
    Nginx,
    Overview,
    Passes,
    Questions,
    Resellers,
    ResellerUse,
    Reservations,
    Settings,
    Watch,
    X509
  }

  @doc "Whether this installation is the directory (`QPBX_DIRECTORY=true`)."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:qpbx, __MODULE__, [])[:enabled] == true

  @doc "Why this installation cannot be set up as the directory, or nil: it is not told to be one, or has organizations."
  @spec not_the_directory() :: String.t() | nil
  def not_the_directory do
    cond do
      not enabled?() ->
        "this installation is not the directory"

      Core.list_tenants() != [] ->
        "this installation has organizations, so it cannot be the directory: make that on a new server, " <>
          "and this one its first cell (docs/DIRECTORY.md, An existing installation as the first cell)"

      true ->
        nil
    end
  end

  @doc "What the application runs on a directory; nothing elsewhere."
  @spec children() :: [Supervisor.child_spec() | {module(), term()} | module()]
  def children, do: if(enabled?(), do: Answers.children() ++ HandUp.children(), else: [])

  ## On the directory

  @doc """
  Asks every joined cell the same at once (`QPBX.Web.CellAnswersController` lists the questions):
  `[{cell, {:ok, rows or health} | {:error, text}}]` by name, within about 5 seconds, checked (`QPBX.Directory.Answer`)
  and shared by all who ask the same within 2.5 seconds. With `reseller` (an id) in
  `params` only the cells that reseller may be in. `by`, here and below: the id of the account that asks, which has one
  question running at a time (`QPBX.Directory.Answers`).
  """
  defdelegate ask_cells(question, params \\ %{}, by \\ nil), to: Questions, as: :ask

  @doc """
  The companies of all cells for a platform admin's scope, for a reseller's its own in the cells it may be in, read as
  untrusted: `%{rows: rows, answered: names, silent: [{name, text}]}` (`QPBX.Directory.Overview`).
  """
  defdelegate all_companies(scope, by \\ nil), to: Overview, as: :companies

  @doc "The same with their calls in progress, oldest first."
  defdelegate all_calls(scope, by \\ nil), to: Overview, as: :calls

  @doc """
  A page of all cells' `"alerts"` (the open ones first) or `"audit"` entries and the directory's own, newest first, for the
  same scopes: `%{rows, older, answered, silent}`. `params`: `before` (the `older` of the page before) and the filters
  `state`, `category`, `severity`, `tenant` or `cell` (a name; `:directory`: the directory itself). `own` answers for the
  directory itself what a cell is asked.
  """
  defdelegate all_history(question, scope, params, own, by \\ nil), to: Overview, as: :history

  @doc "The names of the cells a scope's pages show: all, or those a reseller may be in."
  defdelegate cells_of(scope), to: Overview, as: :cells

  @doc "A text as a cell or the directory takes it from the other: one line, at most so many characters (code points)."
  defdelegate line(text, most \\ 255), to: Cells
  @doc "The same for an alert's texts in every language."
  defdelegate texts(texts), to: Cells

  @doc "The `before` of a page as `{open?, at, id}`: `{:ok, place}`, nil for the first page, or `:error`."
  defdelegate history_place(text), to: History, as: :read_place

  @doc "Each joined cell's name with `{:ok, health}` (`status`, `failing`, `release`, `calls`) or `{:error, text}`."
  defdelegate cells_health(by \\ nil), to: Overview, as: :health

  @doc """
  Invites a cell (`name`, `address`: its `https://` address), audited: `{:ok, cell, token}`. The
  token works once, for a day, and is not kept. The name of a removed cell is
  `{:error, {:removed, names}}`, how many names it holds, unless `same_cell?`: once it joins they are
  its again, and its first comparison frees those not on its list.
  With `:first_cell` instead, for an existing installation that hands up its settings and resellers to this new directory
  (`QPBX.Directory.HandUp`): `{:error, {:not_new, there}}` once anything is `there`, as `there/0`.
  """
  defdelegate invite_cell(attrs, actor, same_cell? \\ false), to: Cells, as: :invite

  @doc "What keeps this directory from taking a first cell: `[{kind, count}]`, none on a new one, nor for one invited so before that has not handed up yet."
  @spec there() :: [{String.t(), pos_integer()}]
  def there, do: HandUp.there(Enum.find_value(Cells.list(), &(&1.hand_up == "awaited" && &1.id)))

  @doc "`there/0` in words."
  defdelegate there_words(there), to: HandUp, as: :words

  @doc "What a first cell hands up, a part at a time; without one, where it stands (`QPBX.Directory.HandUp`)."
  defdelegate take_hand_up(cell, said), to: HandUp, as: :take

  @doc "Every cell, joined, only invited or removed, by name, with how many names it holds."
  defdelegate list_cells(), to: Cells, as: :list

  @doc "The cells that can be entered: joined, not removed, by name."
  @spec joined_cells() :: [QPBX.Directory.Cell.t()]
  def joined_cells,
    do: Enum.filter(list_cells(), &(&1.joined_at != nil and is_nil(&1.removed_at)))

  @doc """
  A pass into a joined cell for a platform admin or a reseller's admin in their live session here, audited:
  `{:ok, address, token}`, good once and for 30 seconds, or `{:error, :not_found}`, also for a cell their
  reseller may not be in. Only its hash is kept. `page`: the path it opens there (`QPBX.Web.CellPage`), nil: the first.
  """
  defdelegate issue_pass(cell_name, account, session, page \\ nil), to: Passes, as: :issue

  @doc """
  Whose pass this is, for the cell that shows it: `{:ok, person}` (never a secret), once, or
  `{:error, :invalid_pass}`: unknown, another cell's, used, expired, or their session here is over.
  """
  defdelegate redeem_pass(cell, token), to: Passes, as: :redeem

  @doc "Which of the sessions a cell lists (`QPBX.Directory.Passes`) are over here: `{:ok, ids}` or `{:error, :invalid_request}`."
  defdelegate ended_sessions(cell, sessions), to: Passes, as: :ended

  @doc """
  Which of the accounts a cell copied from here (`id`, `kind`, `email`) are no more: removed, under another email, or
  of a reseller that may not be in that cell: `{:ok, ids}` or `{:error, :invalid_request}`.
  """
  defdelegate gone_accounts(cell, accounts), to: Passes, as: :gone

  @doc """
  Which of the accounts a cell had before it handed up its resellers (`own`) have a password and a second factor here:
  `{:ok, [%{id, email}]}` or `{:error, :invalid_request}`.
  """
  defdelegate finished_accounts(cell, accounts), to: Passes, as: :finished

  @doc """
  Removes a cell by name, audited: its certificate (or unused token) stops working at once. It keeps
  its names, taken for every other cell, and has them back when it is invited again and joins.
  """
  defdelegate remove_cell(name, actor), to: Cells, as: :remove

  @doc "Removed cells with days for billing here that can be dropped: `%{id, name, companies, months, stay}` (`QPBX.Billing.LeftOver`)."
  @spec cells_left_over() :: [map()]
  def cells_left_over,
    do: if(enabled?(), do: Billing.days_left_over(joined_cells()), else: [])

  @doc "Drops the days of such a one, audited: it bills them itself. `{:ok, %{days, months, stay}}`, the months that went and those that stay."
  @spec drop_days(String.t(), term()) :: {:ok, map()} | {:error, term()}
  def drop_days(cell_id, actor) do
    case Enum.find(cells_left_over(), &(&1.id == cell_id)) do
      nil -> {:error, :not_found}
      cell -> BillingDays.drop(cell, actor)
    end
  end

  @doc """
  Frees the names of a removed cell and forgets it, audited: `{:error, :not_removed}` for one that is
  not removed.
  """
  defdelegate release_cell(name, actor), to: Cells, as: :release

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

  @doc "Keeps beside the cell why it does not take the settings, as its heartbeat says; nil: it does."
  defdelegate settings_refused(cell, text), to: Cells, as: :refused

  @doc "Keeps a cell's alerts of no company, as its heartbeat tells them, for `QPBX.Directory.Watch`."
  defdelegate cell_alerts(cell, alerts, open \\ nil), to: Watch, as: :told

  @doc """
  Keeps what a cell's heartbeat says, as one request of the cell's (`:busy` while another is at it): `{:ok, counts}` as
  `reseller_counts/2`.
  """
  @spec heartbeat(QPBX.Directory.Cell.t(), map()) ::
          {:ok, [map()]} | {:error, :invalid_request | :busy | :unknown_cell}
  def heartbeat(cell, said) do
    Cells.alone(cell, fn cell ->
      with {:ok, elsewhere} <- reseller_counts(cell, said["resellers"] || []),
           :ok <- settings_refused(cell, said["settings_error"]),
           :ok <- cell_alerts(cell, said["alerts"], said["open_alerts"]),
           do: {:ok, elsewhere}
    end)
  end

  @doc """
  Which history this installation's database is in (PostgreSQL's timeline): another one after a failover or a restore,
  when its last changes may be gone. For the cells, which then compare their names (`Membership`).
  """
  @spec database_history() :: String.t()
  def database_history do
    %{rows: [[wal]]} = QPBX.Repo.query!("select pg_walfile_name(pg_current_wal_lsn())")
    binary_part(wal, 0, 8)
  end

  @doc """
  The cell a name is in (`kind` and `value` as in `QPBX.Core.Reservations`), or nil; never a
  removed one.
  """
  defdelegate lookup(kind, value), to: Index

  @doc """
  The cell where the person with this email signs in (`kind`: `user_email` or `reseller_admin_email`):
  its own, or for an email nobody has the same one while the cells stay the same; nil when no cell has joined.
  """
  defdelegate login_cell(kind, email), to: Index

  @doc """
  The cell to send a request with an API key or SCIM token to (`kind`: `api_key`, `scim_token`; the
  key itself), or nil: unknown, or in a removed cell. `organization`: the id in `X-Tenant`, or nil.
  """
  defdelegate key_cell(kind, key, organization \\ nil), to: Index

  @doc """
  Reserves names for a cell, all or none: `{:ok, %{taken: taken, new: new}}` (`taken` empty:
  reserved, `new` the ones it did not have) or `{:error, reason}`: `:invalid_request`,
  `:unknown_cell`, `:busy` (another request of the cell is at it: again), `:too_many_taken` (told so too often this hour), `:too_many_names`.
  """
  defdelegate reserve_names(cell, entries, ticket), to: Index, as: :reserve

  @doc "Releases a cell's own names among `entries`."
  defdelegate release_names(cell, entries, ticket), to: Index, as: :release

  @doc """
  A page of a cell's whole list of names; the `last` one ends it: `{:ok, %{taken: taken, full: full}}`
  (`full`: some did not fit in what a cell may hold) or an error as above.
  """
  defdelegate replace_names(cell, entries, ticket, last), to: Index, as: :replace

  @doc "The version of the settings the cell copies from here (`QPBX.Directory.Settings`); nil: it has to hand up its own first."
  @spec settings_version(Cell.t() | nil) :: String.t() | nil
  def settings_version(cell \\ nil)
  def settings_version(%{hand_up: "awaited"}), do: nil
  def settings_version(_cell), do: Settings.version()

  @doc "A part of them, from 0: `{:ok, %{version, parts, part}}` or `{:error, :invalid_request}`."
  defdelegate settings_part(n), to: Settings, as: :part

  @doc """
  What the settings leave out of a reseller, for a cell: `part` `password`, `logo_light` or `logo_dark`.
  `{:ok, %{mark, value}}`, the value in base64 or nil, or `{:error, :invalid_request}`, also for a reseller that may
  not be in this cell.
  """
  defdelegate reseller_part(cell, id, part), to: Resellers, as: :part

  @doc "The joined cells a reseller may be in (`Core.Reseller` id), by name; none until a platform admin chooses."
  defdelegate reseller_cells(reseller_id), to: Resellers, as: :cells

  @doc "Sets them by name, audited as `reseller.update`; a name of no joined cell is left out."
  defdelegate put_reseller_cells(reseller, names, actor), to: Resellers, as: :put_cells

  @doc """
  Keeps what a cell's heartbeat counts of its resellers (`id`, `tenants`, `extensions`, `numbers`), of those that
  may be in it: `{:ok, counts}`, for each what it has in the other cells, or `{:error, :invalid_request}`.
  """
  defdelegate reseller_counts(cell, counts), to: ResellerUse, as: :counted

  @doc "How many `tenants`, `extensions` and `numbers` these resellers have over all cells, by id; in no directory: here."
  defdelegate reseller_use(resellers), to: ResellerUse, as: :all

  @doc """
  Takes a cell's reports of its resellers' calls (`id`, `calls`, the `share` it has, `grant`: the last raise it took, its `proof`,
  `asking`: it needs more) and answers its shares: `{:ok, [%{id, share, grant, proof}]}` or `{:error, reason}`, `:busy` while another
  request of the cell is at it (`QPBX.Directory.CallShares`).
  """
  defdelegate share_calls(cell, reports), to: CallShares, as: :reported

  @doc "A reseller's calls at once by cell, as each said last: `[%{cell: name, used, share}]`."
  defdelegate reseller_calls(reseller_id), to: CallShares, as: :of

  @doc """
  The certificate (PEM) of the directory's own authority, made if there is none yet: nginx checks
  the cells' certificates against it. Never its key.
  """
  @spec authority_certificate() :: String.t()
  def authority_certificate,
    do: :public_key.pem_encode([{:Certificate, Authority.get().certificate, :not_encrypted}])

  @doc """
  A new certificate and its key (PEM), signed by the authority, by which the cells' nginx knows this
  directory's (role `nginx`). Neither is kept here.
  """
  @spec front_certificate() :: String.t()
  defdelegate front_certificate(), to: Authority, as: :front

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

  @doc "Whether the cell with this token hands up its settings and resellers once it has joined."
  defdelegate first_cell?(token), to: HandUp, as: :first?

  @doc "What it would hand up: how many of each kind, the `resellers` by name."
  defdelegate to_hand_up(), to: HandUp, as: :summary

  @doc """
  Where the hand-up of this cell stands in its directory at `address`: `{:ok, "awaited"}`, `{:ok, "done"}`, `{:ok, nil}`
  (it is not the first cell) or `{:error, text}`, also when it is in none at that address.
  """
  @spec hand_up_state(String.t()) :: {:ok, String.t() | nil} | {:error, String.t()}
  def hand_up_state(address) do
    with %{address: here} <- membership(), {:ok, ^here} <- Cell.origin(address) do
      HandUp.state()
    else
      _ -> {:error, "not joined there"}
    end
  end

  @doc """
  The first cell hands up its settings and resellers, audited, and takes the first copy of them: `{:ok, :moved}`,
  `{:ok, :already}` or `{:error, text}`. May be repeated after any failure.
  """
  @spec hand_up(term()) :: {:ok, :moved | :already} | {:error, String.t()}
  def hand_up(actor) do
    case HandUp.state() do
      {:ok, "awaited"} ->
        with {:ok, counts} <- HandUp.give(), do: handed_up(actor, counts)

      # The answer was lost, or the first copy did not come.
      {:ok, "done"} ->
        if(membership().settings_version, do: {:ok, :already}, else: handed_up(actor, %{}))

      {:ok, _} ->
        {:error, "this cell was not invited as the first one"}

      error ->
        error
    end
  end

  defp handed_up(actor, counts) do
    {:ok, _} = Core.audit(actor, "directory.handed_up", nil, counts)
    Membership.beat()
    {:ok, :moved}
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

  @doc """
  Leaves the directory, audited, also when it is lost or has removed this cell: `{:ok, address}` or
  `{:error, text}`. The settings copied from it stay as the cell's own, to be changed here again. No name is
  freed or changed: the directory keeps them until it removes and releases the cell.
  """
  @spec leave(term()) :: {:ok, String.t()} | {:error, String.t()}
  defdelegate leave(actor), to: Membership

  @doc """
  Asks the directory whose pass `token` is, which uses it up: `{:ok, person}` or
  `{:error, :invalid_pass | :unavailable}`. Nobody is signed in yet: `enter/2`.
  """
  defdelegate take_pass(token), to: Passes, as: :take

  @doc """
  Starts the session of the person `take_pass/1` gave: `{:ok, account, token, session}` or `{:error, reason}`
  as `QPBX.Core.enter/2`. `meta`: `ip`, `user_agent`.
  """
  defdelegate enter(person, meta), to: Passes

  @doc "This cell's membership with its last success and last error, or nil."
  defdelegate membership(), to: Membership, as: :get

  @doc "Why this cell refuses its directory's settings, which can be changed here meanwhile; or nil."
  @spec refusal() :: String.t() | nil
  def refusal do
    with false <- enabled?(),
         %{settings_refused: true, settings_error: text} <- membership(),
         do: text,
         else: (_ -> nil)
  end

  @doc """
  Runs on every app server: its nginx may have missed that the cell joined a directory or left it, or
  refused the change. A cell in no directory has no heartbeat that would look again.
  """
  @spec tell_nginx(pos_integer()) :: no_return()
  def tell_nginx(every \\ 60_000) do
    try do
      Nginx.leave()
    rescue
      # The database is away.
      _ -> :ok
    end

    Process.sleep(every)
    tell_nginx(every)
  end

  @doc "Whether a client's certificate (nginx's URL-escaped PEM) is this cell's directory asking."
  defdelegate asked_by_directory?(escaped_pem), to: Questions, as: :directory?

  @doc """
  Starts moving a company (its id) from the cell it is in to the joined cell of that name, audited: both cells hear of it within a
  minute, and the new one fetches it while it goes on working in the old one (`docs/MOVES.md`), until `switch_move/3`. `{:error, reason}`: `:not_found` (company or cell), `:same_cell`, `:busy` (it moves already, or another
  company between the same two cells).
  """
  defdelegate start_move(organization_id, cell_name, actor), to: Moves, as: :start

  @doc """
  Has it switched to the new cell, audited, now or at `begin_at`. `attrs`: `trunks` (each trunk of the old cell that it uses, by id, to one of
  the new), `wait_minutes` for its calls to end (10; 0 to 1,440) and then `end_calls` (or give up, the default), `pause_minutes` at
  most without service (10; 1 to 120). `{:error, reason}`: a changeset, `:not_found` (no such move, or it is switching or over), or
  `{:blocked, things}` (`QPBX.Directory.MoveSwitch.blocked/1`). A try that fails leaves the move as it was, with its `problem`.
  """
  defdelegate switch_move(id, attrs, actor), to: Moves, as: :switch

  @doc "The form of how the switch is to go: the fields of `switch_move/3`."
  @spec change_move(QPBX.Directory.Move.t(), map()) :: Ecto.Changeset.t()
  defdelegate change_move(move, attrs \\ %{}), to: QPBX.Directory.Move, as: :changeset

  @doc "By company: the name in its address, and the name of the cell it is in."
  defdelegate company_places(organization_ids), to: Moves, as: :places

  @doc "What stands in the way of the switch now."
  defdelegate move_blocked(move), to: MoveSwitch, as: :blocked

  @doc "Asked by the new cell in the transaction that writes the company: `:ok`, the names are its own; anything else, it must not commit."
  defdelegate move_over(cell, id, try, names \\ []), to: MoveSwitch, as: :over
  defdelegate give_up_move(cell, id, try, problem), to: MoveSwitch, as: :give_up

  @doc "Ends it, audited, unless it is switched: the new cell removes what it has."
  defdelegate cancel_move(id, actor), to: Moves, as: :cancel

  @doc """
  Once it runs in the new cell: the old one's copy is removed the next time it asks, not only `move_keep_days` later, audited;
  while the new cell is not heard of it stays.
  """
  defdelegate remove_move_copy(id, actor), to: Moves, as: :remove_copy

  @doc "All of them, newest first, with their cells, and how far the new cell is (`said`)."
  defdelegate list_moves(), to: Moves, as: :list

  @doc "What a cell says of its moves is kept: `{:ok, %{moves: moves}}`, all that it takes part in."
  defdelegate moves_of(cell, said), to: Moves, as: :of

  @doc "In a cell: the same asked of the directory."
  @spec ask_moves([map()]) :: {:ok, [map()]} | {:error, String.t()}
  def ask_moves(said) do
    case Membership.ask("/directory/moves", %{moves: said}) do
      {:ok, %{"moves" => moves}} when is_list(moves) -> {:ok, moves}
      {:ok, _} -> {:error, "unexpected answer"}
      {:error, text} -> {:error, to_string(text)}
    end
  end

  @doc """
  In the new cell: `move_over/4` with the company's names, or `give_up_move/4` with a `problem`, asked of the directory. `:ok`; `{:error, :refused}`, the try is
  over; `{:error, text}`, not known: it may have been done.
  """
  @spec ask_switch(String.t(), integer(), [String.t()] | String.t()) ::
          :ok | {:error, :refused | String.t()}
  def ask_switch(id, try, names_or_problem \\ []) do
    said = if is_list(names_or_problem), do: :names, else: :problem
    # A transaction waits for it, and a company that is paused.
    timeouts = [connect_timeout: 3_000, receive_timeout: 5_000, request_timeout: 10_000]

    case Membership.ask(
           "/directory/moves/switch",
           %{:move => id, :try => try, said => names_or_problem},
           timeouts
         ) do
      {:ok, %{"done" => true}} -> :ok
      {:ok, %{"done" => false}} -> {:error, :refused}
      {:ok, _} -> {:error, "unexpected answer"}
      {:error, text} -> {:error, to_string(text)}
    end
  end

  @doc "Asks another cell of the same directory with this cell's certificate; answers and options as `QPBX.Directory.Client.post/5`."
  @spec ask_other_cell(String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, String.t() | {pos_integer(), term()}}
  def ask_other_cell(address, path, body, opts) do
    case Membership.identity() do
      nil -> {:error, "in no directory"}
      identity -> Client.post(address, path, body, identity, [share: false] ++ opts)
    end
  end

  @doc "In a cell: the fingerprint of a client's certificate (nginx's URL-escaped PEM) that its directory's authority signed."
  @spec signed_fingerprint(String.t()) :: {:ok, String.t()} | :error
  def signed_fingerprint(escaped_pem) do
    with %Membership{authority: authority} <- Membership.get(),
         {:ok, certificate} <- X509.from_escaped_pem(escaped_pem),
         true <- X509.signed?(certificate, authority),
         do: {:ok, X509.fingerprint(certificate)},
         else: (_ -> :error)
  end

  @doc "The address of the directory that decides the platform's settings here, or nil: they are changed here."
  @spec managed_by() :: String.t() | nil
  def managed_by, do: if(Reservations.managed?(), do: Membership.get().address)
end
