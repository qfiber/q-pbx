defmodule QPBX.Core.MobilePush do
  @moduledoc """
  A tenant's mobile wake-up settings (`QPBX.Core.PushSettings`): read in its scope (defaults when
  none are saved), read without a scope for call control and jobs, and saved (audited without
  the token; a new token is bound to the gateway's host now; announced as `push_settings`).
  """
  alias QPBX.Core.{Changes, PlatformSettings, PushSettings, Scope}
  alias QPBX.Repo

  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> Repo.get(PushSettings, tid) end) || %PushSettings{tenant_id: tid}

  def of(tid), do: Repo.get(PushSettings, tid) || %PushSettings{tenant_id: tid}

  def change(%PushSettings{} = s, attrs \\ %{}),
    do:
      PushSettings.changeset(s, attrs, PlatformSettings.push_host(QPBX.Core.platform_settings()))

  def put(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    cs = change(get(scope), attrs)

    scope
    |> Scope.run(fn ->
      if cs.data.inserted_at,
        do: Changes.update(cs, actor, "push_settings.update"),
        else: Changes.insert(cs, actor, "push_settings.update")
    end)
    |> Changes.announce(tid, "push_settings")
  end
end
