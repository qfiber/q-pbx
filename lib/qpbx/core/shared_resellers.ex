defmodule QPBX.Core.SharedResellers do
  @moduledoc """
  The resellers as a directory copies them to its cells (`QPBX.Core.SharedSettings`): all of one but its
  portal domain (only whether it is still one a cell had before, `QPBX.Core.HandedUp`), its admins, and its mail server's password and logos, which a cell asks for by themselves
  (`QPBX.Directory.Resellers`) when the row's mark is another. A copy the directory has no more stays, as
  last copied, while something hangs on it.
  """
  import Ecto.Query
  alias Ecto.Changeset

  alias QPBX.Core.{
    Addresses,
    Brand,
    Brands,
    Did,
    Reseller,
    Resellers,
    SharedCheck,
    SharedSettings,
    SmtpFields,
    Suspension,
    Tenant
  }

  alias QPBX.Repo

  @fields [:id, :name, :slug, :plan_ids, :suspended_at] ++
            Reseller.limits() ++ Brand.look_fields() ++ (SmtpFields.fields() -- [:smtp_password])
  @taken Enum.map([:directory_mark | @fields], &Atom.to_string/1)

  @doc "The resellers for `SharedSettings.export/0`, but not the copies the directory has no more."
  @spec export() :: [map()]
  def export do
    for r <- Repo.all(from r in Reseller, where: is_nil(r.directory_removed_at), order_by: r.id),
        do:
          r
          |> Map.take(@fields)
          |> Map.merge(%{directory_mark: mark(r), domain_mark: domain_mark(r)})
  end

  # Its own domain's hash while its certificate is not issued here: until then its DNS may lead to the cell that had it.
  defp domain_mark(%{portal_domain: nil}), do: nil

  defp domain_mark(%{portal_domain: domain}),
    do: if(not Addresses.issued?(domain), do: hash(domain))

  defp hash(text), do: :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower)

  @doc "Changes with the password and the logos, and tells nothing about them; nil: it has none."
  @spec mark(Reseller.t()) :: String.t() | nil
  def mark(%Reseller{from_directory: true} = r), do: r.directory_mark
  def mark(%Reseller{smtp_password: nil, logo_light: nil, logo_dark: nil}), do: nil

  def mark(%Reseller{} = r) do
    secret = Application.fetch_env!(:qpbx, :token_secret)
    of = :erlang.term_to_binary({"reseller", r.id, r.smtp_password, r.logo_light, r.logo_dark})
    :hmac |> :crypto.mac(:sha256, secret, of) |> Base.encode16(case: :lower)
  end

  @doc "Writes the directory's over the cell's copies, in the copy's transaction. `billed`: ids Billing still needs."
  @spec write(term(), [String.t()]) :: :ok | {:error | :refused, String.t()}
  def write(nil, _billed), do: :ok

  def write(rows, billed) do
    with :ok <- SharedSettings.records(Reseller, rows),
         {:ok, rows} <- SharedSettings.with_ids(Reseller, rows),
         :ok <- free_names(rows, billed) do
      ids = Enum.map(rows, & &1["id"])

      Repo.update_all(
        from(r in Reseller,
          where: r.from_directory and is_nil(r.directory_removed_at) and r.id not in ^ids
        ),
        set: [
          directory_removed_at: DateTime.utc_now(:second),
          elsewhere_tenants: 0,
          elsewhere_extensions: 0,
          elsewhere_numbers: 0,
          calls_share: nil,
          calls_grant: 0,
          calls_proof: nil
        ]
      )

      SharedSettings.write(Reseller, [:id], rows, &changeset/2, &%Reseller{id: &1["id"]})
    end
  end

  defp changeset(r, row) do
    # Its own domain leads to the directory, but one that was here before only once its DNS does.
    own = r.portal_domain
    domain = if (r.moved and own) && hash(own) == row["domain_mark"], do: own
    row = Map.take(row, @taken)

    r
    |> Reseller.changeset(row)
    |> Resellers.plans_exist()
    |> Brand.changeset(row)
    |> Changeset.cast(row, [:suspended_at, :directory_mark])
    |> Changeset.change(portal_domain: domain, directory_removed_at: nil)
    |> adopt()
  end

  # What the cell's own had of a password and logos is asked for anew, also when the directory has none.
  defp adopt(%{data: %{from_directory: own}} = cs) do
    if own == false and Ecto.get_meta(cs.data, :state) == :loaded,
      do: Changeset.change(cs, directory_mark_taken: "none"),
      else: cs
  end

  # A name or short name is one reseller's. A copy that is about to go gives way, another refuses the whole.
  defp free_names(rows, billed) do
    names = Map.new(rows, &{&1["id"], &1["name"]})
    {theirs, others} = Enum.split_with(Repo.all(Reseller), &is_map_key(names, &1.id))
    going = for r <- unused(billed), do: r.id
    {going, staying} = Enum.split_with(others, &(&1.id in going))
    slugs = Enum.map(rows, & &1["slug"])
    named = for r <- staying, r.name in Map.values(names), do: r.name
    companies = Repo.all(from t in Tenant, where: t.slug in ^texts(slugs), select: t.slug)
    short = companies ++ for r <- staying, r.slug in slugs, do: r.slug

    case Enum.reject([same_name(named), same_slug(short)], &is_nil/1) do
      [] ->
        # Two of them may have changed names with each other.
        for r <- theirs, r.name != names[r.id], do: set(r, name: r.id)

        for r <- going,
            r.name in Map.values(names) or r.slug in slugs,
            do: set(r, name: r.id, slug: r.id)

        :ok

      wrong ->
        {:refused, Enum.join(wrong, "; ")}
    end
  end

  defp texts(values), do: Enum.filter(values, &is_binary/1)

  defp same_name(names),
    do:
      SharedCheck.named(
        names,
        "resellers here with the name of another on the directory",
        "rename them here or there"
      )

  defp same_slug(slugs) do
    SharedCheck.named(
      slugs,
      "short names of resellers on the directory that others have here",
      "a short name cannot be changed: make those resellers anew there, with another"
    )
  end

  defp set(r, fields), do: r |> Changeset.change(fields) |> Repo.update!()

  @doc "Copies with no company, number or anything in `billed` here."
  @spec unused([String.t()]) :: [Reseller.t()]
  def unused(billed) do
    Repo.all(
      from r in Reseller,
        as: :r,
        where: r.from_directory and r.id not in ^billed,
        where: not exists(from t in Tenant, where: t.reseller_id == parent_as(:r).id),
        where: not exists(from d in Did, where: d.reseller_id == parent_as(:r).id)
    )
  end

  @doc "Those of them the directory has no more."
  @spec gone([String.t()]) :: [Reseller.t()]
  def gone(billed), do: Enum.filter(unused(billed), & &1.directory_removed_at)

  @doc "Removes such a one, audited."
  @spec remove(Reseller.t()) :: {:ok, Reseller.t()} | {:error, term()}
  def remove(%Reseller{from_directory: true} = r), do: Resellers.remove(r, {:system, "directory"})

  @doc "Copies with a company here, or this cell's own before, whose password or logos are not the directory's last."
  @spec wanting() :: [Reseller.t()]
  def wanting do
    Repo.all(
      from r in Reseller,
        where: r.from_directory and is_nil(r.directory_removed_at),
        where: fragment("? IS DISTINCT FROM ?", r.directory_mark, r.directory_mark_taken),
        where: r.moved or r.id in subquery(with_companies())
    )
  end

  defp with_companies,
    do: from(t in Tenant, where: not is_nil(t.reseller_id), select: t.reseller_id)

  @doc "Keeps a copy's password, nil: none."
  @spec put_password(Reseller.t(), String.t() | nil) :: :ok
  def put_password(r, password), do: keep(r, smtp_password: password)

  @doc "`Brands.put_logo/4` for a copy."
  @spec put_logo(Reseller.t(), String.t(), String.t() | nil) ::
          {:ok, Reseller.t(), String.t() | nil} | {:error, term()}
  def put_logo(r, theme, key), do: Brands.set_logo(r, theme, key, {:system, "directory"})

  @doc "The password and logos of the mark in `r` are here."
  @spec taken(Reseller.t()) :: :ok
  def taken(r), do: keep(r, directory_mark_taken: r.directory_mark)

  # Not one that is the cell's own by now.
  defp keep(%{id: id}, fields) do
    Repo.update_all(from(r in Reseller, where: r.id == ^id and r.from_directory), set: fields)
    :ok
  end

  @doc """
  After the commit: what follows a change of these copies (their rows as they were), as
  `QPBX.Core.Suspension` does it; `:all`: after a start, when the last one may have been cut off.
  """
  @spec announce([map()] | :all) :: :ok
  def announce(:all) do
    # Call control reads everything anew then.
    for r <- Repo.all(from r in Reseller, where: r.from_directory and not is_nil(r.suspended_at)),
        do: Suspension.end_sessions(r)

    :ok
  end

  def announce(old) do
    ids = Enum.map(old, & &1.id)
    for r <- Repo.all(from r in Reseller, where: r.id in ^ids), do: Suspension.follow(r)
    :ok
  end

  @doc """
  The copies are the cell's own from here on, in the caller's transaction; one without a company goes,
  unless it was its own before or is in `billed`. The files of those that went, to be deleted after it.
  """
  @spec own([String.t()]) :: [String.t()]
  def own(billed) do
    copies = from r in Reseller, where: r.from_directory

    {_, logos} =
      Repo.delete_all(
        from r in copies,
          where: not r.moved and r.id not in ^billed,
          where: r.id not in subquery(with_companies()),
          select: [r.logo_light, r.logo_dark]
      )

    Repo.update_all(copies,
      set: [
        from_directory: false,
        directory_mark: nil,
        directory_mark_taken: nil,
        directory_removed_at: nil,
        elsewhere_tenants: 0,
        elsewhere_extensions: 0,
        elsewhere_numbers: 0,
        calls_share: nil,
        calls_grant: 0,
        calls_proof: nil
      ]
    )

    logos |> List.flatten() |> Enum.reject(&is_nil/1)
  end
end
