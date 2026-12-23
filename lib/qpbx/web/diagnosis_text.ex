defmodule QPBX.Web.DiagnosisText do
  @moduledoc """
  The words for `QPBX.Telephony.Diagnosis`: each hint key and each registration result as a
  sentence in the user's language, saying what happened and what to do. `product`: the name the
  reader knows us by (`QPBX.Core.brand/1`).
  """
  use QPBX.Web, :html

  attr :hints, :list, required: true
  attr :product, :string, required: true

  def hints(assigns) do
    ~H"""
    <section
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 space-y-2"
      id="hints"
    >
      <h2 class="font-semibold">{gettext("What happened")}</h2>
      <p :if={@hints == []} class="text-sm text-success flex items-center gap-2">
        <.icon name="hero-check-circle" class="size-5" /> {gettext(
          "Nothing unusual was found in this call."
        )}
      </p>
      <ul class="space-y-2">
        <li
          :for={h <- @hints}
          class={["rounded-[10px] p-3 text-sm flex gap-2 items-start", box(h.level)]}
          id={"hint-#{h.key}"}
        >
          <.icon name={level_icon(h.level)} class="size-5 shrink-0" />
          <p dir="auto">{text(h, @product)}</p>
        </li>
      </ul>
    </section>
    """
  end

  defp box(:problem), do: "bg-error/10 text-error"
  defp box(:warning), do: "bg-warm-pale text-warm-ink"
  defp box(:info), do: "bg-base-200 text-base-content"

  defp level_icon(:problem), do: "hero-exclamation-circle"
  defp level_icon(:warning), do: "hero-exclamation-triangle"
  defp level_icon(:info), do: "hero-information-circle"

  @doc "Who a hint is about, as a name that can start a sentence."
  def party({:phone, who}) when is_binary(who),
    do: capital(gettext("phone %{who}", who: iso(who)))

  def party({:carrier, name}) when is_binary(name),
    do: capital(gettext("the carrier %{name}", name: iso(name)))

  def party({:carrier, _}), do: capital(gettext("the carrier"))
  def party(_), do: capital(gettext("the other side"))

  defp capital(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capital(s), do: s

  # Numbers and names keep their order inside an Arabic sentence.
  defp iso(s), do: "\u2068" <> to_string(s) <> "\u2069"

  @doc "A hint as a sentence."
  def text(%{key: key, party: p, args: a}, product) do
    party = party(p)
    sentence(key, party, Map.put(a, :product, product)) <> recovered(a)
  end

  defp recovered(%{recovered: true}),
    do: " " <> gettext("The call then went out through the next trunk.")

  defp recovered(_), do: ""

  defp sentence(:one_way, party, a) do
    gettext(
      "No audio reached %{product} from %{party}. Its router or firewall blocks the audio it sends: turn off SIP ALG on that router, and allow UDP from %{product}'s media ports.",
      party: party,
      product: a.product
    ) <>
      if a[:private],
        do:
          " " <>
            gettext("It announced the private address %{address}: it is behind NAT.",
              address: iso(a.announced)
            ),
        else: ""
  end

  defp sentence(:no_audio, party, _),
    do:
      gettext(
        "No audio either way with %{party}, though the call was answered. A firewall between them blocks the audio, or the two sides found no common codec.",
        party: party
      )

  defp sentence(:nat_corrected, party, a),
    do:
      gettext(
        "%{party} is behind NAT: it announced %{announced}, its audio came from %{actual}. %{product} followed the audio; nothing to do.",
        party: party,
        product: a.product,
        announced: iso(a.announced),
        actual: iso(a.actual)
      )

  defp sentence(:poor_audio, party, a),
    do:
      gettext(
        "Audio from %{party} was poor (%{loss}% lost, MOS %{mos}). Usually a busy or unstable network on that side: Wi-Fi or a full upload are common causes.",
        party: party,
        loss: a[:loss] || 0,
        mos: a[:mos] || "—"
      )

  defp sentence(:no_ack, party, _),
    do:
      gettext(
        "%{party} never confirmed the answer (no ACK), so the call ended about 32 seconds after it was answered. This is nearly always NAT or a router's SIP ALG changing the messages: turn SIP ALG off, or have the phone use TCP or TLS.",
        party: party
      )

  defp sentence(:media_timeout, party, a),
    do:
      gettext(
        "Audio from %{party} stopped for too long, so %{product} ended the call: the network on that side dropped, or a NAT closed the audio path.",
        party: party,
        product: a.product
      )

  defp sentence(:refused_forbidden, party, _),
    do:
      gettext(
        "%{party} refused the call (403 Forbidden). For a carrier: check the number sent as caller ID and the trunk's account.",
        party: party
      )

  defp sentence(:refused_not_found, party, _),
    do: gettext("%{party} says the number does not exist (404).", party: party)

  defp sentence(:refused_timeout, party, _),
    do: gettext("%{party} did not reach the number in time (408).", party: party)

  defp sentence(:refused_unavailable, party, _),
    do:
      gettext(
        "%{party} says the number cannot be reached now (480): switched off or out of reach.",
        party: party
      )

  defp sentence(:refused_incomplete, party, _),
    do: gettext("%{party} says the number is incomplete (484): digits are missing.", party: party)

  defp sentence(:refused_busy, party, _), do: gettext("%{party} was busy (486).", party: party)

  defp sentence(:refused_codec, party, a),
    do:
      gettext(
        "%{party} accepts none of %{product}'s audio codecs (488): enable G.711 (PCMA or PCMU) on that side.",
        party: party,
        product: a.product
      )

  defp sentence(:refused_declined, party, _),
    do: gettext("%{party} declined the call (603).", party: party)

  defp sentence(:refused_auth, party, a),
    do:
      gettext(
        "%{party} asked %{product} to log in (%{status}): the trunk's user name or password is wrong, or the carrier expects calls from a known IP address instead.",
        party: party,
        product: a.product,
        status: a[:status]
      )

  defp sentence(:refused_server, party, a),
    do:
      gettext("%{party} could not take the call (%{reason}): a fault or overload on that side.",
        party: party,
        reason: a[:reason]
      )

  defp sentence(:refused_other, party, a),
    do: gettext("%{party} refused the call: %{reason}.", party: party, reason: a[:reason])

  defp sentence(:phone_no_response, party, a),
    do:
      gettext(
        "%{party} never answered at the address it registered from (%{address}): it is off or lost its network, or your office's internet address changed. Then it stays unreachable until it registers again: restart it.",
        party: party,
        address: a.address || "?"
      )

  defp sentence(:no_response, party, a),
    do:
      gettext(
        "%{party} never answered %{product} at all: it is offline, its address is wrong, or a firewall drops %{product}'s messages.",
        party: party,
        product: a.product
      )

  defp sentence(:no_password, party, a),
    do:
      gettext(
        "%{party} did not send its password when %{product} asked for it: check the account on the device.",
        party: party,
        product: a.product
      )

  defp sentence(:wrong_password, party, _),
    do:
      gettext(
        "%{party} sent a wrong password: check the SIP password on the device (Extensions, New password).",
        party: party
      )

  defp sentence(:dial_rule, _party, a),
    do: gettext("The call was blocked by the dial rule %{rule}.", rule: iso(a.rule))

  defp sentence(key, party, _), do: "#{party}: #{key}"

  ## Registrations

  @doc "A registration attempt's result as a short phrase."
  def result(:registered), do: gettext("Registered")
  def result(:unregistered), do: gettext("Signed off")
  def result(:wrong_password), do: gettext("Wrong password")
  def result(:unknown_device), do: gettext("Unknown device login")
  def result(:forbidden), do: gettext("Refused (403)")
  def result(:rate_limited), do: gettext("Too many attempts (rate limited)")
  def result(:no_answer), do: gettext("No answer")

  def result({:refused, code, reason}),
    do: gettext("Refused: %{code} %{reason}", code: code, reason: reason)

  @doc "What to do about a failed registration (nil when it worked); `banned`: its address is."
  def advice(:wrong_password, _banned, _product),
    do:
      gettext(
        "The device sends a wrong password. Enter the current one, or make a new one on the extension's page (New password)."
      )

  def advice(:unknown_device, _, _),
    do:
      gettext(
        "The device logs in with a user name this organization does not have: check the account on the device."
      )

  def advice(:forbidden, _, product),
    do:
      gettext("%{product} refused it: the device's domain or user does not match its login.",
        product: product
      )

  def advice(:rate_limited, _, _),
    do:
      gettext(
        "The device tried too often in a short time: it is probably retrying a wrong password."
      )

  def advice(:no_answer, true, product),
    do:
      gettext(
        "%{product} did not answer because this address is banned after failed logins or a flood. Lift the ban under Protection once the device is fixed.",
        product: product
      )

  def advice(:no_answer, false, product),
    do:
      gettext(
        "%{product} did not answer: the address may be blocked by the firewall, or the request did not come through.",
        product: product
      )

  def advice(_, _, _), do: nil

  @doc "A device's state as a sentence."
  def state(%{state: :registered, until: until}, tz, _),
    do: gettext("Registered until %{time}.", time: local_time(until, tz, :seconds))

  def state(%{state: :expired, since: since}, tz, product),
    do:
      gettext(
        "Not registered since %{time}: the device stopped answering %{product}'s keep-alives or stopped renewing. It is off, lost its network, or your office's internet address changed (it registers again on its own, at the latest when its registration interval comes round; restarting it is faster).",
        time: local_time(since, tz, :seconds),
        product: product
      )

  def state(%{state: :not_answering}, _tz, product),
    do:
      gettext(
        "Not reachable: it registered, but stopped answering %{product}'s keep-alives, so %{product} dropped it. It is off, lost its network, or your office's internet address changed: restart it.",
        product: product
      )

  def state(%{state: :failing, result: r}, _tz, _),
    do: gettext("Not registered: the last attempt failed (%{result}).", result: result(r))

  def state(%{state: :unregistered}, _tz, _), do: gettext("The device signed off.")

  def state(_, _, _), do: gettext("No registration attempts kept.")
end
