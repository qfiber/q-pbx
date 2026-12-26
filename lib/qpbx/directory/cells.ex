defmodule QPBX.Directory.Cells do
  @moduledoc "The directory's side: its cells, their invitations and their certificates."
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Directory.{Authority, Cell, Entry, X509}
  alias QPBX.Repo

  # As long as an invitation of `qpbx cluster`.
  @token_seconds 86_400

  @spec invite(map(), term()) :: {:ok, Cell.t(), String.t()} | {:error, Ecto.Changeset.t()}
  def invite(attrs, actor) do
    secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    expires = DateTime.add(now(), @token_seconds)

    cs = Cell.changeset(%Cell{token_hash: hash(secret), token_expires_at: expires}, attrs)

    with {:ok, cell} <-
           audited(fn -> Repo.insert(cs) end, actor, "directory.cell_invited", [:address]),
         do: {:ok, cell, cell.id <> "." <> secret}
  end

  @spec list() :: [Cell.t()]
  def list, do: Repo.all(from c in Cell, order_by: c.name)

  @spec remove(String.t(), term()) :: {:ok, Cell.t()} | {:error, :not_found}
  def remove(name, actor) do
    remove = fn ->
      case Repo.one(from c in Cell, where: c.name == ^name, lock: "FOR UPDATE") do
        nil -> {:error, :not_found}
        # Its names go with it.
        cell -> Repo.delete(%{cell | entries: Repo.aggregate(names(cell), :count)})
      end
    end

    audited(remove, actor, "directory.cell_removed", [:address, :fingerprint, :entries])
  end

  defp names(cell), do: from(e in Entry, where: e.cell_id == ^cell.id)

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
         fingerprint = X509.fingerprint(certificate),
         {1, [cell]} <-
           Repo.update_all(from(c in Cell, where: c.fingerprint == ^fingerprint, select: c),
             set: [last_seen_at: now()]
           ) do
      {:ok, cell}
    else
      _ -> {:error, :unknown_cell}
    end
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
        joined_at: now()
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
