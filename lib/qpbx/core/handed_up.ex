defmodule QPBX.Core.HandedUp do
  @moduledoc """
  Core's part of an installation becoming the first cell of a new directory (#9, G-8, `QPBX.Directory.HandUp`): the
  settings (`QPBX.Core.SharedSettings`) as the directory's own, and of the resellers what those leave out, given once by the
  cell. On the directory their admins have no password: until they have set one up there, with a second factor, they go on
  signing in to the cell with their account there, which then becomes a copy (`QPBX.Core.DirectoryAccounts`).
  """
  import Ecto.Query
  alias Ecto.Changeset
  alias QPBX.Core.{Brand, CountrySpecialNumbers, DestinationClass, NumberClass, NumberRule, Plan}
  alias QPBX.Core.{PlatformSettings, Reseller, ResellerAdmin, SharedSettings}
  alias QPBX.Repo

  @doc "On a directory: how many of a kind its admins have made, `[{kind, count}]`; what a new installation starts with does not count."
  @spec made() :: [{String.t(), pos_integer()}]
  def made do
    classes =
      from c in DestinationClass,
        where: c.key not in ~w(local mobile international premium) or c.updated_at > c.inserted_at

    for {kind, rows} <- [
          {"plans", Plan},
          {"resellers", Reseller},
          {"prefixes", NumberClass},
          {"destination classes", classes}
        ],
        count = Repo.aggregate(rows, :count),
        count > 0,
        do: {kind, count}
  end

  @doc """
  On a new directory, in the caller's transaction: Core's part of its first cell's settings instead of what it started
  with. Nothing here depends on them yet, so `QPBX.Core.SharedCheck` has nothing to say. As copies, until `QPBX.Core.SharedSettings.own/1`.
  """
  @spec begin(SharedSettings.content()) :: :ok | {:error | :refused, String.t()}
  def begin(content) do
    Repo.delete_all(from r in NumberRule, where: is_nil(r.tenant_id))
    Repo.delete_all(CountrySpecialNumbers)

    with :ok <- SharedSettings.write_all(content, []),
         %{"billing_currency" => currency} <- content["platform_settings"] do
      # Also without a price in it.
      PlatformSettings
      |> Repo.get!(true)
      |> PlatformSettings.changeset(%{billing_currency: currency})
      |> SharedSettings.save()
    else
      {_, text} = error when is_binary(text) -> error
      _ -> {:error, "platform_settings: not a record"}
    end
  end

  @doc "In the cell: what is given of each of its own resellers. Marked are they, `moved`, and the admins given, `handed_up`."
  @spec give() :: [map()]
  def give do
    own = from r in Reseller, where: not r.from_directory
    Repo.update_all(own, set: [moved: true])

    for r <- Repo.all(from r in own, order_by: r.id) do
      {_, admins} =
        Repo.update_all(
          from(a in ResellerAdmin,
            where: a.reseller_id == ^r.id and not a.from_directory,
            select: map(a, [:id, :email, :name, :locale])
          ),
          set: [handed_up: true]
        )

      r
      |> Map.take([:id, :portal_domain, :onboarded_at])
      |> Map.merge(%{
        smtp_password: r.smtp_password && Base.encode64(r.smtp_password),
        admins: Enum.sort_by(admins, & &1.id)
      })
    end
  end

  @doc """
  On the directory, in the caller's transaction and after the settings with the resellers themselves: writes what
  `give/0` gave, as JSON.
  """
  @spec take(term()) :: :ok | {:error, String.t()}
  def take(rows) do
    with :ok <- SharedSettings.records(Reseller, rows),
         {:ok, rows} <- SharedSettings.with_ids(Reseller, rows),
         do: SharedSettings.each(rows, &take_one/1)
  end

  defp take_one(%{"id" => id, "admins" => admins} = row) do
    with %Reseller{} = r <- Repo.get(Reseller, id),
         :ok <- SharedSettings.records(ResellerAdmin, admins),
         {:ok, admins} <- SharedSettings.with_ids(ResellerAdmin, admins),
         {:ok, password} <- password(row["smtp_password"]),
         :ok <-
           r
           |> Brand.changeset(%{portal_domain: row["portal_domain"], smtp_password: password})
           |> Changeset.cast(row, [:onboarded_at])
           |> store(r),
         do: SharedSettings.each(admins, &admin(r, &1)),
         else: (
           nil -> {:error, "resellers: one that is not among the settings"}
           error -> error
         )
  end

  defp take_one(_), do: {:error, "resellers: not a list of records"}

  defp password(nil), do: {:ok, nil}

  defp password(text) when is_binary(text),
    do: with(:error <- Base.decode64(text), do: {:error, "resellers: smtp_password is invalid"})

  defp password(_), do: {:error, "resellers: smtp_password is invalid"}

  defp admin(r, row) do
    %ResellerAdmin{id: row["id"], reseller_id: r.id, handed_up: true}
    |> ResellerAdmin.changeset(row)
    |> store(r)
  end

  defp store(cs, r) do
    with {:error, text} <- SharedSettings.store(cs), do: {:error, "#{r.slug}: #{text}"}
  end

  @doc "In the cell: the admins handed up with a reseller that is a copy by now: the directory has them too."
  @spec admins() :: Ecto.Query.t()
  def admins do
    copied = from r in Reseller, where: r.from_directory and r.moved, select: r.id
    from a in ResellerAdmin, where: a.handed_up and a.reseller_id in subquery(copied)
  end

  @doc "On the directory: which of the `emails` are of admins that came with the first cell."
  @spec emails([String.t()]) :: [String.t()]
  def emails(emails),
    do:
      Repo.all(
        from a in ResellerAdmin, where: a.handed_up and a.email in ^emails, select: a.email
      )

  @doc "In the cell: the admins a copied reseller has here only, by email: the directory can neither show nor remove them."
  @spec only_here() :: [String.t()]
  def only_here do
    Repo.all(
      from a in ResellerAdmin,
        join: r in assoc(a, :reseller),
        where: r.from_directory and not a.from_directory and not a.handed_up,
        order_by: a.email,
        select: a.email
    )
  end
end
