defmodule QPBX.Migration.Import.Extensions do
  @moduledoc """
  Import steps (`QPBX.Migration.Import`): the recordings IVRs announce (prompts, by
  name), and extensions, each with one device whose login is the extension number and whose
  password is FreePBX's secret (a new one when it is not usable, in the notes), its mailbox
  (FreePBX's PIN unless the mailbox refuses it as weak: then a new one, in the notes) and
  greetings.
  """
  import QPBX.Migration.Import,
    only: [
      create: 5,
      create: 6,
      exists: 5,
      put_id: 4,
      item: 5,
      status: 1,
      e164: 3,
      numbers: 3,
      num: 2,
      renumbered: 3,
      errors: 1
    ]

  alias QPBX.{Core, Telephony}
  alias QPBX.Migration.Stop

  ## Prompts

  def prompts(st) do
    existing = Map.new(Telephony.list_prompts(st.scope), &{&1.name, &1.id})

    (Enum.map(st.model.ivrs, & &1.announcement) ++
       Enum.map(Map.get(st.model, :announcements, []), & &1.recording) ++
       Map.get(st.model, :keep_recordings, []))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.reduce(st, &prompt(&2, &1, st.model.recordings[&1], existing))
  end

  defp prompt(st, rid, nil, _existing),
    do: item(st, :prompt, "recording #{rid}", :skipped, ["not in the backup"])

  defp prompt(st, _rid, %{name: name, audio: nil}, _existing),
    do:
      item(st, :prompt, name, :skipped, [
        "its audio file is not in the backup, or is larger than a prompt may be"
      ])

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

    st = Map.put(st, :hold_class, class)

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

  @doc false
  # Classes a number or a queue plays other than the company's: each its own prompt (its first
  # track), which that number or queue then plays.
  def music_classes(st) do
    existing = Map.new(Telephony.list_prompts(st.scope), &{&1.name, &1.id})

    (Enum.map(st.model.dids, &Map.get(&1, :music)) ++
       Enum.map(st.model.queues, & &1.music) ++
       Map.get(st.model, :music_keep, []))
    |> Enum.reject(&(&1 in [nil, "", "none", "inherit", st.hold_class]))
    |> Enum.uniq()
    |> Enum.reduce(st, &class_prompt(&2, &1, existing))
  end

  defp class_prompt(st, class, existing) do
    case st.model.music[class] do
      nil ->
        item(st, :prompt, "hold music (#{class})", :skipped, ["its music is not in the backup"])

      [{track, wav} | more] ->
        name = String.slice(track, 0, 50) <> " (#{class} hold music from #{st.source})"

        notes =
          if more == [], do: [], else: ["#{length(more)} more tracks in #{class}: one plays"]

        upload = fn -> Telephony.upload_prompt(st.scope, name, wav, st.actor) end

        case existing[name] do
          nil -> create(st, :prompt, {:music, class}, name, upload, notes)
          id -> exists(st, :prompt, {:music, class}, id, name)
        end
    end
  end

  defp set_hold_music(st, class, [{track, wav} | more]) do
    name = String.slice(track, 0, 50) <> " (hold music from #{st.source})"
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
    st = Map.put(st, :numbers, MapSet.new(st.model.extensions, & &1.number))

    Enum.reduce(st.model.extensions, st, fn e, st ->
      case existing[num(st, e.number)] do
        %{} = ext -> exists(st, :extension, e.number, ext.id, label(e))
        nil -> extension(st, e)
      end
    end)
  end

  defp label(e), do: "#{e.number} #{e.name}"

  defp extension(%{apply: false} = st, e) do
    {_attrs, notes} = attrs(e, st)
    notes = notes ++ secret_note(e.secret) ++ phone_notes(e)

    st
    |> put_id(:extension, e.number, :planned)
    |> item(:extension, label(e), status(notes), notes ++ mailbox_plan(st, e))
  end

  defp extension(st, e) do
    {attrs, notes} = attrs(e, st)

    case Core.create_extension(st.scope, attrs, st.actor) do
      {:ok, ext} ->
        notes =
          notes ++
            secret_note(e.secret) ++ phone_notes(e) ++ device(st, ext, e) ++ mailbox(st, ext, e)

        st
        |> put_id(:extension, e.number, ext.id)
        |> item(:extension, label(e), status(notes), notes)

      {:error, cs} ->
        item(st, :extension, label(e), :skipped, [errors(cs)])
    end
  end

  defp attrs(e, st) do
    {cid, n1} = e164(e.outbound_cid, st.rule, "outbound caller ID")
    {follow, n2} = numbers(e.follow_me, st.rule, "follow-me number")
    forward = Map.get(e, :forward, %{})
    {always, n3} = forward_target(forward[:always], st, "call forward")
    {busy, n4} = forward_target(forward[:busy], st, "call forward when busy")
    {no_answer, n5} = forward_target(forward[:no_answer], st, "call forward when unavailable")

    attrs = %{
      number: num(st, e.number),
      name: String.slice(e.name, 0, 100),
      external_caller_id: cid,
      call_waiting: e.call_waiting,
      follow_me_numbers: follow,
      follow_me_enabled: follow != [] and Map.get(e, :follow_me_on, false),
      dnd: Map.get(e, :dnd, false),
      forward_always: always,
      forward_busy: busy,
      forward_no_answer: no_answer
    }

    attrs =
      if e.ring_seconds in 5..120,
        do: Map.put(attrs, :no_answer_seconds, e.ring_seconds),
        else: attrs

    fm =
      if follow != [] and not attrs.follow_me_enabled,
        do: ["follow-me numbers copied, switched off: check them"],
        else: []

    moved = renumbered(st, e.number, ", and so is its phone's SIP login")
    {attrs, moved ++ n1 ++ n2 ++ fm ++ n3 ++ n4 ++ n5 ++ Map.get(e, :notes, [])}
  end

  # An extension of the backup as it is, else an outside number in E.164.
  defp forward_target(nil, _st, _what), do: {nil, []}

  defp forward_target(n, st, what) do
    if MapSet.member?(st.numbers, n), do: {num(st, n), []}, else: e164(n, st.rule, what)
  end

  defp secret_note(nil), do: ["no SIP secret in the backup: the phone gets a new password"]

  defp secret_note(s) do
    if usable_secret?(s),
      do: [],
      else: ["its SIP secret is too short or unusual: the phone gets a new password"]
  end

  # As Core takes a password brought along.
  defp usable_secret?(s), do: String.match?(s, ~r/\A[\x21-\x7e]{8,128}\z/)

  # A device for each phone the backup provisioned (its MAC, model and busy-lamp keys), else one
  # device; each keeps the backup's SIP password. The first keeps the extension's number as its
  # login; the others get a label (`phone2`, ...), so their logins change (`phone_notes/1`).
  defp device(st, ext, e) do
    case Map.get(e, :phones, []) do
      [] ->
        add_device(st, ext, e, %{label: "", kind: "desk_phone"}, [])

      phones ->
        phones
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {p, i} ->
          attrs = %{label: phone_label(i), kind: "desk_phone", mac: p.mac, model: p.model}
          add_device(st, ext, e, attrs, p.keys)
        end)
    end
  end

  defp phone_label(1), do: ""
  defp phone_label(i), do: "phone#{i}"

  defp add_device(st, ext, e, attrs, keys) do
    login = if attrs.label == "", do: ext.number, else: "#{ext.number}-#{attrs.label}"

    undo = fn -> Core.delete_extension(st.scope, ext, st.actor) end

    st.scope
    |> Core.add_device(ext, Map.put(attrs, :password, e.secret), st.actor)
    |> Stop.at(st, :extension, label(e), undo)
    |> case do
      {:ok, device, password} ->
        if(password == e.secret,
          do: [],
          else: ["new SIP password for login #{login}: #{password}"]
        ) ++
          device_keys(st, device, keys)

      {:error, cs} ->
        ["the phone #{attrs[:mac] || login} could not be added: #{errors(cs)}"]
    end
  end

  defp device_keys(_st, _device, []), do: []

  defp device_keys(st, device, keys) do
    case Core.save_device_keys(st.scope, device.id, keys, st.actor) do
      {:ok, _} -> []
      {:error, cs} -> ["its phone's keys could not be set: #{errors(cs)}"]
    end
  end

  # What the report says of the phones before anything is made (the dry run as the import).
  defp phone_notes(e) do
    e
    |> Map.get(:phones, [])
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {p, i} ->
      p.notes ++
        if(i == 1,
          do: [],
          else: ["its phone #{p.mac} logs in as #{e.number}-#{phone_label(i)} here"]
        )
    end)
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
        :ok -> "greeting #{kind}"
        _ -> "greeting #{kind} not taken (not a usable WAV)"
      end
    end
  end
end
