defmodule QPBX.Directory.HandUp do
  @moduledoc """
  An existing installation becomes the first cell of a new directory (G-8): joined with a token of `invite_cell/3` with
  `:first_cell`, it hands up what the platform decides once (`QPBX.Directory.Settings`) and its resellers with what the
  settings leave out of them. The directory writes all of it as its own or nothing, once, and gives the cell no settings
  before; the usual copy brings the same back. It comes in parts, since nginx takes 1 MB, kept in memory until the
  last: passwords are among it.
  """
  import Ecto.Query
  alias QPBX.{Billing, Core, Notify, Repo}
  alias QPBX.Core.{HandedUp, Reseller, ResellerAdmin, SharedSettings}

  alias QPBX.Directory.{
    Cell,
    Cells,
    Entry,
    Membership,
    ResellerCell,
    Resellers,
    ResellerUse,
    Settings
  }

  # In base64 well under the 1 MB nginx lets through, and the most parts taken (30 MB).
  @part 600_000
  @most_parts 50
  # The last part waits until all is written, under nginx's 60 s.
  @patient [receive_timeout: 55_000, request_timeout: 55_000]
  @mark "first."
  @actor {:system, "directory"}
  # Of a reseller's row, by the directory's own secret or certificates.
  @marks ~w(directory_mark domain_mark)
  @themes ~w(light dark)

  ## On the directory

  @doc "Keeps the parts of the one cell that is at it; a restart in between, and the cell begins again."
  def children,
    do: [%{id: __MODULE__, start: {Agent, :start_link, [fn -> nil end, [name: __MODULE__]]}}]

  @doc "Before the secret of a token whose cell hands up its settings: the cell asks its admin first."
  def mark, do: @mark

  @doc """
  What is on the directory already, `[{kind, count}]`: only one without a cell and without anything of an admin's making
  takes a first cell. `cell_id`: the one that is to hand up.
  """
  @spec there(String.t() | nil) :: [{String.t(), pos_integer()}]
  def there(cell_id \\ nil) do
    cells =
      Repo.all(from c in Cell, select: {c.id, c.hand_up})
      |> Enum.count(&(&1 != {cell_id, "awaited"}))

    if(cells > 0, do: [{"cells", cells}], else: []) ++ HandedUp.made()
  end

  @doc "`there/1` in words."
  @spec words([{String.t(), pos_integer()}]) :: String.t()
  def words(there), do: Enum.map_join(there, ", ", fn {kind, count} -> "#{kind}: #{count}" end)

  @doc """
  A part of what the cell hands up (`part` from 0, `parts`, the SHA-256 `hash` of the whole, `data` in base64), or without one
  only the question: `{:ok, %{state: state}}`, `"awaited"`, `"done"` or nil (it was not invited so), with `refused`, why
  nothing of it was taken.
  """
  @spec take(Cell.t(), map()) :: {:ok, map()} | {:error, :invalid_request}
  def take(%{hand_up: "awaited"} = cell, %{"part" => _} = said) do
    with {:ok, whole} <- keep(cell, said), {:ok, content} <- read(whole, said["hash"]) do
      case write(cell, content) do
        {:ok, state} -> {:ok, %{state: state}}
        {:error, text} -> {:ok, %{state: "awaited", refused: Cells.line(text, 1000)}}
      end
    end
  end

  def take(cell, _said), do: {:ok, %{state: cell.hand_up}}

  defp keep(%{id: id}, %{"part" => n, "parts" => parts, "hash" => hash, "data" => data})
       when is_integer(n) and n >= 0 and is_integer(parts) and n < parts and parts <= @most_parts and
              is_binary(hash) and is_binary(data) and byte_size(data) <= 2 * @part do
    with {:ok, bytes} <- Base.decode64(data),
         [_ | _] = got <- Agent.get_and_update(__MODULE__, &with_part(&1, {id, hash}, n, bytes)) do
      if n + 1 == parts, do: {:ok, whole(got)}, else: {:ok, %{state: "awaited"}}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp keep(_cell, _said), do: {:error, :invalid_request}

  defp whole(got) do
    Agent.update(__MODULE__, fn _ -> nil end)
    got |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp with_part(_kept, of, 0, bytes), do: {[bytes], {of, [bytes]}}

  defp with_part({of, got}, of, n, bytes) when length(got) == n,
    do: {[bytes | got], {of, [bytes | got]}}

  defp with_part(kept, _of, _n, _bytes), do: {nil, kept}

  defp read(%{state: _} = waits, _hash), do: {:ok, waits}

  defp read(json, hash) do
    with true <- hash(json) == hash,
         {:ok, %{"first_cell" => _} = content} <- Jason.decode(json) do
      {:ok, content}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp write(_cell, %{state: state}), do: {:ok, state}

  defp write(%{id: id}, content) do
    Repo.transaction(fn ->
      mine = from c in Cell, where: c.id == ^id and is_nil(c.removed_at), lock: "FOR UPDATE"

      with {:error, text} <- write_once(Repo.one(mine), content), do: Repo.rollback(text)
    end)
  rescue
    # A value the database refuses.
    e in [Postgrex.Error, Ecto.ConstraintError] -> {:error, Exception.message(e)}
  after
    Settings.changing()
  end

  defp write_once(nil, _content), do: {:error, "the cell was removed"}

  defp write_once(%{hand_up: "awaited"} = cell, content),
    do: with(:ok <- write_all(cell, content), do: "done")

  # Two at once: the second finds it done.
  defp write_once(%{hand_up: state}, _content), do: state

  defp write_all(cell, %{"first_cell" => rows} = content) do
    with :ok <- new(cell),
         :ok <- same_release(rows),
         :ok <- HandedUp.begin(content),
         {:ok, _} <- Billing.apply_shared_settings(content, [], nil),
         {:ok, _} <- Notify.apply_shared_settings(content),
         ids = for({r, _} <- Core.list_resellers(), do: r.id),
         :ok = Notify.own_shared_settings(),
         [] = SharedSettings.own(ids),
         :ok <- same(content),
         :ok <- HandedUp.take(rows),
         true <-
           Enum.sort(ids) == rows |> Enum.map(& &1["id"]) |> Enum.sort() ||
             {:error, "resellers: not those of the settings"},
         :ok <- SharedSettings.each(rows, &more/1),
         :ok <- let_in(cell, ids, rows) do
      done = cell |> Ecto.Changeset.change(hand_up: "done") |> Repo.update!()
      {:ok, _} = Core.audit(@actor, "directory.cell_handed_up", done, counts(content))
      # Last: files do not roll back.
      SharedSettings.each(rows, &logos/1)
    else
      {_, text} when is_binary(text) -> {:error, text}
    end
  end

  # Without the counts every release from this one on gives.
  defp same_release(rows) do
    if is_list(rows) and Enum.any?(rows, &(is_map(&1) and not is_map_key(&1, "use"))),
      do: {:error, "this installation has an older release than the directory: upgrade it first"},
      else: :ok
  end

  defp new(cell) do
    case there(cell.id) do
      [] ->
        :ok

      there ->
        {:error,
         "the directory is not new any more (#{words(there)}): remove these there, then try again"}
    end
  end

  # What the cells copy from here on is what this one has: nothing changes for it.
  defp same(content) do
    mine = Settings.json() |> Jason.decode!()
    kinds = Enum.uniq(Map.keys(mine) ++ Map.keys(content)) -- ["first_cell"]

    case Enum.reject(kinds, &(plain(mine[&1]) == plain(content[&1]))) do
      [] ->
        :ok

      other ->
        {:error,
         "these would not be the same on the directory: #{other |> Enum.sort() |> Enum.join(", ")}. " <>
           "Both servers need the same release, and the directory the emails it came with"}
    end
  end

  # In no order: two databases may sort texts otherwise.
  defp plain(rows) when is_list(rows),
    do: rows |> Enum.map(&if(is_map(&1), do: Map.drop(&1, @marks), else: &1)) |> Enum.sort()

  defp plain(fields), do: fields

  defp more(%{"id" => id, "admins" => admins} = row) do
    r = Core.get_reseller!(id)

    with {:ok, _} <- Billing.put_discount(r, row["discount"], @actor),
         :ok <- SharedSettings.each(admins, &notifications/1) do
      :ok
    else
      {:error, %{errors: errors}} -> {:error, "#{r.slug}: discount #{inspect(errors)}"}
      error -> error
    end
  end

  defp notifications(%{"id" => id, "notifications" => %{} = choices}) do
    case Notify.save_my_preference(%ResellerAdmin{id: id}, choices) do
      {:ok, _} -> :ok
      {:error, cs} -> {:error, "notification choices: #{inspect(cs.errors)}"}
    end
  end

  defp notifications(_), do: :ok

  # Their names are the directory's now; its companies' and their keys stay the cell's.
  defp let_in(cell, ids, rows) do
    Repo.insert_all(ResellerCell, Enum.map(ids, &%{reseller_id: &1, cell_id: cell.id}))
    Resellers.note(cell)

    Repo.delete_all(
      from e in Entry,
        where: e.cell_id == ^cell.id and e.organization_id in ^ids,
        where: e.kind in ~w(slug domain reseller_admin_email)
    )

    # Without them the cell's first share of a reseller's calls would be none.
    rows
    |> Enum.map(& &1["use"])
    |> Enum.chunk_every(500)
    |> SharedSettings.each(fn counts ->
      case ResellerUse.counted(cell, counts) do
        {:ok, _} -> :ok
        {:error, _} -> {:error, "resellers: use"}
      end
    end)
  end

  defp logos(row), do: SharedSettings.each(@themes, &logo_of(row, &1))

  defp logo_of(row, theme) do
    r = Core.get_reseller!(row["id"])

    with logo when is_binary(logo) <- row["logo_" <> theme],
         {:ok, logo} <- Base.decode64(logo),
         {:ok, _} <- Notify.put_brand_logo(r, theme, logo, @actor) do
      :ok
    else
      nil ->
        :ok

      _ ->
        for {r, _} <- Core.list_resellers(), do: Notify.delete_logos([r.logo_light, r.logo_dark])
        {:error, "#{r.slug}: a logo that is no image"}
    end
  end

  ## In the cell

  @doc "Whether the cell with this token hands up its settings."
  @spec first?(String.t()) :: boolean()
  def first?(token), do: match?([_, @mark <> _], String.split(token, ".", parts: 2))

  @doc "How many of each kind would be handed up; `resellers` by name."
  @spec summary() :: map()
  def summary, do: Settings.json() |> Jason.decode!() |> counts()

  @doc "Where it stands, as the directory says: `{:ok, state}` as `take/2`, or `{:error, text}`."
  @spec state() :: {:ok, String.t() | nil} | {:error, String.t()}
  def state, do: ask(%{}, [])

  @doc "Hands up everything: `{:ok, counts}`, or `{:error, text}`: nothing was taken, or the answer got lost."
  @spec give() :: {:ok, map()} | {:error, String.t()}
  def give do
    with {:ok, rows} <- HandedUp.give() |> rows() do
      content = Settings.json() |> Jason.decode!() |> Map.put("first_cell", rows)
      json = Jason.encode!(content)
      parts = div(byte_size(json) - 1, @part) + 1

      if parts > @most_parts,
        do: {:error, "more than 30 MB to hand up"},
        else: send_parts(json, parts, counts(content))
    end
  end

  defp send_parts(json, parts, counts) do
    hash = hash(json)

    Enum.reduce_while(0..(parts - 1), nil, fn n, _ ->
      from = n * @part
      data = json |> binary_part(from, min(@part, byte_size(json) - from)) |> Base.encode64()

      case ask(%{part: n, parts: parts, hash: hash, data: data}, @patient) do
        {:ok, "awaited"} when n + 1 < parts -> {:cont, nil}
        {:ok, "done"} -> {:halt, {:ok, counts}}
        {:ok, _} -> {:halt, {:error, "unexpected answer"}}
        error -> {:halt, error}
      end
    end)
  end

  defp ask(body, timeouts) do
    case Membership.ask("/directory/hand_up", body, timeouts) do
      {:ok, %{"refused" => text}} when is_binary(text) ->
        {:error, "nothing was handed up: " <> Cells.line(text, 1000)}

      {:ok, %{"state" => state}} ->
        {:ok, state}

      {:ok, _} ->
        {:error, "unexpected answer"}

      error ->
        error
    end
  end

  defp rows(given) do
    discounts = for %{reseller_id: id} = d <- Billing.list_discounts(), id, into: %{}, do: {id, d}
    uses = given |> Enum.map(& &1.id) |> Core.reseller_use_here()

    Enum.reduce_while(given, {:ok, []}, fn row, {:ok, rows} ->
      r = Core.get_reseller!(row.id)

      with {:ok, light} <- logo(r, "light"), {:ok, dark} <- logo(r, "dark") do
        more = %{
          use: Map.put(uses[r.id], :id, r.id),
          discount: discounts[r.id] && Decimal.to_string(discounts[r.id].percent, :normal),
          logo_light: light,
          logo_dark: dark,
          admins: Enum.map(row.admins, &Map.put(&1, :notifications, choices(&1.id)))
        }

        {:cont, {:ok, [Map.merge(row, more) | rows]}}
      else
        :error ->
          {:halt, {:error, "a logo of #{r.slug} cannot be read: put it anew or remove it"}}
      end
    end)
  end

  defp logo(%Reseller{logo_light: nil}, "light"), do: {:ok, nil}
  defp logo(%Reseller{logo_dark: nil}, "dark"), do: {:ok, nil}

  defp logo(r, theme),
    do: with({:ok, _type, logo} <- Notify.brand_logo(r, theme), do: {:ok, Base.encode64(logo)})

  defp choices(id) do
    with %{} = choices <- Notify.my_preference(%ResellerAdmin{id: id}),
         do: Map.take(choices, [:channels, :quiet_start, :quiet_end, :timezone, :phone_alerts])
  end

  defp counts(content) do
    kinds = ~w(plans prices destination_classes number_classes special_numbers email_texts)
    resellers = for %{"name" => name} <- content["resellers"], do: name

    content
    |> Map.take(kinds)
    |> Map.new(fn {k, v} -> {k, length(v)} end)
    |> Map.put("resellers", Enum.sort(resellers))
  end

  defp hash(json), do: :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
end
