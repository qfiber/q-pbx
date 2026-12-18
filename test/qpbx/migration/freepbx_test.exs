defmodule QPBX.Migration.FreePBXTest do
  @moduledoc "The FreePBX importer on a made-up FreePBX 17 backup: the dry run, the import, a second run."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Migration, Telephony}
  alias QPBX.Migration.FreePBXSample

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    {:ok, _} =
      Core.create_did(p, %{number: "+972312345678", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, _} =
      Core.create_did(p, %{number: "+97231111111", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    path = FreePBXSample.write!()
    on_exit(fn -> File.rm(path) end)
    %{t: t, scope: scope, path: path}
  end

  defp by_name(items, kind, name),
    do: Enum.find(items, &(&1.kind == kind and String.starts_with?(&1.name, name)))

  test "the dry run says what would happen and writes nothing", %{scope: scope, path: path} do
    assert {:ok, %{items: items}} = Migration.freepbx_dry_run(scope, path)

    assert %{
             status: :partial,
             notes: ["follow-me numbers copied" <> _, "voicemail", "greetings: unavailable"]
           } =
             by_name(items, :extension, "201")

    assert %{status: :partial, notes: [note]} = by_name(items, :extension, "202")
    assert note =~ "too short"

    assert %{status: :partial, notes: ["no SIP secret" <> _ | _]} =
             by_name(items, :extension, "203")

    assert %{status: :partial, notes: [n299]} = by_name(items, :ring_group, "600")
    assert n299 =~ "299 is not an extension"
    assert %{status: :new} = by_name(items, :prompt, "Welcome")

    assert %{status: :skipped, notes: ["not on this server yet" <> _]} =
             by_name(items, :did, "0399999")

    assert %{status: :new, name: rule} = by_name(items, :inbound_rule, "031111")
    assert rule =~ "callers 0501234567"

    assert Core.list_extensions(scope) == [] and Core.list_ring_groups(scope) == []
  end

  test "the import creates it all, wired together; a second run changes nothing", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
    assert %{"201" => e201, "202" => e202, "203" => e203} = exts

    # Extensions: caller ID, ring time, call waiting, follow-me (off), one device each.
    assert e201.external_caller_id == "+972312345678" and e201.no_answer_seconds == 25
    assert e201.follow_me_numbers == ["+972527654321"] and not e201.follow_me_enabled
    refute e202.call_waiting
    [d201] = Core.get_extension!(scope, e201.id).devices
    assert d201.sip_credential.username == "201"

    # 201 keeps FreePBX's secret; 202's was too short: a new one, in the report.
    t = Core.get_tenant(scope.tenant_id)

    assert d201.sip_credential.ha1 ==
             Core.SipCredential.ha1("201", t.sip_domain, "s3cr3t-Pa55word-201")

    assert Enum.any?(
             by_name(items, :extension, "202").notes,
             &(&1 =~ "new SIP password for login 202")
           )

    # Mailboxes: 201 with its PIN and greeting; 203's PIN (1111) refused, a new one reported.
    assert %{email: "dana@acme.test", attach_audio: true} = Telephony.mailbox(scope, e201.id)
    assert ["unavailable"] = Telephony.greetings(scope, e201.id)
    assert %{attach_audio: false} = Telephony.mailbox(scope, e203.id)
    assert Enum.any?(by_name(items, :extension, "203").notes, &(&1 =~ "new PIN"))

    # The ring group: hunt (one after another), its members, voicemail when nobody answers.
    [rg] = Core.list_ring_groups(scope)

    assert %{number: "600", strategy: "sequential", ring_seconds: 15, no_answer_type: "voicemail"} =
             rg

    assert rg.no_answer_id == e201.id

    assert [
             %{type: "extension"},
             %{type: "extension"},
             %{type: "external", number: "+972501234567"}
           ] =
             rg.members

    # The IVR: its recording as the prompt, keys, timeout and invalid; key 9 to the announcement.
    [prompt] = Telephony.list_prompts(scope)
    assert prompt.name == "Welcome"
    [ivr] = Core.list_ivrs(scope)
    assert %{prompt_id: pid, direct_dial: true, timeout_seconds: 7, attempts: 2} = ivr
    assert pid == prompt.id

    assert [%{key: "1", type: "ring_group"}, %{key: "2", type: "extension"}, %{key: "9"} = nine] =
             ivr.options

    assert ivr.timeout_type == "ring_group" and ivr.invalid_type == "hangup"

    # The announcement: the same recording, skippable, voicemail after it; "return to IVR" noted.
    [a] = Core.list_announcements(scope)
    assert %{name: "Closed today", skippable: true, next_type: "voicemail"} = a
    assert a.prompt_id == prompt.id and a.next_id == e201.id
    assert nine.type == "announcement" and nine.id == a.id

    assert ["return to IVR is not carried over"] =
             by_name(items, :announcement, "Closed today").notes

    # The time condition: Sunday to Thursday 8 to 17, Friday 9 to 13; open the IVR, closed voicemail.
    [tc] = Core.list_time_conditions(scope)

    assert [
             %{days: [7, 1, 2, 3, 4], from: "08:00", to: "17:00"},
             %{days: [5], from: "09:00", to: "13:00"}
           ] =
             Enum.map(tc.rules, &Map.take(&1, [:days, :from, :to]))

    assert tc.open_type == "ivr" and tc.open_id == ivr.id and tc.closed_type == "voicemail"

    # The numbers: the main one to the time condition; the one not here is reported.
    dids = Map.new(Core.list_dids(scope), &{&1.number, &1})
    assert %{destination_type: "time_condition"} = dids["+972312345678"]
    # Its route was for one caller only: a rule on that number, the number itself unrouted.
    assert %{destination_type: nil, id: did_id} = dids["+97231111111"]

    assert [%{did_id: ^did_id, pattern: "0501234567", action: "send", destination_id: d_id}] =
             Core.list_inbound_rules(scope)

    assert d_id == e201.id

    # Again: everything exists, nothing doubles.
    assert {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
    assert Enum.all?(again, &(&1.kind == :did or &1.status in [:exists, :skipped]))
    assert length(Core.list_inbound_rules(scope)) == 1
    assert length(Core.list_extensions(scope)) == 3 and length(Core.list_ring_groups(scope)) == 1
  end

  test "what is not a backup is refused" do
    path = Path.join(System.tmp_dir!(), "not-a-backup.tar.gz")
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"hello.txt", "hi"}], [:compressed])
    assert {:error, :not_a_backup} = Migration.freepbx_dry_run(%Core.Scope{kind: :tenant}, path)

    # FreePBX 13 and 14's Backup & Restore: a manifest and MySQL dumps, refused by name.
    :ok =
      :erl_tar.create(
        String.to_charlist(path),
        [{~c"manifest", "a:1:{}"}, {~c"mysql-2.sql", "-- dump"}],
        [:compressed]
      )

    assert {:error, :legacy_backup} = Migration.freepbx_dry_run(%Core.Scope{kind: :tenant}, path)
    File.write!(path, "garbage")
    assert {:error, _} = Migration.freepbx_dry_run(%Core.Scope{kind: :tenant}, path)
  end

  test "one company's part of a backup that served several", %{scope: scope, path: path} do
    only = %{extensions: ["201"], ring_groups: ["600"], dids: ["0312345678"]}
    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor, only)

    kinds = items |> Enum.map(& &1.kind) |> Enum.uniq()
    refute :ivr in kinds or :time_condition in kinds
    assert [%{number: "201"}] = Core.list_extensions(scope)
    assert [g] = Core.list_ring_groups(scope)
    # 202 and 299 are not this company's; the outside number stays.
    [e201] = Core.list_extensions(scope)

    assert Enum.sort_by(Enum.map(g.members, &{&1.type, &1.extension_id, &1.number}), &elem(&1, 0)) ==
             [{"extension", e201.id, nil}, {"external", nil, "+972501234567"}]

    assert [_] = Enum.filter(items, &(&1.kind == :did))
  end

  describe "music on hold" do
    alias QPBX.Migration.FreePBX.Backup

    # Raw Asterisk audio (headerless): what FreePBX keeps beside or instead of WAV.
    defp raw(n), do: :binary.copy(<<0x7F>>, n)

    defp music_backup(groups \\ nil) do
      moh = "files/var/lib/asterisk/moh/"

      files = %{
        (moh <> "calm.wav") => FreePBXSample.wav(),
        (moh <> "calm.ulaw") => raw(800),
        (moh <> "calm.g729") => raw(80),
        (moh <> "zen.ulaw") => raw(800),
        (moh <> "acme/brand.alaw") => raw(1600),
        (moh <> "big.ulaw") => raw(2_600_000),
        (moh <> ".nomusic_reserved/x.wav") => FreePBXSample.wav()
      }

      files =
        if groups,
          do:
            Map.new([FreePBXSample.module("Ringgroups", %{"groups" => groups})])
            |> Map.merge(files),
          else: files

      path = FreePBXSample.write!(files)
      on_exit(fn -> File.rm(path) end)
      path
    end

    test "the backup's tracks: one format per track, raw ones made WAV, too large left out" do
      {:ok, b} = Backup.read(music_backup())

      assert %{"default" => [{"calm", calm}, {"zen", zen}], "acme" => [{"brand", brand}]} =
               b.music

      assert map_size(b.music) == 2
      assert calm == FreePBXSample.wav()
      assert Telephony.Voicemail.audio_format(zen) == "wav"
      # mu-law and A-law decoded to 16-bit PCM, 8 kHz mono (G.711's reference values).
      assert <<"RIFF", _::32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
               8000::little-32, 16_000::little-32, 2::little-16, 16::little-16, "data",
               1600::little-32, _::binary>> = zen

      assert Backup.wav("ulaw", <<0x00, 0x80, 0xFF>>) |> samples() == [-32_124, 32_124, 0]
      assert Backup.wav("alaw", <<0xD5, 0x55, 0x2A>>) |> samples() == [8, -8, -32_256]
      assert byte_size(brand) == 44 + 3200
    end

    defp samples(<<_::binary-44, data::binary>>),
      do: for(<<s::little-signed-16 <- data>>, do: s)

    test "the main class becomes the hold music; a second run leaves it", %{scope: scope} do
      path = music_backup()
      assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)

      assert %{status: :partial, notes: ["1 more tracks in default: one plays"]} =
               by_name(items, :prompt, "calm (hold music")

      assert [%{name: "calm (hold music from FreePBX)", hold_music: true}] =
               Enum.filter(Telephony.list_prompts(scope), & &1.hold_music)

      {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
      assert %{status: :exists} = by_name(again, :prompt, "hold music: calm")
      assert length(Telephony.list_prompts(scope)) == 2
    end

    test "the class the company's numbers and ring groups use picks the music", %{scope: scope} do
      group = %{
        "grpnum" => "600",
        "strategy" => "ringall",
        "grptime" => 15,
        "grplist" => "201",
        "ringing" => "acme",
        "description" => "Sales"
      }

      {:ok, %{items: items}} = Migration.freepbx_dry_run(scope, music_backup([group]))
      assert %{status: :new, notes: []} = by_name(items, :prompt, "brand (hold music")
      assert Telephony.list_prompts(scope) == []
    end
  end
end
