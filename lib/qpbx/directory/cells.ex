defmodule QPBX.Directory.Cells do
  @moduledoc "The directory's side: its cells, their invitations and their certificates."
  import Ecto.Query
  alias QPBX.{Billing, Core}
  alias QPBX.Directory.{Authority, CallShare, Cell, Entry, HandUp, Moves, ResellerCell, X509}
  alias QPBX.Repo

  # As long as an invitation of `qpbx cluster`.
  @token_seconds 86_400

  @spec invite(map(), term(), boolean() | :first_cell) ::
          {:ok, Cell.t(), String.t()}
          | {:error, Ecto.Changeset.t() | {:removed, non_neg_integer()} | {:not_new, [tuple()]}}
  def invite(attrs, actor, known) do
    first? = known == :first_cell
    secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    secret = if first?, do: HandUp.mark() <> secret, else: secret
    expires = DateTime.add(now(), @token_seconds)

    invite = fn ->
      with %Cell{} = cell <- known(attrs, known) do
        cell
        |> Cell.changeset(attrs)
        |> Ecto.Changeset.change(hand_up: hand_up(cell, first?))
        |> Ecto.Changeset.change(token_hash: hash(secret), token_expires_at: expires)
        |> Repo.insert_or_update()
      end
    end

    fields = if first?, do: [:address, :hand_up], else: [:address]

    with {:ok, cell} <- audited(invite, actor, "directory.cell_invited", fields),
         do: {:ok, cell, cell.id <> "." <> secret}
  end

  defp hand_up(_cell, true), do: "awaited"
  defp hand_up(%{hand_up: "done"}, _), do: "done"
  defp hand_up(_cell, _), do: nil

  # The one that has not handed up yet is invited again as often as it takes, joined, removed or not.
  defp known(attrs, :first_cell) do
    cell = invited_as(attrs) || %Cell{}

    case HandUp.there(cell.id) do
      [] -> cell
      there -> {:error, {:not_new, there}}
    end
  end

  # A removed cell of that name comes back with its names once it joins.
  defp known(attrs, same_cell?) do
    case invited_as(attrs) do
      %Cell{removed_at: %DateTime{}} = cell when same_cell? -> cell
      %Cell{removed_at: %DateTime{}} = cell -> {:error, {:removed, counted(cell).entries}}
      _ -> %Cell{}
    end
  end

  defp invited_as(attrs) do
    name = %Cell{} |> Cell.changeset(attrs) |> Ecto.Changeset.get_field(:name)
    name && locked(name)
  end

  defp locked(name), do: Repo.one(from c in Cell, where: c.name == ^name, lock: "FOR UPDATE")

  @doc """
  What `fun` answers a request of the cell, in a transaction with the cell's row locked. The second of two of its requests at
  once is told to come again (`:busy`): waiting, they could hold every database connection.
  """
  @spec alone(Cell.t(), (Cell.t() -> answer)) :: answer | {:error, :busy | :unknown_cell}
        when answer: term()
  def alone(cell, fun) do
    {:ok, answer} = Repo.transaction(fn -> with({:ok, cell} <- lock(cell), do: fun.(cell)) end)
    answer
  end

  defp lock(%{id: id}) do
    cell = from c in Cell, where: c.id == ^id and is_nil(c.removed_at)

    case Repo.one(lock(cell, "FOR UPDATE SKIP LOCKED")) do
      nil -> {:error, if(Repo.exists?(cell), do: :busy, else: :unknown_cell)}
      cell -> {:ok, cell}
    end
  end

  @spec list() :: [Cell.t()]
  def list do
    held = Repo.all(from e in Entry, group_by: e.cell_id, select: {e.cell_id, count()})
    held = Map.new(held)
    for c <- Repo.all(from c in Cell, order_by: c.name), do: %{c | entries: held[c.id] || 0}
  end

  @spec remove(String.t(), term()) :: {:ok, Cell.t()} | {:error, :not_found}
  def remove(name, actor) do
    remove = fn ->
      with %Cell{} = cell <- locked(name) || {:error, :not_found},
           {:ok, _} <- cell |> Ecto.Changeset.change(ended(cell)) |> Repo.update() do
        # Invited again, it gets its resellers only from a platform admin.
        Repo.delete_all(from rc in ResellerCell, where: rc.cell_id == ^cell.id)
        Repo.delete_all(from s in CallShare, where: s.cell_id == ^cell.id)
        Moves.cell_gone(cell.id)
        Billing.cell_gone(cell.id)
        {:ok, counted(cell)}
      end
    end

    audited(remove, actor, "directory.cell_removed", [:address, :fingerprint, :entries])
  end

  defp ended(cell) do
    [
      removed_at: cell.removed_at || now(),
      fingerprint: nil,
      token_hash: nil,
      token_expires_at: nil,
      alerts: [],
      open_alerts: nil
    ]
  end

  @spec release(String.t(), term()) :: {:ok, Cell.t()} | {:error, :not_found | :not_removed}
  def release(name, actor) do
    release = fn ->
      case locked(name) do
        nil -> {:error, :not_found}
        %Cell{removed_at: nil} -> {:error, :not_removed}
        # Its names go with the row.
        cell -> cell |> counted() |> Repo.delete()
      end
    end

    audited(release, actor, "directory.cell_released", [:address, :entries])
  end

  defp counted(cell),
    do: %{cell | entries: Repo.aggregate(from(e in Entry, where: e.cell_id == ^cell.id), :count)}

  @spec accept(term(), term()) ::
          {:ok, binary(), binary()} | {:error, :invalid_token | :invalid_request}
  def accept(token, request) do
    result =
      Repo.transaction(fn ->
        with {:ok, cell} <- invited(token),
             {:ok, public} <- X509.requested_key(request) do
          authority = Authority.get()
          certificate = X509.issue(cell.name, public, authority.private_key)
          {:ok, _} = joined(cell, certificate)
          {certificate, authority.certificate}
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:ok, {certificate, authority}} <- result, do: {:ok, certificate, authority}
  end

  @spec seen(String.t()) :: {:ok, Cell.t()} | {:error, :unknown_cell}
  def seen(escaped_pem) do
    with {:ok, certificate} <- X509.from_escaped_pem(escaped_pem),
         %Authority{certificate: authority} <- Repo.get(Authority, true),
         true <- X509.signed?(certificate, authority),
         %Cell{} = cell <- Repo.get_by(Cell, fingerprint: X509.fingerprint(certificate)) do
      # Locked by another of its requests (QPBX.Directory.Index), which noted it as well.
      free = from c in Cell, where: c.id == ^cell.id, lock: "FOR UPDATE SKIP LOCKED", select: c.id

      Repo.update_all(from(c in Cell, where: c.id in subquery(free)), set: [last_seen_at: now()])
      {:ok, cell}
    else
      _ -> {:error, :unknown_cell}
    end
  end

  @spec refused(Cell.t(), term()) :: :ok | {:error, :busy | :unknown_cell}
  def refused(cell, text) do
    text = line(text, 1000)

    alone(cell, fn cell ->
      if text != cell.settings_error,
        do: Repo.update_all(from(c in Cell, where: c.id == ^cell.id), set: [settings_error: text])

      :ok
    end)
  end

  @doc "A cell's own words, which a page or a terminal shows, as one line of text; nil for anything else."
  @spec line(term(), pos_integer()) :: String.t() | nil
  def line(text, most \\ 255)

  # By codepoints: one letter may carry megabytes of accents.
  def line(text, most) when is_binary(text),
    do:
      text
      |> Stream.unfold(&String.next_codepoint/1)
      |> Enum.take(most)
      |> Enum.join()
      |> String.replace(~r/(?:[^[:print:]]|\p{Cf})+/u, " ")

  def line(_, _most), do: nil

  @doc "An alert's texts as a cell gives them, `%{locale => [title, message]}` with `\"en\"`: those of the languages here, cut, on one line and without links; or nil."
  @spec texts(term()) :: %{String.t() => [String.t()]} | nil
  def texts(%{"en" => _} = texts) do
    known = for %{code: l} <- Application.fetch_env!(:qpbx, :locales), t = texts[l], do: {l, t}

    if Enum.all?(known, &match?({_, [t, m]} when is_binary(t) and is_binary(m), &1)),
      do: Map.new(known, fn {l, [t, m]} -> {l, [words(t, 150, l), words(m, 1_000, l)]} end)
  end

  def texts(_), do: nil

  # Without links: the directory's emails and pages have only its own.
  defp words(text, most, "en"),
    do: ~r/[\x{2066}-\x{2069}]/u |> Regex.replace(text, "") |> plain(most) |> without_links()

  # Its values keep their own direction: the characters around each stay, and are closed where the text is cut.
  defp words(text, most, _locale) do
    {words, _, open} =
      ~r/[\x{2068}\x{2069}]/u
      |> Regex.split(text, include_captures: true)
      |> Enum.reduce({"", most, 0}, &isolated/2)

    without_links(words) <> String.duplicate("\u{2069}", open)
  end

  defp isolated(_, {_, left, _} = cut) when left <= 0, do: cut
  defp isolated("\u{2068}", {words, left, open}), do: {words <> "\u{2068}", left - 1, open + 1}
  defp isolated("\u{2069}", {_, _, 0} = words), do: words
  defp isolated("\u{2069}", {words, left, open}), do: {words <> "\u{2069}", left - 1, open - 1}

  defp isolated("", words), do: words

  defp isolated(part, {words, left, open}) do
    part = plain(part, left)
    {words <> part, left - length(String.codepoints(part)), open}
  end

  # Full-width letters and the like as plain ones, which may be more of them.
  defp plain(text, most),
    do: text |> line(most) |> String.normalize(:nfkc) |> line(most)

  # In this order: an address with `//`, the web's with any slashes, `//` alone, mailto and www, a name with a path.
  @link ~r"""
  (?: [a-z][a-z0-9+.-]*:[\s\p{Cf}]*//
    | https?:(?:[\s\p{Cf}/\\]*[/\\]|(?=\S))
    | (?<![^\s\p{Cf}])//(?=\S)
    | mailto:
    | \bwww\.
    | [\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)*\.\p{L}{2,}(?::\d+)?/
  )[^\s\x{2068}\x{2069}]*
  """iux

  # The marks of direction inside stay: each has its other half.
  defp without_links(text) do
    Regex.replace(@link, text, fn link ->
      "…" <> String.replace(link, ~r/[^\x{2068}\x{2069}]/u, "")
    end)
  end

  # The row stays locked until the token is gone: of two uses at once the second finds none.
  defp invited(token) do
    with true <- is_binary(token),
         [id, secret] <- String.split(token, ".", parts: 2),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Cell{token_hash: hash} = cell when is_binary(hash) <-
           Repo.one(from c in Cell, where: c.id == ^id, lock: "FOR UPDATE"),
         true <- Plug.Crypto.secure_compare(hash(secret), hash),
         true <- DateTime.after?(cell.token_expires_at, DateTime.utc_now()) do
      {:ok, cell}
    else
      _ -> {:error, :invalid_token}
    end
  end

  defp joined(cell, certificate) do
    cs =
      Ecto.Changeset.change(cell,
        token_hash: nil,
        token_expires_at: nil,
        fingerprint: X509.fingerprint(certificate),
        joined_at: now(),
        removed_at: nil
      )

    audited(
      fn -> Repo.update(cs) end,
      {:system, "directory"},
      "directory.cell_joined",
      [:address, :fingerprint]
    )
  end

  defp audited(write, actor, action, fields) do
    Repo.transaction(fn ->
      with {:ok, cell} <- write.(),
           {:ok, _} <- Core.audit(actor, action, cell, Map.take(cell, fields)) do
        cell
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp hash(secret), do: :crypto.hash(:sha256, secret)
  defp now, do: DateTime.utc_now(:second)
end
