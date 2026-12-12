defmodule QPBX.Migration.FreePBX.Import.Extensions do
  @moduledoc """
  Import steps (`QPBX.Migration.FreePBX.Import`): the recordings IVRs announce (prompts, by
  name), and extensions, each with one device whose login is the extension number and whose
  password is FreePBX's secret (a new one when it is not usable, in the notes), its mailbox
  (FreePBX's PIN unless the mailbox refuses it as weak: then a new one, in the notes) and
  greetings.
  """
  import QPBX.Migration.FreePBX.Import,
    only: [
      create: 5,
      create: 6,
      exists: 5,
      put_id: 4,
      item: 5,
      status: 1,
      e164: 3,
      numbers: 3,
      errors: 1
    ]

  alias QPBX.{Core, Telephony}

  ## Prompts

  def prompts(st) do
    existing = Map.new(Telephony.list_prompts(st.scope), &{&1.name, &1.id})

    (Enum.map(st.model.ivrs, & &1.announcement) ++
       Enum.map(Map.get(st.model, :announcements, []), & &1.recording))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.reduce(st, &prompt(&2, &1, st.model.recordings[&1], existing))
  end

  defp prompt(st, rid, nil, _existing),
    do: item(st, :prompt, "recording #{rid}", :skipped, ["not in the backup"])

  defp prompt(st, _rid, %{name: name, audio: nil}, _existing),
    do: item(st, :prompt, name, :skipped, ["its audio file is not in the backup"])

  defp prompt(st, rid, %{name: name, audio: audio}, existing) do
    name = String.slice(name, 0, 80)

    case existing[name] do
      nil ->
        create(st, :prompt, rid, name, fn ->
          Telephony.upload_prompt(st.scope, name, audio, st.actor)
        end)

      id ->
        exists(st, :prompt, rid, id, name)
    end
  end

  ## Hold music

  # FreePBX plays a music class per number (incoming route) and ring group ("ringing"); Q-PBX
  # has one hold music per company: the first track of the class its numbers and groups use
  # most ("default" when none names one), unless one is set already.
  def hold_music(st) do
    playing =
      Enum.map(st.model.dids, &Map.get(&1, :music)) ++
        Enum.map(st.model.ring_groups, & &1.ringing)

    playing = Enum.reject(playing, &(&1 in [nil, "", "Ring", "none"]))

    class =
      case Enum.frequencies(playing) |> Enum.max_by(&elem(&1, 1), fn -> nil end) do
        {c, _} -> c
        nil -> "default"
      end

    case {st.model.music[class], Enum.find(Telephony.list_prompts(st.scope), & &1.hold_music)} do
      {nil, _} when playing == [] ->
        st

      {nil, _} ->
        item(st, :prompt, "hold music (#{class})", :skipped, ["its music is not in the backup"])

      {_, %{} = held} ->
        exists(st, :prompt, {:music, class}, held.id, "hold music: #{held.name}")

      {tracks, nil} ->
        set_hold_music(st, class, tracks)
    end
  end

  defp set_hold_music(st, class, [{track, wav} | more]) do
    name = String.slice(track, 0, 50) <> " (hold music from FreePBX)"
    notes = if more == [], do: [], else: ["#{length(more)} more tracks in #{class}: one plays"]

    upload = fn ->
      with {:ok, p} <- Telephony.upload_prompt(st.scope, name, wav, st.actor),
           :ok <- Telephony.set_hold_music(st.scope, p.id, st.actor),
           do: {:ok, p}
    end

    create(st, :prompt, {:music, class}, name, upload, notes)
  end

  ## Extensions

  def extensions(st) do
    existing = Map.new(Core.list_extensions(st.scope), &{&1.number, &1})

    Enum.reduce(st.model.extensions, st, fn e, st ->
      case existing[e.number] do
        %{} = ext -> exists(st, :extension, e.number, ext.id, label(e))
        nil -> extension(st, e)
      end
    end)
  end

  defp label(e), do: "#{e.number} #{e.name}"

  defp extension(%{apply: false} = st, e) do
    {_attrs, notes} = attrs(e, st.rule)
    notes = notes ++ secret_note(e.secret)

    st
    |> put_id(:extension, e.number, :planned)
    |> item(:extension, label(e), status(notes), notes ++ mailbox_plan(st, e))
  end

  defp extension(st, e) do
    {attrs, notes} = attrs(e, st.rule)

    case Core.create_extension(st.scope, attrs, st.actor) do
      {:ok, ext} ->
        notes = notes ++ secret_note(e.secret) ++ device(st, ext, e) ++ mailbox(st, ext, e)

        st
        |> put_id(:extension, e.number, ext.id)
        |> item(:extension, label(e), status(notes), notes)

      {:error, cs} ->
        item(st, :extension, label(e), :skipped, [errors(cs)])
    end
  end

  defp attrs(e, rule) do
    {cid, n1} = e164(e.outbound_cid, rule, "outbound caller ID")
    {follow, n2} = numbers(e.follow_me, rule, "follow-me number")

    attrs = %{
      number: e.number,
      name: String.slice(e.name, 0, 100),
      external_caller_id: cid,
      call_waiting: e.call_waiting,
      follow_me_numbers: follow,
      follow_me_enabled: false
    }

    attrs =
      if e.ring_seconds in 5..120,
        do: Map.put(attrs, :no_answer_seconds, e.ring_seconds),
        else: attrs

    fm = if follow != [], do: ["follow-me numbers copied, switched off: check them"], else: []
    {attrs, n1 ++ n2 ++ fm}
  end

  defp secret_note(nil), do: ["no SIP secret in the backup: the phone gets a new password"]

  defp secret_note(s) do
    if usable_secret?(s),
      do: [],
      else: ["its SIP secret is too short or unusual: the phone gets a new password"]
  end

  # As Core takes a password brought along.
  defp usable_secret?(s), do: String.match?(s, ~r/\A[\x21-\x7e]{8,128}\z/)

  defp device(st, ext, e) do
    attrs = %{label: "", kind: "desk_phone", password: e.secret}

    case Core.add_device(st.scope, ext, attrs, st.actor) do
      {:ok, _device, password} when password == e.secret -> []
      {:ok, _device, password} -> ["new SIP password for login #{e.number}: #{password}"]
      {:error, _} -> ["the device could not be added"]
    end
  end

  ## Mailboxes and greetings

  defp mailbox_plan(st, e) do
    case e.voicemail && st.model.mailboxes[e.number] do
      %{} -> ["voicemail"] ++ greetings_plan(st, e)
      _ -> []
    end
  end

  defp greetings_plan(st, e) do
    kinds = for {{box, kind}, _} <- st.model.greetings, box == e.number, do: kind
    if kinds == [], do: [], else: ["greetings: " <> Enum.join(Enum.sort(kinds), ", ")]
  end

  defp mailbox(st, ext, e) do
    case e.voicemail && st.model.mailboxes[e.number] do
      %{} = m ->
        attrs = %{pin: m.pin, email: m.email, attach_audio: m.attach, enabled: true}

        case save_mailbox(st, ext, attrs) do
          {:ok, pin_note} -> ["voicemail"] ++ pin_note ++ greetings(st, ext, e)
          {:error, cs} -> ["voicemail not created: " <> errors(cs)]
        end

      _ ->
        []
    end
  end

  # FreePBX's PIN when the mailbox takes it; one it refuses (too weak) is replaced.
  defp save_mailbox(st, ext, attrs) do
    case Telephony.save_mailbox(st.scope, ext.id, attrs, st.actor) do
      {:ok, _} ->
        {:ok, []}

      {:error, %Ecto.Changeset{errors: errors} = cs} ->
        if errors[:pin], do: new_pin(st, ext, attrs), else: {:error, cs}
    end
  end

  defp new_pin(st, ext, attrs) do
    pin = Integer.to_string(100_000 + :rand.uniform(899_999))

    with {:ok, _} <- Telephony.save_mailbox(st.scope, ext.id, %{attrs | pin: pin}, st.actor),
         do: {:ok, ["voicemail PIN was refused (too weak); new PIN: #{pin}"]}
  end

  defp greetings(st, ext, e) do
    for {{box, kind}, wav} <- st.model.greetings, box == e.number do
      case Telephony.put_greeting(st.scope, ext.id, kind, wav, st.actor) do
        {:ok, _} -> "greeting #{kind}"
        _ -> "greeting #{kind} not taken (not a usable WAV)"
      end
    end
  end
end
