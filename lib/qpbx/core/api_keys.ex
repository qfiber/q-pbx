defmodule QPBX.Core.ApiKeys do
  @moduledoc """
  API keys (tenant scope: the tenant's keys; platform scope: the platform's keys) and the
  check behind every API request. A key is `qpbx_` and 43 random characters; only its
  SHA-256 is stored, so it is shown once. Revoking deletes the row: the next request with it
  fails. `QPBX.Core.Idempotency` keeps POST replays per key.
  """
  import Ecto.Query
  alias QPBX.Core.{ApiKey, Audit, Scope}
  alias QPBX.Repo

  # Write "last used" at most this often; every request is still checked.
  @touch_every 60

  def list(%Scope{} = scope) do
    Scope.run(scope, fn -> Repo.all(from k in own(scope), order_by: [desc: k.inserted_at]) end)
  end

  def change(attrs \\ %{}), do: ApiKey.changeset(%ApiKey{}, attrs)

  @doc "Creates a key: `{:ok, key, token}`; the token is not kept anywhere."
  def create(%Scope{} = scope, attrs, actor) do
    raw = :crypto.strong_rand_bytes(32)
    token = "qpbx_" <> Base.url_encode64(raw, padding: false)

    cs =
      %ApiKey{
        tenant_id: scope.tenant_id,
        prefix: String.slice(token, 0, 12),
        token_hash: hash(token)
      }
      |> ApiKey.changeset(attrs)
      |> within_creator(actor)

    Scope.run(scope, fn ->
      with {:ok, key} <- Repo.insert(cs) do
        Repo.insert!(
          Audit.entry(actor, "api_key.create", key, Map.take(key, [:name, :scopes, :expires_at]))
        )

        {:ok, key}
      end
    end)
    |> case do
      {:ok, key} -> {:ok, key, token}
      error -> error
    end
  end

  # A key made by another key gets no scope beyond its maker's, and expires no later than it
  # (a later expiry is cut to the maker's).
  defp within_creator(%{valid?: true} = cs, %ApiKey{} = creator) do
    expires = Ecto.Changeset.get_field(cs, :expires_at)

    cs =
      Ecto.Changeset.validate_subset(cs, :scopes, creator.scopes,
        message: "cannot go beyond the scopes of the key making it"
      )

    if creator.expires_at && (is_nil(expires) or DateTime.after?(expires, creator.expires_at)),
      do: Ecto.Changeset.put_change(cs, :expires_at, creator.expires_at),
      else: cs
  end

  defp within_creator(cs, _actor), do: cs

  @doc "Revokes (deletes) one of the scope's keys; its open event streams close at once."
  def revoke(%Scope{} = scope, id, actor) do
    scope
    |> Scope.run(fn ->
      case Repo.one(from k in own(scope), where: k.id == ^id) do
        nil ->
          {:error, :not_found}

        key ->
          Repo.delete!(key)
          Repo.insert!(Audit.entry(actor, "api_key.revoke", key, %{name: key.name}))
          {:ok, key}
      end
    end)
    |> tap(fn
      {:ok, key} ->
        QPBX.Events.publish(%QPBX.Events.ApiKeysRevoked{
          key_ids: [key.id],
          at: DateTime.utc_now()
        })

      _ ->
        :ok
    end)
  end

  @doc """
  The key behind a request's bearer token, with its tenant and plan: `{:ok, key}`, or
  `{:error, :invalid | :expired}`. Records use at most once a minute.
  """
  def authenticate("qpbx_" <> _ = token) do
    case Repo.one(from k in ApiKey, where: k.token_hash == ^hash(token), preload: [tenant: :plan]) do
      nil -> {:error, :invalid}
      key -> with :ok <- usable(key), do: {:ok, touch(key)}
    end
  end

  def authenticate(_), do: {:error, :invalid}

  defp usable(key) do
    cond do
      ApiKey.expired?(key) -> {:error, :expired}
      key.tenant && QPBX.Core.Suspension.suspended?(key.tenant) -> {:error, :suspended}
      true -> :ok
    end
  end

  @doc """
  A key by id, as `authenticate/1` checks it (revoked keys are gone, expired ones refused): for
  requests the app makes itself for a key, such as an agent's change a person approved later.
  """
  def authenticate_id(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %ApiKey{} = key <-
           Repo.one(from k in ApiKey, where: k.id == ^id, preload: [tenant: :plan]) do
      with :ok <- usable(key), do: {:ok, key}
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Requests per minute the key may make: the tenant's plan limit (nil: unlimited), or the platform's."
  def rate_limit(%ApiKey{tenant: nil}),
    do: QPBX.Core.PlatformLimits.get().api_requests_per_minute

  def rate_limit(%ApiKey{tenant: tenant}),
    do: QPBX.Core.effective_limits(tenant)[:api_rate_limit_per_minute]

  defp touch(%ApiKey{last_used_at: last} = key) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    if is_nil(last) or DateTime.diff(now, last) >= @touch_every do
      Repo.update_all(from(k in ApiKey, where: k.id == ^key.id), set: [last_used_at: now])
      %{key | last_used_at: now}
    else
      key
    end
  end

  defp own(%Scope{kind: :tenant, tenant_id: tid}),
    do: from(k in ApiKey, where: k.tenant_id == ^tid)

  defp own(%Scope{kind: :platform}), do: from(k in ApiKey, where: is_nil(k.tenant_id))

  defp hash(token), do: :crypto.hash(:sha256, token)
end
