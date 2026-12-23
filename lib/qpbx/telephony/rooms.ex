defmodule QPBX.Telephony.Rooms do
  @moduledoc """
  Conference rooms in progress (#33): where each lives, what FreeSWITCH says about it, its
  controls and its events.

  - Placement: every call in a room is registered under the room's id with the media server the
    room runs on (a duplicate-key `Registry`, so it empties itself as calls end). A caller whose
    call landed on another server is bridged there (`X-QPBX-Conference`, which Kamailio strips
    from anything outside; `QPBX.Telephony.Dialplan` joins that leg to the room), so a room
    never splits across a cell's media servers.
  - Live state: FreeSWITCH's own (`conference <name> json_list`): members, locked, recording.
  - Controls: mute, unmute, kick a member; lock, unlock; start and stop a recording (stored
    with the call recordings when FreeSWITCH closes it, direction `conference`).
  - Events: FreeSWITCH's `conference::maintenance` becomes `QPBX.Events.ConferenceEvent`.

  Runs where call control runs (the cell's leader): `QPBX.Telephony` calls it there.
  """
  require Logger
  alias QPBX.{Core, Events, Storage}
  alias QPBX.Events.ConferenceEvent
  alias QPBX.Telephony.{ConferenceFlow, FsValue, Media, Recordings}
  alias QPBX.Telephony.ESL.Connection

  @registry QPBX.Telephony.Rooms
  @actions ~w(mute unmute kick lock unlock record stop_recording)

  @doc "The controls `act/3` takes."
  def actions, do: @actions

  @doc false
  def child_spec(_), do: Registry.child_spec(keys: :duplicate, name: @registry)

  @doc "The media server a room is live on, or nil."
  def host(room_id) do
    case Registry.lookup(@registry, room_id) do
      [{_pid, host} | _] -> host
      [] -> nil
    end
  end

  @doc """
  For the calling call process (on `media`), about to run `apps`: registers it in the room
  and, when the room is live on another media server, turns the `conference` application into
  a bridge to that server.
  """
  def place(apps, room, media) do
    Enum.map(apps, fn
      {"conference", arg} -> join(room, media, arg)
      app -> app
    end)
  end

  defp join(room, media, arg) do
    # One caller at a time decides, so two first callers on two servers cannot both start it.
    host =
      :global.trans(
        {__MODULE__, room.id},
        fn ->
          host = host(room.id) || media
          Registry.register(@registry, room.id, host)
          host
        end,
        [node()]
      )

    if host == media or is_nil(media) do
      {"conference", arg}
    else
      role = if String.contains?(arg, "moderator"), do: "moderator", else: role(arg)

      {"bridge", "{sip_h_X-QPBX-Conference=#{room.id};#{role}}sofia/qpbx/conference@#{host}:5080"}
    end
  end

  defp role(arg), do: if(String.contains?(arg, "wait-mod"), do: "wait", else: "participant")

  @doc """
  What FreeSWITCH says about a room: `%{live, locked, recording, members}`; each member
  `%{id, call_id, number, name, moderator, muted, talking, seconds}`.
  """
  def live(room_id) do
    with host when is_binary(host) <- host(room_id),
         {:ok, "[" <> _ = json} <- Connection.api(host, "conference #{name(room_id)} json_list"),
         {:ok, [conf | _]} <- FsValue.json(json) do
      parse(conf)
    else
      _ -> %{live: false, locked: false, recording: false, members: []}
    end
  end

  @doc false
  def parse(conf) do
    members =
      for %{"type" => "caller"} = m <- conf["members"] || [] do
        f = m["flags"] || %{}

        %{
          id: m["id"],
          call_id: m["uuid"],
          number: m["caller_id_number"],
          name: m["caller_id_name"],
          moderator: f["is_moderator"] == true,
          muted: f["can_speak"] == false,
          talking: f["talking"] == true,
          seconds: m["join_time"]
        }
      end

    %{
      live: true,
      locked: conf["locked"] == true,
      recording: conf["recording"] == true,
      members: Enum.sort_by(members, & &1.id)
    }
  end

  @doc """
  A control on a live room: `mute`, `unmute`, `kick` (with a member id); `lock`, `unlock`,
  `record`, `stop_recording`. `:ok`, or `{:error, :not_live | :no_member | :failed}`.
  """
  def act(room_id, action, member \\ nil) when action in @actions do
    with host when is_binary(host) <- host(room_id) || {:error, :not_live},
         {:ok, command} <- command(room_id, action, member),
         {:ok, "+OK" <> _} <- Connection.api(host, "conference #{name(room_id)} #{command}") do
      :ok
    else
      {:error, _} = e -> e
      {:ok, "-ERR" <> _} -> {:error, :no_member}
      other -> log(other, room_id, action)
    end
  end

  defp log(why, room_id, action) do
    Logger.warning("conference #{room_id}: #{action} failed: #{inspect(why)}")
    {:error, :failed}
  end

  defp command(_room, action, member) when action in ~w(mute unmute kick) do
    case member do
      m when is_integer(m) and m > 0 -> {:ok, "#{action} #{m}"}
      _ -> {:error, :no_member}
    end
  end

  defp command(_room, action, _member) when action in ~w(lock unlock), do: {:ok, action}
  defp command(_room, "stop_recording", _member), do: {:ok, "recording stop all"}

  # sobelow_skip ["Traversal.FileModule"]
  # The folder is the configured temporary one; the name the room's UUID and a timestamp.
  defp command(room_id, "record", _member) do
    File.mkdir_p!(Storage.temp_dir())
    stamp = System.os_time(:second)
    {:ok, "recording start #{Path.join(Storage.temp_dir(), "conf-#{room_id}-#{stamp}.mp3")}"}
  end

  defp name(room_id), do: ConferenceFlow.name(%{id: room_id})

  @doc """
  A `conference::maintenance` event from FreeSWITCH: published as a `ConferenceEvent` (joined,
  left, muted, unmuted, locked, unlocked); a finished recording is stored.
  """
  def event(%{"Conference-Name" => "qpbx-" <> room_id, "Action" => action} = e) do
    with {:ok, room_id} <- Ecto.UUID.cast(room_id),
         %{} = room <- Core.get_conference_any(room_id) do
      handle(action, e, room)
    end

    :ok
  end

  def event(_e), do: :ok

  @types %{
    "add-member" => "joined",
    "del-member" => "left",
    "mute-member" => "muted",
    "unmute-member" => "unmuted",
    "lock" => "locked",
    "unlock" => "unlocked"
  }

  defp handle("stop-recording", e, room), do: keep(e, room)

  defp handle(action, e, room) when is_map_key(@types, action) do
    Events.publish(%ConferenceEvent{
      type: @types[action],
      tenant_id: room.tenant_id,
      conference_id: room.id,
      member_id: integer(e["Member-ID"]),
      call_id: e["Unique-ID"],
      number: e["Caller-Caller-ID-Number"],
      name: e["Caller-Caller-ID-Name"],
      moderator: e["Member-Type"] == "moderator",
      at: DateTime.utc_now()
    })
  end

  defp handle(_action, _e, _room), do: :ok

  defp integer(nil), do: nil

  defp integer(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  # A recording FreeSWITCH closed (stopped, or the room ended): one of ours (its name has the
  # room and the start), stored like a call's once the file stops growing.
  defp keep(%{"Path" => path} = e, room) do
    with true <- Path.dirname(path) == Storage.temp_dir(),
         ["conf", _, stamp] <- path |> Path.basename() |> Path.rootname() |> split(room.id),
         {secs, ""} <- Integer.parse(stamp),
         {:ok, started} <- DateTime.from_unix(secs) do
      host = e["QPBX-Media-Host"]

      info = %{
        tenant_id: room.tenant_id,
        call_id: e["Conference-Unique-ID"],
        direction: "conference",
        from: room.name,
        to: room.number,
        extension_ids: [],
        format: "mp3",
        started_at: started
      }

      Task.start(fn -> store(host, path, info) end)
    end

    :ok
  end

  defp keep(_e, _room), do: :ok

  defp split("conf-" <> rest, room_id) do
    case String.split(rest, room_id <> "-") do
      ["", stamp] -> ["conf", room_id, stamp]
      _ -> nil
    end
  end

  defp split(_, _), do: nil

  defp store(host, path, info) do
    Media.written(host, path)

    with :ok <- Media.pull(host, path),
         {:ok, _} <- Recordings.store(path, info) do
      :ok
    else
      other -> Logger.warning("conference recording #{path} not kept: #{inspect(other)}")
    end
  end
end
