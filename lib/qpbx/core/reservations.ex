defmodule QPBX.Core.Reservations do
  @moduledoc """
  Names no two organizations may share, in any cell of a directory (#9, `docs/DIRECTORY.md`): slugs,
  domains, numbers, MACs, email addresses, and the hashes of API keys and SCIM tokens. In a cell that
  is a member, `write/3` reserves a new one in the directory before it is written, outside any
  transaction, and `delete/2` gives up what is gone after the commit. On the directory itself `write/3`
  writes a name of its resellers only while no cell has it. A copy of a directory's reseller has its names
  there, not in the cell. Core knows the directory only
  as this behaviour (`config :qpbx, QPBX.Core.Reservations`); in no directory both only run the write.
  """
  import Ecto.Query
  alias Ecto.Changeset
  alias QPBX.Core.{ApiKey, Device, Did, HandedUp, Reseller, ResellerAdmin}
  alias QPBX.Core.{SsoSettings, Tenant, User}
  alias QPBX.Repo

  @type entry :: %{kind: String.t(), value: String.t(), organization: String.t() | nil}
  @type name :: {kind :: String.t(), value :: String.t()}

  @doc "Whether this installation is a cell of a directory: asked before every write, so from memory."
  @callback member?() :: boolean()

  @doc "Whether this installation is the directory, and no cell of its own."
  @callback directory?() :: boolean()

  @doc """
  On the directory: runs `write`, in a transaction in which no cell can reserve anything, unless a cell has one
  of the names.
  """
  @callback beside_cells([name()], write :: (-> result)) :: result | {:taken, [name()]}
            when result: {:ok, term()} | {:error, term()}

  @doc "Whether a directory decides the platform's settings here (`QPBX.Core.SharedSettings`)."
  @callback managed?() :: boolean()

  @doc "In a cell: whether the directory tells its people of this cell's alerts of no company (`QPBX.Notify.CellAlerts`)."
  @callback tells_alerts?() :: boolean()

  @doc "One of these settings is about to change here."
  @callback settings_changing() :: :ok

  @doc """
  Reserves all or none, within a few seconds: `{:ok, new}`, the names this cell did not have before.
  `:limited`: the directory refused for a limit of its own; `:tried_often`: `organization`, whose
  doing it is (nil: the platform's), was told too often this hour that a name is taken. `ticket` grows with time in this cell: a
  release never undoes a reservation with a later one.
  """
  @callback reserve([entry()], ticket :: integer(), organization :: String.t() | nil) ::
              {:ok, [name()]} | {:taken, [name()]} | :unavailable | :limited | :tried_often

  @callback release([entry()], ticket :: integer()) :: :ok

  # {kind, schema, field, whose it is}. A kind is a namespace: a value is in use once in it.
  @sources [
    {"slug", Tenant, :slug, [:id]},
    {"slug", Reseller, :slug, [:id]},
    {"domain", Tenant, :sip_domain, [:id]},
    {"domain", Tenant, :custom_domain, [:id]},
    {"domain", Reseller, :portal_domain, [:id]},
    {"number", Did, :number, [:tenant_id, :reseller_id]},
    {"mac", Device, :mac, [:tenant_id]},
    {"user_email", User, :email, [:tenant_id]},
    {"reseller_admin_email", ResellerAdmin, :email, [:reseller_id]},
    {"api_key", ApiKey, :token_hash, [:tenant_id, :reseller_id]},
    {"scim_token", SsoSettings, :scim_token_hash, [:tenant_id]}
  ]

  # What a directory has of its own.
  @shared [Reseller, ResellerAdmin]

  # Where a form shows what is wrong with a field it does not have.
  @shown_at %{sip_domain: :slug, token_hash: :name}
  @page 500

  @doc """
  Runs `write`, in a directory's cell only once the new names in `changesets` (one, a list, or a
  function making them) are reserved, and releases the ones it replaced, or when `write` answers
  with an error the ones reserved for it. Refused, it returns `{:error, changeset}` as for a name
  taken here (`refusal/1` tells why), counted against the organization of `actor`. A function is called in a directory's cell and on the
  directory only: the place to check there what else `write` would refuse. The directory, being no cell, refuses every new
  company and number.
  """
  @spec write(term(), term(), (-> result)) :: result | {:error, Changeset.t()} when result: term()
  def write(changesets, actor, write) do
    cond do
      impl().member?() -> reserved(changesets |> value() |> List.wrap(), actor, write, ticket())
      impl().directory?() -> changesets |> value() |> List.wrap() |> on_directory(write)
      true -> write.()
    end
  end

  # Companies live in the cells: only its resellers and their admins have names there.
  defp on_directory(changesets, write) do
    case Enum.find(changesets, &made_in_a_cell?/1) do
      nil -> beside_cells(changesets, write)
      cs -> {:error, cs |> in_a_cell() |> with_action()}
    end
  end

  defp made_in_a_cell?(%{data: %schema{} = data}),
    do: schema in [Tenant, Did] and Ecto.get_meta(data, :state) == :built

  defp in_a_cell(%{data: %Tenant{}} = cs),
    do:
      Changeset.add_error(cs, :name, "a new organization is made in a cell, not on the directory")

  defp in_a_cell(cs),
    do: Changeset.add_error(cs, :number, "a new number is added in a cell, not on the directory")

  defp beside_cells(changesets, write) do
    {_old, _current, new} =
      changesets |> Enum.filter(&(&1.data.__struct__ in @shared)) |> names()

    if new == [] or Enum.any?(changesets, &(not &1.valid?)) do
      write.()
    else
      names = for {_, _, e} <- new, do: name(e)

      with {:taken, taken} <- impl().beside_cells(names, write),
           do: new |> Enum.filter(&among?(&1, taken)) |> refuse(:taken)
    end
  end

  defp among?({_, _, e}, names), do: name(e) in names

  @doc "Those of `names` that a reseller of this installation, or an admin of one, has: on the directory, its own."
  @spec shared([name()]) :: [name()]
  def shared(names) do
    entries = for {kind, value} <- names, do: %{kind: kind, value: value}
    @sources |> Enum.filter(&(elem(&1, 1) in @shared)) |> in_use(entries) |> Enum.map(&name/1)
  end

  @doc "Runs `delete`, then releases the names of `gone`: records, `{:organization, id}`, or a function giving them."
  @spec delete(term(), (-> result)) :: result when result: term()
  def delete(gone, delete) do
    if impl().member?() do
      ticket = ticket()
      entries = gone |> value() |> List.wrap() |> Enum.flat_map(&entries/1)
      release(delete.(), entries, ticket)
    else
      delete.()
    end
  end

  @doc """
  Why a changeset was refused: `:taken`, `:unavailable` (the directory did not answer), `:limited`
  (a limit of the directory, or of the names of others an organization may try) or nil.
  """
  @spec refusal(Changeset.t()) :: :taken | :unavailable | :limited | nil
  def refusal(%Changeset{errors: errors}),
    do: Enum.find_value(errors, fn {_, {_, opts}} -> opts[:reservation] end)

  @doc "A new record's id, known before it is written: a reservation names its organization."
  @spec with_id(Changeset.t(), String.t()) :: Changeset.t()
  def with_id(cs, id), do: %{cs | data: %{cs.data | id: id}}

  @doc "Before a reservation: the records `cs` newly points to exist, as the write's foreign keys ask."
  @spec refers(Changeset.t(), [{atom(), module()}]) :: Changeset.t()
  def refers(cs, schemas) do
    Enum.reduce(schemas, cs, fn {field, schema}, cs ->
      Changeset.validate_change(cs, field, &exists(schema, &1, &2))
    end)
  end

  defp exists(schema, field, id),
    do: if(Repo.get(schema, id), do: [], else: [{field, "does not exist"}])

  @doc "Every name in use here, read in pages as it is consumed (the platform's view)."
  @spec all() :: Enumerable.t()
  def all, do: Stream.flat_map(@sources, &rows/1)

  @doc "All names of a company here, each as `digest/1`."
  @spec digests(String.t()) :: [String.t()]
  def digests(tenant_id),
    # The ports of one device share its MAC.
    do: {:organization, tenant_id} |> entries() |> Enum.map(&digest/1) |> Enum.uniq()

  @doc "A name in 16 characters, to compare many in one request."
  # shortcut: a request to the directory takes 1 MB, some 50,000 names of one company; ask in parts when one has more.
  @spec digest(%{:kind => String.t(), :value => String.t(), optional(any()) => any()}) ::
          String.t()
  def digest(%{kind: kind, value: value}),
    do: :sha256 |> :crypto.hash("#{kind} #{value}") |> binary_part(0, 12) |> Base.encode64()

  defp reserved(changesets, actor, write, ticket) do
    {old, current, new} = names(changesets)
    kept = Enum.map(current, &elem(&1, 2))

    with {:ok, made} <- reserve(new, Enum.find(changesets, &(not &1.valid?)), actor, ticket) do
      made = for {_, _, e} <- new, name(e) in made, do: e
      # Raised, it may have been written: the reconciliation decides.
      write.() |> release(Enum.reject(old, &in?(&1, kept)), ticket) |> undo(made, ticket)
    end
  end

  # The names before, those after (with where they are written), and which of them are new.
  defp names(changesets) do
    old =
      for cs <- changesets,
          Ecto.get_meta(cs.data, :state) == :loaded,
          e <- entries(cs.data),
          do: e

    current = for cs <- changesets, {f, e} <- named(Changeset.apply_changes(cs)), do: {cs, f, e}
    {old, current, Enum.reject(current, fn {_, _, e} -> in?(e, old) end)}
  end

  defp reserve([], _invalid, _actor, _ticket), do: {:ok, []}
  defp reserve(_new, %Changeset{} = invalid, _, _), do: {:error, with_action(invalid)}

  defp reserve(new, nil, actor, ticket) do
    case Enum.filter(new, &used_here?/1) do
      [] -> ask(new, actor, ticket)
      used -> refuse(used, :taken)
    end
  end

  defp ask(new, actor, ticket) do
    entries = Enum.map(new, &elem(&1, 2))

    case impl().reserve(entries, ticket, acting(actor, entries)) do
      {:ok, made} -> {:ok, made}
      {:taken, names} -> new |> Enum.filter(&(name(elem(&1, 2)) in names)) |> refuse(:taken)
      why -> refuse(new, why)
    end
  end

  # A reseller's doings in its companies are its own: it could make a new one for each try.
  defp acting(%ResellerAdmin{reseller_id: id}, _), do: id
  defp acting(%ApiKey{} = key, _), do: key.reseller_id || key.tenant_id
  defp acting(%User{tenant_id: id}, _), do: id
  # The company's own identity provider.
  defp acting({:system, by}, [entry | _]) when by in ["scim", "sso"], do: entry.organization
  defp acting(_platform, _), do: nil

  # An adapter's ports share a MAC.
  defp used_here?({_, _, %{kind: "mac"}}), do: false

  defp used_here?({cs, field, %{kind: kind, value: value}}) do
    value = stored(kind, value)
    Repo.exists?(from s in cs.data.__struct__, where: field(s, ^field) == ^value)
  end

  defp entries({:organization, id}) do
    for {_, schema, field, owners} = source <- @sources,
        owned = Enum.reduce(owners, dynamic(false), &dynamic([s], field(s, ^&1) == ^id or ^&2)),
        row <-
          Repo.all(from s in set(schema, field), where: ^owned, select: map(s, ^[field | owners])),
        do: entry(source, row)
  end

  defp entries(record), do: Enum.map(named(record), &elem(&1, 1))

  # The directory has its names.
  defp named(%{from_directory: true}), do: []

  defp named(%schema{} = record) do
    for {_, ^schema, field, _} = source <- @sources,
        Map.get(record, field) != nil,
        do: {field, entry(source, record)}
  end

  defp entry({kind, _, field, owners}, row) do
    %{
      kind: kind,
      value: text(kind, Map.get(row, field)),
      organization: Enum.find_value(owners, &Map.get(row, &1))
    }
  end

  defp text(kind, hash) when kind in ["api_key", "scim_token"],
    do: Base.encode16(hash, case: :lower)

  defp text(_, value), do: String.downcase(value)

  defp stored(kind, hash) when kind in ["api_key", "scim_token"],
    do: Base.decode16!(hash, case: :lower)

  defp stored(_, value), do: value

  defp rows({_, schema, field, owners} = source) do
    [pk] = schema.__schema__(:primary_key)
    fields = Enum.uniq([pk, field | owners])

    nil
    |> Stream.unfold(fn last ->
      page = from s in set(schema, field), order_by: field(s, ^pk), limit: @page
      page = if last, do: where(page, [s], field(s, ^pk) > ^last), else: page

      case Repo.all(select(page, [s], map(s, ^fields))) do
        [] -> nil
        rows -> {rows, rows |> List.last() |> Map.fetch!(pk)}
      end
    end)
    |> Stream.concat()
    |> Stream.map(&entry(source, &1))
  end

  # But for what is a copy of the directory's, or an account that is there too: their names are there.
  defp set(ResellerAdmin, field) do
    from a in ResellerAdmin,
      where: not is_nil(field(a, ^field)) and not a.from_directory,
      where: a.id not in subquery(select(HandedUp.admins(), [a], a.id))
  end

  defp set(schema, field) do
    set = schema |> where([s], not is_nil(field(s, ^field))) |> not_gone(schema)

    if :from_directory in schema.__schema__(:fields),
      do: where(set, [s], not s.from_directory),
      else: set
  end

  # A company that went to another cell has its names there.
  defp not_gone(set, Tenant), do: where(set, [s], is_nil(s.moved_to))

  defp not_gone(set, schema) do
    gone = from t in Tenant, where: not is_nil(t.moved_to), select: t.id

    if :tenant_id in schema.__schema__(:fields),
      do: where(set, [s], is_nil(s.tenant_id) or s.tenant_id not in subquery(gone)),
      else: set
  end

  defp release(result, gone, ticket), do: give_up_after(result, :ok, gone, ticket)

  # One past the reservation's: another change that reserved the same name meanwhile keeps it.
  defp undo(result, made, ticket), do: give_up_after(result, :error, made, ticket + 1)

  # Nobody waits for it; one that is lost is put right by the next reconciliation.
  defp give_up_after(result, outcome, names, ticket) do
    if names != [] and is_tuple(result) and elem(result, 0) == outcome,
      do: {:ok, _} = Task.start(fn -> names |> unused() |> give_up(ticket) end)

    result
  end

  defp give_up([], _ticket), do: :ok
  defp give_up(unused, ticket), do: impl().release(unused, ticket)

  # An adapter's other port still has the MAC; a deleted organization's numbers stay.
  defp unused(entries) do
    used = in_use(@sources, entries)
    Enum.reject(entries, &in?(&1, used))
  end

  defp in_use(sources, entries) do
    for {kind, schema, field, _} <- sources,
        values = for(%{kind: ^kind, value: v} <- entries, do: stored(kind, v)),
        values != [],
        value <-
          Repo.all(
            from s in set(schema, field),
              where: field(s, ^field) in ^values,
              select: field(s, ^field)
          ),
        do: %{kind: kind, value: text(kind, value)}
  end

  defp refuse([{cs, _, _} | _] = refused, why) do
    fields = for {^cs, field, _} <- refused, uniq: true, do: Map.get(@shown_at, field, field)
    {:error, fields |> Enum.reduce(cs, &error(&2, &1, why)) |> with_action()}
  end

  defp error(cs, field, :unavailable) do
    Changeset.add_error(
      cs,
      field,
      "cannot be saved now: the central directory does not answer. Try again in a few minutes",
      reservation: :unavailable
    )
  end

  defp error(cs, field, :limited) do
    Changeset.add_error(
      cs,
      field,
      "cannot be saved: a limit of the central directory is reached. Ask the platform's administrator",
      reservation: :limited
    )
  end

  defp error(cs, field, :tried_often) do
    Changeset.add_error(
      cs,
      field,
      "cannot be saved: too many names already in use elsewhere were tried. Try again in an hour",
      reservation: :limited
    )
  end

  defp error(cs, field, :taken) when field in [:custom_domain, :portal_domain],
    do: Changeset.add_error(cs, field, "is in use", reservation: :taken)

  defp error(cs, field, :taken),
    do: Changeset.add_error(cs, field, "has already been taken", reservation: :taken)

  # As the Repo leaves a changeset it refused.
  defp with_action(cs),
    do: %{cs | action: if(Ecto.get_meta(cs.data, :state) == :loaded, do: :update, else: :insert)}

  defp in?(entry, entries), do: Enum.any?(entries, &(name(&1) == name(entry)))
  defp name(%{kind: kind, value: value}), do: {kind, value}

  defp value(fun) when is_function(fun, 0), do: fun.()
  defp value(value), do: value

  defp ticket, do: System.os_time(:microsecond)
  defp impl, do: Application.fetch_env!(:qpbx, __MODULE__)
end
