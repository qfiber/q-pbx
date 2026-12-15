defmodule QPBX.Core.VoiceAgents do
  @moduledoc """
  A tenant's AI voice agents (`QPBX.Core.VoiceAgent`, #68). Changes announce `ConfigChanged` (kind
  `voice_agents`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Scope, VoiceAgent}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from a in VoiceAgent, where: a.tenant_id == ^tid, order_by: a.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(VoiceAgent, id: id, tenant_id: tid) end)

  def change(%VoiceAgent{} = a \\ %VoiceAgent{}, attrs \\ %{}),
    do: VoiceAgent.changeset(a, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      %VoiceAgent{tenant_id: tid}
      |> VoiceAgent.changeset(attrs)
      |> Changes.insert(actor, "voice_agent.create")
    end)
    |> Changes.announce(tid, "voice_agents")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %VoiceAgent{tenant_id: tid} = a,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      a |> VoiceAgent.changeset(attrs) |> Changes.update(actor, "voice_agent.update")
    end)
    |> Changes.announce(tid, "voice_agents")
  end

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %VoiceAgent{tenant_id: tid} = a,
        actor
      ) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(a), actor, "voice_agent.delete", %{name: a.name})
    end)
    |> Changes.announce(tid, "voice_agents")
  end
end
