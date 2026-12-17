defmodule QPBX.Telephony.EmergencyCallbacks do
  @moduledoc """
  Call-backs after an emergency call (#57): for an hour (the
  company's `emergency_callback_minutes`), a call from outside to the company's
  number that the emergency call showed rings the extension that made it, ahead of the number's
  menus and the extension's do not disturb and forwarding (`Router.Carrier`). One per number:
  a later emergency call through the same number takes it over.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Repo
  alias QPBX.Telephony.Cache

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "emergency_callbacks" do
    field :tenant_id, :binary_id
    field :extension_id, :binary_id
    field :number, :string
    field :until, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @doc "Notes an emergency call from `extension_id` that showed `number`."
  def note(tenant_id, number, extension_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    until = DateTime.add(now, Cache.settings(tenant_id).emergency_callback_minutes, :minute)

    Repo.insert!(
      %__MODULE__{
        tenant_id: tenant_id,
        number: number,
        extension_id: extension_id,
        until: until
      },
      on_conflict: [
        set: [extension_id: extension_id, until: until, updated_at: now]
      ],
      conflict_target: [:tenant_id, :number]
    )

    :ok
  end

  @doc "The extension a call to the company's `number` should ring first now, or nil."
  def extension_for(tenant_id, number) when is_binary(number) do
    now = DateTime.utc_now()

    Repo.one(
      from c in __MODULE__,
        where: c.tenant_id == ^tenant_id and c.number == ^number and c.until > ^now,
        select: c.extension_id
    )
  end

  def extension_for(_tenant_id, _number), do: nil
end
