defmodule QPBX.Telephony.MediaTest do
  use QPBX.DataCase, async: false
  alias QPBX.Telephony.Media
  alias QPBX.Test.FakeSftp

  @host "10.9.0.7"

  setup do
    on_exit(fn -> :ets.delete_all_objects(:qpbx_media_pushed) end)
    :ok
  end

  defp temp_file(data) do
    path =
      Path.join(QPBX.Storage.temp_dir(), "media-test-#{System.unique_integer([:positive])}.wav")

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, data)
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "the app's own server needs no copies" do
    assert Media.local?("127.0.0.1")
    path = temp_file("x")
    assert Media.push_refs("127.0.0.1", "playback #{path}") == :ok
    assert Media.pull(nil, path) == :ok
  end

  test "files a command names go to the other server once while unchanged; gone after the call" do
    fs = FakeSftp.start(@host)
    path = temp_file("audio")

    assert Media.push_refs(@host, "set x=1,playback(#{path})") == :ok
    assert Media.push_refs(@host, "playback #{path}") == :ok
    assert Media.push_refs(@host, "playback /etc/passwd") == :ok
    assert FakeSftp.writes(fs) == 1
    assert %{^path => {"audio", _}} = FakeSftp.files(fs)

    # Still the app's: the copy stays when a call ends.
    Media.channel_ended(@host)
    assert Map.has_key?(FakeSftp.files(fs), path)

    File.rm!(path)
    Media.channel_ended(@host)
    assert FakeSftp.files(fs) == %{}
  end

  test "a file FreeSWITCH wrote there comes back, and is removed there" do
    path = Path.join(QPBX.Storage.temp_dir(), "rec-#{System.unique_integer([:positive])}.mp3")
    on_exit(fn -> File.rm(path) end)
    fs = FakeSftp.start(@host, %{path => {"mp3", 0}})

    assert Media.size(@host, path) == 3
    assert Media.pull(@host, path) == :ok
    assert File.read!(path) == "mp3"
    assert FakeSftp.files(fs) == %{}
    assert {:error, _} = Media.pull(@host, path)
  end

  test "a server out of reach is an error, not a crash" do
    assert {:error, {:sftp, _}} = Media.pull("10.9.0.99", "/run/x")
    assert Media.list("10.9.0.99", "/spool") == []
  end

  test "the table follows the configuration and keeps a drain; drained servers are not picked" do
    old = Application.get_env(:qpbx, Media)
    on_exit(fn -> Application.put_env(:qpbx, Media, old || []) end)
    QPBX.Events.subscribe(QPBX.Events.ConfigChanged)

    Application.put_env(:qpbx, Media, hosts: ["10.9.0.1", "10.9.0.2"])
    assert Media.sync() == :ok
    assert Media.drain("10.9.0.2", true, {:system, "t"}) == :ok
    assert Media.drain("10.9.0.9", true, {:system, "t"}) == {:error, :not_found}
    assert_receive {:event, %QPBX.Events.ConfigChanged{kind: "media_servers"}}

    Application.put_env(:qpbx, Media, hosts: ["10.9.0.2", "10.9.0.3"])
    Media.sync()

    assert [%{host: "10.9.0.2", draining: true}, %{host: "10.9.0.3", draining: false}] =
             Media.servers()

    # Kamailio's view: set 0, the drained one disabled.
    %{rows: rows} =
      QPBX.Repo.query!(
        "SELECT destination, flags, attrs FROM kamailio.dispatcher WHERE setid = 0 ORDER BY 1"
      )

    assert rows == [
             ["sip:10.9.0.2:5080", 4, "duid=10.9.0.2"],
             ["sip:10.9.0.3:5080", 0, "duid=10.9.0.3"]
           ]

    assert Media.pick() == {:error, :no_media_server}
  end
end
