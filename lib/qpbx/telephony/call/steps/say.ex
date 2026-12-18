defmodule QPBX.Telephony.Call.Steps.Say do
  @moduledoc """
  What the caller hears, for `QPBX.Telephony.Call.Steps`: a prompt before a refusal or after a
  feature code, a flow's applications in the company's language, the ring tone and hold music.
  """
  require Logger

  alias QPBX.Telephony.{Answer, Cache, Prompts, Voice}
  alias QPBX.Telephony.Call.Trail
  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Limits, only: [safe_tenant: 1]

  @doc "What an answered call hears while the next phone rings: its company's ring tone."
  def ring_tone(%{tenant_id: tid}) do
    tenant = Cache.tenant(tid)
    QPBX.Core.ring_tone((tenant && tenant.rule) || Cache.platform().default_rule)
  end

  # A message as early media (not answered: no call record as answered, no charge to an outside
  # caller), then the call is refused with `cause`.
  @doc "A message as early media, then the call refused with `cause`."
  def say_unanswered(prompt, cause, s, rule \\ nil) do
    # sleep and playback are paced by the caller's audio: a phone that sends none would hold
    # the call; it ends after 20 seconds whatever happens.
    # The caller gets this cause, not the failed dial's SIP code (a phone's dead connection
    # would reach it as 477 "send failed").
    for {app, arg} <- [
          {"set", "sip_ignore_remote_cause=true"},
          {"sched_hangup", "+20 #{cause}"},
          {"pre_answer", ""},
          {"sleep", "500"},
          {"playback", Voice.prompt(prompt, language(s))},
          {"hangup", cause}
        ],
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    Trail.add(%{s | action: nil}, %{type: "refused", cause: cause, name: rule})
  end

  @doc "Answers, says one prompt (a feature code's result) and hangs up."
  def say(prompt, s) do
    apps =
      [{"sched_hangup", "+20 NORMAL_CLEARING"}] ++
        Answer.apps() ++
        [{"playback", Voice.prompt(prompt, language(s))}, {"hangup", "NORMAL_CLEARING"}]

    for {app, arg} <- apps,
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    %{s | action: nil}
  end

  defp language(s), do: s.tenant_id |> safe_tenant() |> Voice.language()

  @doc """
  Sends the flow's applications in order, in the company's language (`QPBX.Telephony.Voice`); the last one's completion is the next step. Each with
  the event lock: without it FreeSWITCH starts the next one inside the running one (the greeting,
  the tone and the recording all at once, the greeting never heard).
  """
  def flow([], s), do: s

  def flow(apps, s) do
    uuid = s.call.uuid

    id =
      apps
      |> Voice.apps(language(s))
      |> Enum.reduce(nil, fn {app, arg}, _ ->
        id = Ecto.UUID.generate()
        Connection.execute(uuid, app, arg, id, lock: true)
        id
      end)

    %{s | pending: id}
  end

  @doc "Callers on hold hear the tenant's hold music (both legs: either side may hold)."
  def hold_music(%{hold: nil, tenant_id: tid} = s) when is_binary(tid) do
    case Prompts.hold_file(tid) do
      nil ->
        %{s | hold: false}

      path ->
        Connection.execute(s.call.uuid, "export", "hold_music=#{path}", Ecto.UUID.generate())
        %{s | hold: path}
    end
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: hold music lookup failed: #{Exception.message(e)}")
      %{s | hold: false}
  end

  def hold_music(s), do: s

  @doc """
  Callers on hold hear prompt `id` of the tenant (a number's or a queue's music), over whatever
  was chosen before; a removed one leaves the company's.
  """
  def hold_music(s, nil), do: hold_music(s)

  def hold_music(%{tenant_id: tid} = s, id) do
    case Prompts.play_file(tid, id) do
      nil ->
        hold_music(s)

      path ->
        Connection.execute(s.call.uuid, "export", "hold_music=#{path}", Ecto.UUID.generate())
        %{s | hold: path}
    end
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: hold music lookup failed: #{Exception.message(e)}")
      hold_music(s)
  end
end
