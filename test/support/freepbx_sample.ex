defmodule QPBX.Migration.FreePBXSample do
  @moduledoc "Tests: a small FreePBX 17 backup (`.tar.gz`) in the Backup module's layout, made up."

  @doc "Writes the sample to a temporary file and returns its path."
  def write!(overrides \\ %{}) do
    path = Path.join(System.tmp_dir!(), "freepbx-#{System.unique_integer([:positive])}.tar.gz")
    files = Map.merge(files(), overrides)

    :ok =
      :erl_tar.create(
        String.to_charlist(path),
        Enum.map(files, fn {n, b} -> {String.to_charlist(n), b} end),
        [:compressed]
      )

    path
  end

  @doc "A short valid WAV (8 kHz, 16-bit mono, silence)."
  def wav(ms \\ 300) do
    data = :binary.copy(<<0, 0>>, div(8000 * ms, 1000))

    "RIFF" <>
      <<36 + byte_size(data)::little-32>> <>
      "WAVEfmt " <>
      <<16::little-32, 1::little-16, 1::little-16, 8000::little-32, 16_000::little-32,
        2::little-16,
        16::little-16>> <>
      "data" <> <<byte_size(data)::little-32>> <> data
  end

  @doc "One module's JSON file, as the Backup module writes it (for overrides)."
  def module(name, configs, files \\ []),
    do:
      {"modulejson/#{name}.json",
       Jason.encode!(%{
         module: name,
         version: nil,
         pbx_version: nil,
         files: files,
         dirs: [],
         configs: configs
       })}

  defp files do
    Map.new([
      module("Core", %{
        "Users" => %{
          "users" => [
            %{
              "extension" => "201",
              "name" => "Dana",
              "voicemail" => "default",
              "ringtimer" => 25,
              "outboundcid" => "0312345678"
            },
            %{
              "extension" => "202",
              "name" => "Lior",
              "voicemail" => "novm",
              "ringtimer" => 0,
              "outboundcid" => ""
            },
            %{
              "extension" => "203",
              "name" => "Shiri",
              "voicemail" => "default",
              "ringtimer" => 0,
              "outboundcid" => ""
            }
          ]
        },
        "Did" => [
          %{
            "extension" => "0312345678",
            "cidnum" => "",
            "destination" => "timeconditions,1,1",
            "description" => "Main"
          },
          %{
            "extension" => "0399999999",
            "cidnum" => "",
            "destination" => "ext-group,600,1",
            "description" => "Sales"
          },
          %{
            "extension" => "31111111",
            "cidnum" => "0501234567",
            "destination" => "from-did-direct,201,1",
            "description" => ""
          }
        ]
      }),
      module("Ringgroups", %{
        "groups" => [
          %{
            "grpnum" => "600",
            "strategy" => "hunt",
            "grptime" => 15,
            "grplist" => "201-202-0501234567#-299",
            "postdest" => "ext-local,vmu201,1",
            "description" => "Sales"
          }
        ]
      }),
      module("Ivr", %{
        "ivrs" => %{
          "1" => [
            %{
              "id" => 1,
              "name" => "Main",
              "announcement" => 1,
              "directdial" => "ext-local",
              "timeout_time" => 7,
              "invalid_loops" => "2",
              "timeout_destination" => "ext-group,600,1",
              "invalid_destination" => "app-blackhole,hangup,1"
            }
          ]
        },
        # As FreePBX 17 writes them: each IVR's keys under its id.
        "entries" => %{
          "1" => [
            %{"ivr_id" => 1, "selection" => "1", "dest" => "ext-group,600,1"},
            %{"ivr_id" => 1, "selection" => "2", "dest" => "from-did-direct,202,1"},
            %{"ivr_id" => 1, "selection" => "9", "dest" => "app-announcement-3,s,1"}
          ]
        }
      }),
      module("Announcement", [
        %{
          "announcement_id" => 3,
          "description" => "Closed today",
          "recording_id" => 1,
          "allow_skip" => 1,
          "post_dest" => "ext-local,vmu201,1",
          "return_ivr" => 1,
          "noanswer" => 0,
          "repeat_msg" => ""
        }
      ]),
      module("Recordings", %{
        "data" => [%{"id" => 1, "displayname" => "Welcome", "filename" => "custom/welcome"}]
      }),
      module("Timeconditions", %{
        "tables" => %{
          "timeconditions" => [
            %{
              "timeconditions_id" => 1,
              "displayname" => "Office hours",
              "time" => 1,
              "truegoto" => "ivr-1,s,1",
              "falsegoto" => "ext-local,vmu201,1"
            }
          ],
          "timegroups_details" => [
            %{"timegroupid" => 1, "time" => "08:00-17:00|sun-thu|*|*"},
            %{"timegroupid" => 1, "time" => "09:00-13:00|fri|*|*"}
          ]
        }
      }),
      module("Callwaiting", %{"data" => %{"202" => %{"callwaiting_enable" => "DISABLED"}}}),
      module("Findmefollow", %{
        "tables" => %{"findmefollow" => [%{"grpnum" => "201", "grplist" => "201-0527654321#"}]}
      }),
      {"files/tmp/Devices_dump/Devices.sql",
       """
       INSERT INTO `devices` VALUES
       ('201','pjsip','PJSIP/201','fixed','201','Dana','',NULL),
       ('202','pjsip','PJSIP/202','fixed','202','Lior','',NULL);
       INSERT INTO `sip` VALUES
       ('201','secret','s3cr3t-Pa55word-201',2),
       ('201','callerid','Dana <201>',3),
       ('202','secret','1234',2);
       """},
      {"files/etc/asterisk/voicemail.conf",
       """
       [general]
       format=wav
       [default]
       201 => 4826,Dana,dana@acme.test,,attach=yes|saycid=no
       203 => 1111,Shiri,,,attach=no
       """},
      {"files/var/spool/asterisk/voicemail/default/201/unavail.wav", wav()},
      {"files/var/lib/asterisk/sounds/en/custom/welcome.wav", wav()},
      {"files/tmp/cdr_dump/cdr.sql.gz", "never read"}
    ])
  end
end
