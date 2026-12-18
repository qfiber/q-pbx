defmodule QPBX.Provisioning.Unify do
  @moduledoc """
  Unify (formerly Siemens) OpenStage and OpenScape Desk Phone IP phones on SIP firmware (#67):
  their WorkPoint Interface (WPI), XML messages the phone posts to
  `https://<portal>/DeploymentService/LoginService` (its DLS address, port 443), each answered
  with the next step. As in Gemeinschaft 5, whose code ran against real phones:

    1. the phone says why it calls (`start-up`, `solicited`, …): asked for all its items
       (`ReadAllItems`)
    2. it sends them (`reply-to` ReadAllItems, with `mac-addr` and `device-type`): its settings
       (`WriteItems`), or nothing (`CleanUp`) for a MAC that is not a device here
    3. it confirms (`reply-to` WriteItems): `CleanUp`; anything else (`local-changes`): `CleanUp`

  Every answer repeats the phone's nonce. The phone proves nothing about itself (no password; it
  takes any certificate), so the SIP password goes only in the device's first-fetch window, which
  the phone's confirmation closes; later exchanges write everything else (a new password for the
  device opens the window again).

  The settings, item names from Gemeinschaft 5 and Pentagrid's published messages (Unify's
  developer guide was not to be had); not checked on a phone:

    * the account: `e164` and `sip-user-id` the login, `sip-pwd`, `sip-name` and
      `display-id-unicode` the name, `reg-addr`/`registrar-addr` the organization's domain and
      port 5061, `sgnl-gateway-addr-user` the outbound proxy (a cell's first edge),
      `sip-transport-user` 2 (TLS), `reg-ttl` 120, `realm` the domain
    * voicemail `voice-mail-e164`; `blf-code` the company's pickup code
    * keys by index from 1: `function-key-def` 59 (BLF) with `stimulus-led-control-uri` the
      extension and `key-label`, 0 for an empty key; as many as the model has (`key_count/1`)
    * time: `sntp-tz-offset` (minutes), `daylight-save` and `daylight-save-minutes` as they are
      when the phone calls, `auto-daylight-save` false

  shortcut: unknown until a phone is here: the value of TLS in `sip-transport-user`, SRTP's item,
  whether the phone connects with the TLS we accept, what a phone sends in a split message
  (`fragment`), and the time items' meaning; the clock moves to or from summer time only at the
  phone's next exchange.
  """

  alias QPBX.Provisioning.Settings

  # Programmable keys (Gemeinschaft 5: OpenStage 40 6, 60 8, 80 9); the rest as many as Q-PBX has.
  @keys [{~w(OPENSTAGE40), 6}, {~w(OPENSTAGE60), 8}, {~w(OPENSTAGE80), 9}, {~w(OPENSTAGE20), 0}]

  # The largest message read (a phone's items in full are a few tens of KB).
  @max_bytes 512 * 1024

  @type message :: %{
          nonce: String.t(),
          reason: String.t(),
          action: String.t() | nil,
          status: String.t() | nil,
          items: %{String.t() => String.t()}
        }

  @doc "The largest message accepted, in bytes."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc """
  A phone's message: its nonce, reason, the action and status it replies to, and its items by
  name (an indexed item as `name/index`); `:error` for anything else. No XML parser: a message
  is a handful of known elements, and a document type (entities) is refused.
  """
  @spec parse(String.t()) :: {:ok, message()} | :error
  def parse(body) when is_binary(body) and byte_size(body) <= @max_bytes do
    with false <- body =~ ~r/<!/,
         [_, attrs] <- Regex.run(~r/<Message\b([^>]*)>/, body),
         [_, nonce] <- Regex.run(~r/\bnonce="([0-9A-Za-z]{1,64})"/, attrs),
         [_, rattrs, reason] <-
           Regex.run(~r/<ReasonForContact\b([^>]*)>([a-z-]{1,32})<\/ReasonForContact>/, body) do
      {:ok,
       %{
         nonce: nonce,
         reason: reason,
         action: attr(rattrs, "action"),
         status: attr(rattrs, "status"),
         items: items(body)
       }}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  defp attr(attrs, name) do
    case Regex.run(~r/\b#{name}="([A-Za-z-]{1,32})"/, attrs) do
      [_, v] -> v
      nil -> nil
    end
  end

  defp items(body) do
    ~r/<Item name="([A-Za-z0-9-]{1,64})"(?: index="(\d{1,4})")?\s*(?:\/>|>([^<]{0,1024})<\/Item>)/
    |> Regex.scan(body, capture: :all_but_first)
    |> Map.new(fn
      [name, "" | v] -> {name, unescape(List.first(v, ""))}
      [name, i | v] -> {"#{name}/#{i}", unescape(List.first(v, ""))}
    end)
  end

  @doc "The MAC a phone's items name (12 lower case hex digits), or nil."
  @spec mac(message()) :: String.t() | nil
  def mac(%{items: %{"mac-addr" => m}}) do
    mac = m |> String.replace(~r/[:-]/, "") |> String.downcase()
    if mac =~ ~r/\A[0-9a-f]{12}\z/, do: mac
  end

  def mac(_), do: nil

  @doc "An answer: `action` with the phone's nonce and `items` (`{name, index | nil, value}`)."
  @spec answer(String.t(), String.t(), [{String.t(), pos_integer() | nil, term()}]) :: String.t()
  def answer(nonce, action, items \\ []) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n),
      ~s(<DlsMessage xmlns="http://www.siemens.com/DLS" ),
      ~s(xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" ),
      ~s(xsi:schemaLocation="http://www.siemens.com/DLS">\n),
      ~s(<Message nonce="#{nonce}">\n<Action>#{action}</Action>\n),
      if(items == [],
        do: [],
        else: ["<ItemList>\n", Enum.map(items, &item/1), "</ItemList>\n"]
      ),
      "</Message>\n</DlsMessage>\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp item({name, nil, v}),
    do: [~s(<Item name="), name, ~s(">), Settings.xml_escape(v), "</Item>\n"]

  defp item({name, i, v}),
    do: [
      ~s(<Item name="),
      name,
      ~s(" index="),
      to_string(i),
      ~s(">),
      Settings.xml_escape(v),
      "</Item>\n"
    ]

  @doc """
  The items written to a phone: the account (its SIP password only when `with_password`), keys
  for its `device_type` (or the device's model), voicemail and time.
  """
  @spec settings(map(), String.t(), String.t() | nil, boolean()) :: [
          {String.t(), pos_integer() | nil, term()}
        ]
  def settings(d, base_url, device_type, with_password) do
    s = Settings.build(d, base_url)
    proxy = with {first, _} <- s.proxies, do: first

    account =
      [
        {"e164", nil, s.username},
        {"sip-user-id", nil, s.username},
        {"sip-name", nil, s.name},
        {"display-id-unicode", nil, s.name},
        {"use-display-id", nil, "true"},
        {"register-by-name", nil, "false"},
        {"reg-addr", nil, s.domain},
        {"reg-port", nil, s.port},
        {"registrar-addr", nil, s.domain},
        {"registrar-port", nil, s.port},
        {"sgnl-gateway-addr-user", nil, proxy || s.domain},
        {"sgnl-gateway-port-user", nil, s.port},
        {"sip-transport-user", nil, "2"},
        {"server-type", nil, "0"},
        {"reg-ttl", nil, s.register_seconds},
        {"realm", nil, s.domain},
        {"voice-mail-e164", nil, s.voicemail},
        {"blf-code", nil, s.pickup}
      ] ++ if(with_password, do: [{"sip-pwd", nil, s.password}], else: [])

    account ++ keys(s.keys, key_count(device_type || d.device.model)) ++ time(d.tenant.timezone)
  end

  @doc "Whether a model name is a Unify phone's (OpenStage, OpenScape)."
  @spec model?(String.t() | nil) :: boolean()
  def model?(model),
    do: String.match?(String.replace(model || "", ~r/\s/, ""), ~r/openstage|openscape/i)

  @doc "How many keys of a model Q-PBX manages (at most 16; 16 for a model it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model), do: Settings.key_count(String.replace(model || "", ~r/\s/, ""), @keys)

  # Every key the model has; a line key is left as the phone has it (its code is not known).
  defp keys(nil, _count), do: []

  defp keys(keys, count) do
    keys
    |> Enum.take(count)
    |> Enum.with_index(1)
    |> Enum.flat_map(fn
      {{:blf, e, label}, n} ->
        [
          {"function-key-def", n, "59"},
          {"stimulus-led-control-uri", n, e},
          {"key-label", n, label},
          {"key-label-unicode", n, label}
        ]

      {:line, _} ->
        []

      {:none, n} ->
        [{"function-key-def", n, "0"}, {"key-label", n, ""}, {"key-label-unicode", n, ""}]
    end)
  end

  @doc false
  # The zone's offset now: standard time in minutes, and summer time's share if it is on.
  def time(zone) when is_binary(zone) do
    case DateTime.now(zone) do
      {:ok, now} ->
        [
          {"sntp-tz-offset", nil, div(now.utc_offset, 60)},
          {"auto-daylight-save", nil, "false"},
          {"daylight-save", nil, to_string(now.std_offset != 0)},
          {"daylight-save-minutes", nil, div(now.std_offset, 60)}
        ]

      _ ->
        []
    end
  end

  def time(_), do: []

  defp unescape(v),
    do:
      v
      |> String.replace("&lt;", "<")
      |> String.replace("&gt;", ">")
      |> String.replace("&quot;", ~s("))
      |> String.replace("&apos;", "'")
      |> String.replace("&amp;", "&")
end
