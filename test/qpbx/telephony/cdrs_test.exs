defmodule QPBX.Telephony.CdrsTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.{Cache, CdrImporter, Cdrs}
  alias QPBX.Test.FakeSftp

  setup do
    dir = Path.join(System.tmp_dir!(), "qpbx-cdr-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    Cache.clear()
    t = tenant_fixture(timezone: "Asia/Jerusalem")
    %{dir: dir, t: t, scope: Core.scope_for(user_fixture(t))}
  end

  # A spooled leg as mod_json_cdr writes it (values URL-encoded).
  defp leg(vars),
    do: %{
      "core-uuid" => "x",
      "variables" => Map.new(vars, fn {k, v} -> {k, URI.encode_www_form(to_string(v))} end)
    }

  defp a_leg(t, uuid, extra \\ %{}) do
    leg(
      Map.merge(
        %{
          "uuid" => uuid,
          "call_uuid" => uuid,
          "direction" => "inbound",
          "channel_name" => "sofia/qpbx/101@x",
          "qpbx_tenant" => t.id,
          "qpbx_caller" => "101",
          "caller_id_name" => "Reception",
          "qpbx_destination" => "0501234567",
          "qpbx_direction" => "outbound",
          "start_epoch" => "1795800000",
          "answer_epoch" => "1795800004",
          "end_epoch" => "1795800064",
          "duration" => "64",
          "billsec" => "60",
          "hangup_cause" => "NORMAL_CLEARING"
        },
        extra
      )
    )
  end

  defp spool(dir, name, json, age \\ 10) do
    path = Path.join(dir, name)
    File.write!(path, if(is_binary(json), do: json, else: Jason.encode!(json)))
    File.touch!(path, System.os_time(:second) - age)
    path
  end

  test "a leg as a row: tenant, extension numbers, direction, times, disposition", %{t: t} do
    u = Ecto.UUID.generate()
    row = Cdrs.from_json(a_leg(t, u))

    assert %{
             tenant_id: tid,
             leg: "a",
             direction: "outbound",
             caller_number: "101",
             caller_name: "Reception",
             destination: "0501234567",
             duration: 64,
             billsec: 60,
             disposition: "answered"
           } = row

    assert tid == t.id and row.call_uuid == u
    assert row.answered_at == DateTime.from_unix!(1_795_800_004)

    # The phonebook's name for the caller (#50) wins over the channel's own.
    assert %{caller_name: "Dana Levi"} =
             Cdrs.from_json(put_in(a_leg(t, u), ["variables", "qpbx_caller_name"], "Dana%20Levi"))

    assert [
             _,
             _,
             {"set_profile_var", "caller_id_name=Dana Levi"},
             {"set", "qpbx_caller_name=Dana Levi"} | _
           ] =
             Cdrs.tags(
               %{source: :trunk, destination: "1", caller_name: "Dana, Levi"},
               t.id,
               "050"
             )

    b =
      Cdrs.from_json(
        a_leg(t, Ecto.UUID.generate(), %{
          "direction" => "outbound",
          # FreeSWITCH gives a b-leg its own call_uuid; the a-leg is its originating leg.
          "call_uuid" => Ecto.UUID.generate(),
          "originating_leg_uuid" => u,
          "qpbx_callee" => "+972501234567",
          "answer_epoch" => "0",
          "billsec" => "0",
          "hangup_cause" => "USER_BUSY",
          "qpbx_trunk_id" => t.id,
          "qpbx_class" => "mobile"
        })
      )

    assert row.destination_class == nil and b.destination_class == "mobile"

    assert %{leg: "b", disposition: "busy", destination: "+972501234567", call_uuid: ^u} = b
    # A click-to-call call: FreeSWITCH placed its first leg, and it is the extension's own call.
    # Its phone not answering, there was no call yet (no caller tagged).
    click = %{"direction" => "outbound", "qpbx_source" => "device", "qpbx_callee" => "101"}

    assert %{leg: "a", caller_number: "101", destination: "0501234567"} =
             Cdrs.from_json(a_leg(t, u, click))

    unanswered = update_in(a_leg(t, u, click), ["variables"], &Map.delete(&1, "qpbx_caller"))
    assert %{leg: "b"} = Cdrs.from_json(unanswered)

    # Without our tags (FreeSWITCH alone): a carrier call is inbound.
    plain =
      Cdrs.from_json(
        leg(%{
          "uuid" => Ecto.UUID.generate(),
          "direction" => "inbound",
          "sip_h_X-QPBX-Source" => "trunk",
          "start_epoch" => "1795800000",
          "end_epoch" => "1795800001",
          "hangup_cause" => "NO_ANSWER"
        })
      )

    assert %{direction: "inbound", disposition: "no_answer", tenant_id: nil} = plain

    # A ring group's phone that lost to another answering first is not answered, not failed.
    lost = Cdrs.from_json(leg(%{"uuid" => Ecto.UUID.generate(), "hangup_cause" => "LOSE_RACE"}))
    assert %{disposition: "no_answer"} = lost

    assert :skip =
             Cdrs.from_json(
               leg(%{"uuid" => Ecto.UUID.generate(), "channel_name" => "loopback/qpbx-echo-a"})
             )

    assert :skip = Cdrs.from_json(leg(%{"uuid" => "not-a-uuid"}))
  end

  test "a leg with poor audio is announced; good audio and no audio are not", %{dir: dir, t: t} do
    QPBX.Events.subscribe(QPBX.Events.CallQuality)

    audio = fn mos, lost ->
      %{
        "rtp_audio_in_media_packet_count" => "3000",
        "rtp_audio_in_mos" => mos,
        "rtp_audio_in_flaw_total" => lost
      }
    end

    poor = Ecto.UUID.generate()
    spool(dir, "#{poor}.cdr.json", a_leg(t, poor, audio.("3.1", "40")))
    spool(dir, "good.cdr.json", a_leg(t, Ecto.UUID.generate(), audio.("4.5", "0")))
    spool(dir, "none.cdr.json", a_leg(t, Ecto.UUID.generate()))
    assert CdrImporter.run(dir) == 3
    assert_receive {:event, %QPBX.Events.CallQuality{call_id: ^poor, mos: 3.1, leg: "a"} = e}
    assert e.tenant_id == t.id
    refute_receive {:event, %QPBX.Events.CallQuality{}}, 50
  end

  test "the importer stores a batch, deletes the files, keeps young and broken ones; re-import is harmless",
       %{dir: dir, t: t, scope: scope} do
    u1 = Ecto.UUID.generate()
    p1 = spool(dir, "#{u1}.cdr.json", a_leg(t, u1))

    p2 =
      spool(
        dir,
        "b.cdr.json",
        a_leg(t, Ecto.UUID.generate(), %{"direction" => "outbound", "call_uuid" => u1})
      )

    young = spool(dir, "young.cdr.json", a_leg(t, Ecto.UUID.generate()), 0)
    bad = spool(dir, "bad.cdr.json", "{not json")
    gone = spool(dir, "gone.cdr.json", a_leg(%{id: Ecto.UUID.generate()}, Ecto.UUID.generate()))

    assert CdrImporter.run(dir) == 3
    refute File.exists?(p1) or File.exists?(p2) or File.exists?(gone)
    assert File.exists?(young)
    assert File.exists?(Path.join([dir, "bad", "bad.cdr.json"])) and not File.exists?(bad)

    # One row per call (a-legs) unless every leg is asked for.
    assert [%{leg_uuid: ^u1}] = Cdrs.search(scope, %{}, t.timezone)
    assert length(Cdrs.search(scope, %{"leg" => "all"}, t.timezone)) == 2
    # The leg of a tenant that does not exist is kept, without a tenant.
    assert QPBX.Repo.aggregate(from(c in QPBX.Telephony.Cdr, where: is_nil(c.tenant_id)), :count) ==
             1

    # The same leg again (a crash between insert and delete): not counted twice.
    spool(dir, "again.cdr.json", a_leg(t, u1))
    assert CdrImporter.run(dir) == 0

    assert [%{calls: 1, answered: 1, seconds: 60, direction: "outbound", day: ~D[2026-11-27]}] =
             Cdrs.usage_daily(scope, 100_000)
  end

  test "another media server's spool is read and emptied over SFTP; broken files set aside there",
       %{t: t, scope: scope} do
    u = Ecto.UUID.generate()
    old = System.os_time(:second) - 10

    fs =
      FakeSftp.start("10.9.0.8", %{
        "/spool/#{u}.cdr.json" => {Jason.encode!(a_leg(t, u)), old},
        "/spool/young.cdr.json" => {Jason.encode!(a_leg(t, Ecto.UUID.generate())), old + 10},
        "/spool/bad.cdr.json" => {"{not json", old}
      })

    assert CdrImporter.run("/spool", "10.9.0.8") == 1
    assert [%{leg_uuid: ^u}] = Cdrs.search(scope, %{}, t.timezone)

    assert Map.keys(FakeSftp.files(fs)) |> Enum.sort() ==
             ["/spool/bad/bad.cdr.json", "/spool/young.cdr.json"]
  end

  test "search: dates in the tenant's time zone, number, direction, disposition; other tenants never",
       %{t: t, scope: scope} do
    rows =
      for {vars, n} <- [
            {%{"start_epoch" => "1795800000", "qpbx_destination" => "0501112222"}, 1},
            {%{
               "start_epoch" => "1795880000",
               "qpbx_destination" => "0503334444",
               "qpbx_direction" => "inbound",
               "answer_epoch" => "0",
               "billsec" => "0",
               "hangup_cause" => "NO_ANSWER"
             }, 2}
          ] do
        _ = n
        Cdrs.from_json(a_leg(t, Ecto.UUID.generate(), vars))
      end

    QPBX.Events.subscribe(QPBX.Events.CallRecorded)
    Cdrs.insert_batch(rows, %{t.id => t.timezone})
    # Each new call is announced once stored (its a-leg).
    assert_receive {:event, %QPBX.Events.CallRecorded{destination: "0501112222", tenant_id: tid}}
    assert tid == t.id
    assert_receive {:event, %QPBX.Events.CallRecorded{hangup_cause: "NO_ANSWER"}}
    # Stored again: nothing new, nothing announced.
    Cdrs.insert_batch(rows, %{t.id => t.timezone})
    refute_receive {:event, %QPBX.Events.CallRecorded{}}, 200
    tz = t.timezone
    # 1795800000 = 2026-11-27 14:40 UTC; 1795880000 = 2026-11-28 12:53 UTC.
    assert [_] = Cdrs.search(scope, %{"from" => "2026-11-28", "to" => "2026-11-28"}, tz)
    assert [_, _] = Cdrs.search(scope, %{"from" => "2026-11-27"}, tz)
    assert [%{destination: "0501112222"}] = Cdrs.search(scope, %{"number" => "111"}, tz)
    assert [] = Cdrs.search(scope, %{"number" => "%"}, tz) -- Cdrs.search(scope, %{}, tz)
    assert [%{direction: "inbound"}] = Cdrs.search(scope, %{"direction" => "inbound"}, tz)
    assert [%{disposition: "no_answer"}] = Cdrs.search(scope, %{"disposition" => "no_answer"}, tz)
    other = Core.scope_for(user_fixture(tenant_fixture()))
    assert Cdrs.search(other, %{}, tz) == []
  end

  test "a caller's name cut in the middle of a letter, or too long, is kept as text", c do
    [cut, long, good] = for _ <- 1..3, do: Ecto.UUID.generate()
    arabic = "المختبر"
    half = binary_part(arabic, 0, byte_size(arabic) - 1)
    spool(c.dir, "a.cdr.json", a_leg(c.t, cut, %{"caller_id_name" => half <> <<0>>}))

    spool(
      c.dir,
      "b.cdr.json",
      a_leg(c.t, long, %{
        "caller_id_name" => String.duplicate("x", 300),
        "sip_call_id" => String.duplicate("y", 300)
      })
    )

    spool(c.dir, "c.cdr.json", a_leg(c.t, good))
    assert CdrImporter.run(c.dir) == 3
    assert File.ls!(c.dir) |> Enum.reject(&(&1 == "bad")) == []

    names =
      Repo.all(
        from r in QPBX.Telephony.Cdr, where: r.leg_uuid in ^[cut, long], select: r.caller_name
      )

    assert Enum.sort(names) ==
             Enum.sort([String.slice(arabic, 0..-2//1), String.duplicate("x", 255)])
  end

  test "a leg PostgreSQL refuses is put aside, the others are stored", c do
    # A time that is none, and a duration no integer column holds.
    spool(
      c.dir,
      "a.cdr.json",
      a_leg(c.t, Ecto.UUID.generate(), %{"hangup_cause" => "X", "start_epoch" => "9999999999999"})
    )

    spool(c.dir, "b.cdr.json", a_leg(c.t, Ecto.UUID.generate()))
    spool(c.dir, "c.cdr.json", a_leg(c.t, Ecto.UUID.generate(), %{"duration" => "99999999999"}))
    assert CdrImporter.run(c.dir) == 1
    assert c.dir |> Path.join("bad") |> File.ls!() |> Enum.sort() == ["a.cdr.json", "c.cdr.json"]
  end
end
