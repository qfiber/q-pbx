defmodule QPBX.Core.Audit do
  @moduledoc "Writes audit entries inside the same transaction as the change."
  import Ecto.Query, only: [from: 2]
  alias Ecto.Multi
  alias QPBX.Core.{ApiKey, AuditLog, Did, PlatformAdmin, Reseller, ResellerAdmin, Tenant, User}

  # Never written to the audit log, even as changed values.
  @secret_fields ~w(hashed_password password totp_secret ha1 push_token token_hash smtp_password
                    captcha_secret client_secret sso_subject scim_token_hash recovery_codes pin pin_hash moderator_pin moderator_pin_hash)a

  @type actor ::
          %PlatformAdmin{} | %ResellerAdmin{} | %User{} | %ApiKey{} | {:system, String.t()}

  @doc """
  Appends an audit insert to `multi`. `target_step` names the multi step whose result is the
  changed record; `changes` is a changeset or a map of what changed.
  """
  def add(%Multi{} = multi, actor, action, target_step, changes) do
    Multi.insert(multi, {:audit, target_step}, fn results ->
      target = Map.fetch!(results, target_step)
      entry(actor, action, target, changes)
    end)
  end

  @doc "Runs `multi` in a transaction and returns the result of `step`."
  def commit(%Multi{} = multi, step) do
    case QPBX.Repo.transaction(multi) do
      {:ok, results} -> {:ok, Map.fetch!(results, step)}
      {:error, _step, reason, _} -> {:error, reason}
      # Rolled back by `entry/4`.
      {:error, reason} -> {:error, reason}
    end
  end

  def entry(actor, action, target, changes) do
    {actor_type, actor_id} = actor_ref(actor)
    # The target's tenant, else the actor's, else the one the details name (a platform admin
    # or a system job acting in a tenant).
    tenant_id = tenant_of(target) || tenant_of(actor) || tenant_of(changes)
    tenant = tenant(target, tenant_id)
    if tenant, do: not_moving(tenant, actor)

    %AuditLog{
      tenant_id: tenant_id,
      reseller_id: reseller_of(target) || reseller_of(tenant) || reseller_of(actor),
      actor_type: actor_type,
      actor_id: actor_id,
      actor_label: actor_label(actor),
      action: action,
      target_type: target && target.__struct__ |> Module.split() |> List.last(),
      target_id: target && Map.get(target, :id),
      target_label: target_label(target),
      tenant_label: tenant && label(tenant.name),
      changes: clean(changes)
    }
  end

  # Every change of an admin's or a key's has its entry in the same transaction: the one place that refuses them all.
  defp not_moving(%{id: id}, actor) when not is_tuple(actor) do
    # Locked: a pause waits for the changes that are being written.
    paused = from t in Tenant, where: t.id == ^id, select: t.moving_at, lock: "FOR SHARE"
    if QPBX.Repo.in_transaction?() and QPBX.Repo.one(paused), do: QPBX.Repo.rollback(:moving)
  end

  defp not_moving(_tenant, _system), do: :ok

  defp actor_label(%{name: name, email: email}) when is_binary(name),
    do: label("#{name} (#{email})")

  # A company's log names the reseller behind its key.
  defp actor_label(%ApiKey{name: name, reseller: %Reseller{name: r}}), do: label("#{name} (#{r})")
  defp actor_label(%ApiKey{name: name}), do: label(name)
  defp actor_label(_), do: nil

  # A record's own name: an extension's number and name, else the first naming field it has.
  @doc false
  def target_label(nil), do: nil

  def target_label(%{number: n, name: name}) when is_binary(n) and is_binary(name),
    do: label("#{n} #{name}")

  def target_label(target) do
    ~w(email name number cidr prefix pattern url label username)a
    |> Enum.find_value(&(Map.get(target, &1) |> nonblank()))
    |> label()
  end

  defp tenant(%Tenant{} = t, _), do: t
  defp tenant(_, nil), do: nil
  defp tenant(_, id), do: QPBX.Repo.get(Tenant, id)

  defp reseller_of(%Reseller{id: id}), do: id
  defp reseller_of(%Tenant{reseller_id: id}), do: id
  defp reseller_of(%ResellerAdmin{reseller_id: id}), do: id
  defp reseller_of(%Did{reseller_id: id}), do: id
  defp reseller_of(%ApiKey{reseller_id: id}), do: id
  defp reseller_of(_), do: nil

  defp nonblank(v) when is_binary(v) and v != "", do: v
  defp nonblank(_), do: nil

  defp label(nil), do: nil
  defp label(text), do: String.slice(text, 0, 200)

  defp actor_ref(%PlatformAdmin{id: id}), do: {"platform_admin", id}
  defp actor_ref(%ResellerAdmin{id: id}), do: {"reseller_admin", id}
  defp actor_ref(%User{id: id}), do: {"user", id}
  defp actor_ref(%ApiKey{id: id}), do: {"api_key", id}
  defp actor_ref({:system, name}), do: {"system:" <> name, nil}

  defp tenant_of(%Tenant{id: id}), do: id
  defp tenant_of(%{tenant_id: id}), do: id
  defp tenant_of(_), do: nil

  defp clean(%Ecto.Changeset{changes: changes}), do: clean(changes)

  defp clean(changes) when is_map(changes) do
    changes
    |> Map.drop(@secret_fields)
    |> Map.new(fn {k, v} -> {k, json_safe(v)} end)
  end

  defp json_safe(%Ecto.Changeset{} = cs), do: clean(cs)
  defp json_safe(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp json_safe(v) when is_map(v) and not is_struct(v), do: v
  defp json_safe(v) when is_list(v), do: Enum.map(v, &json_safe/1)

  defp json_safe(v) when is_binary(v) or is_number(v) or is_boolean(v) or is_nil(v) or is_atom(v),
    do: v

  defp json_safe(v), do: inspect(v)
end
