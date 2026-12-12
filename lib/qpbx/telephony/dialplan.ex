defmodule QPBX.Telephony.Dialplan do
  @moduledoc """
  The answer to FreeSWITCH's dialplan request (`mod_xml_curl`): mark the call as ours and
  park it, so its call process takes over. A failed or finished bridge must hand control back
  (FreeSWITCH would otherwise hang up the caller after a failed bridge, so no failover could
  follow): `continue_on_fail=true`, `hangup_after_bridge=false`. A park timeout ends the call with a temporary
  failure (a carrier then fails over) if no call process picks it up.
  """
  alias QPBX.Telephony.Listen

  @park_timeout 30

  @echo "qpbx-echo"
  @room_flags %{
    "moderator" => "+flags{moderator}",
    "wait" => "+flags{wait-mod}",
    "participant" => ""
  }

  @doc "The loopback destination of the echo test, its voice in `language`."
  def echo_destination(language), do: "#{@echo}-#{language}"

  @doc """
  The dialplan for a request. Our own loopback channel to the echo destination gets the echo
  test (a phone dialling that name arrives through sofia and is parked like any call); every
  other call is parked under call control.
  """
  def xml(%{
        "Caller-Destination-Number" => @echo <> "-" <> language,
        "Channel-Name" => "loopback/" <> _
      }),
      do: echo_xml(language)

  # A caller of a conference room whose call runs on another media server, bridged here where
  # the room is (QPBX.Telephony.Rooms): joined at once, its call process stays on the first.
  # Kamailio strips X-QPBX-* from everything outside, and FreeSWITCH takes SIP only from the
  # cell's edges and media servers.
  def xml(%{"variable_sip_h_X-QPBX-Conference" => value}) do
    with [id, role] <- String.split(value, ";"),
         {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, flags} <- Map.fetch(@room_flags, role) do
      room_xml(id, flags)
    else
      _ -> park_xml()
    end
  end

  # A supervisor's call on another media server listening to a call here (QPBX.Telephony.Listen);
  # the same protection as a room's leg, and like it no record of its own (`qpbx_room_leg`).
  def xml(%{"variable_sip_h_X-QPBX-Eavesdrop" => value}) do
    with [uuid, mode] <- String.split(value, ";"),
         {:ok, uuid} <- Ecto.UUID.cast(uuid),
         true <- mode in Listen.modes() do
      document(
        ~s(<action application="set" data="qpbx_room_leg=true"/>\n) <>
          Enum.map_join(Listen.dialplan_apps(uuid, mode), "\n", fn {app, arg} ->
            ~s(<action application="#{app}" data="#{arg}"/>)
          end)
      )
    else
      _ -> park_xml()
    end
  end

  def xml(_params), do: park_xml()

  # shortcut: the English profile; it counts only if this leg starts the room, when the caller
  # who made the server the room's has just left it.
  defp room_xml(id, flags) do
    document("""
    <action application="set" data="qpbx_room_leg=true"/>
    <action application="answer"/>
    <action application="conference" data="#{QPBX.Telephony.ConferenceFlow.name(%{id: id})}@qpbx#{flags}"/>
    <action application="hangup" data="NORMAL_CLEARING"/>
    """)
  end

  # As other PBXs do: a voice says what the test is, one beep, then the echo. The first second
  # waits for the phone's audio path, which would otherwise swallow the first word.
  defp echo_xml(language) do
    document("""
    <action application="answer"/>
    <action application="sleep" data="1000"/>
    <action application="playback" data="#{QPBX.Telephony.Voice.prompt("ivr/ivr-echo_your_audio_back.wav", language)}"/>
    <action application="playback" data="tone_stream://%(500,0,1000)"/>
    <action application="echo"/>
    """)
  end

  defp park_xml do
    document("""
    <action application="set" data="qpbx_call=true"/>
    <action application="set" data="continue_on_fail=true"/>
    <action application="set" data="hangup_after_bridge=false"/>
    <action application="sched_hangup" data="+#{@park_timeout} NORMAL_TEMPORARY_FAILURE"/>
    <action application="park"/>
    """)
  end

  defp document(actions) do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="no"?>
    <document type="freeswitch/xml">
      <section name="dialplan">
        <context name="public">
          <extension name="qpbx">
            <condition field="destination_number" expression="^.*$">
    #{actions}        </condition>
          </extension>
        </context>
      </section>
    </document>
    """
  end
end
