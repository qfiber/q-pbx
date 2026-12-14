defmodule QPBX.Telephony.PidfLo do
  @moduledoc """
  The caller's location sent by value with an emergency call (NG911, NG112; #61): a PIDF-LO
  document (RFC 4119, civic address RFC 5139, point RFC 5491) as a part of a multipart INVITE,
  pointed at by a `Geolocation` header (RFC 6442) with `Geolocation-Routing: yes`.

  The civic address and the coordinates describe the same place, each in its own `<dm:device>`
  (RFC 5491 rule 2). Its `deviceID` is the call's own id: we know no MAC or IMEI to vouch for.
  The method is `Wiremap` for a location found by the office network the phone registered from,
  `Manual` for one set by hand.
  """

  # RFC 5139's order (the schema is a sequence).
  @civic [
    country: "country",
    region: "A1",
    county: "A2",
    city: "A3",
    district: "A4",
    street: "RD",
    house_number: "HNO",
    house_suffix: "HNS",
    extra: "LOC",
    floor: "FLR",
    name: "NAM",
    postcode: "PC",
    room: "ROOM"
  ]

  @doc """
  The document for `location` (a `QPBX.Core.Location`) found by `source` (`:network`, `:device`,
  `:extension` or `:default`). `entity`: the caller (`tel:` and the call-back number); `id`: the
  call's id; `at`: when.
  """
  @spec document(map(), atom(), String.t(), String.t(), DateTime.t()) :: String.t()
  def document(location, source, entity, id, at) do
    method = if source == :network, do: "Wiremap", else: "Manual"
    stamp = at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    civic =
      for {field, tag} <- @civic, v = Map.get(location, field), v not in [nil, ""], into: "" do
        "<ca:#{tag}>#{text(v)}</ca:#{tag}>"
      end

    point =
      if location.latitude,
        do:
          device(
            "geo",
            ~s(<gml:Point srsName="urn:ogc:def:crs:EPSG::4326"><gml:pos>#{location.latitude} #{location.longitude}</gml:pos></gml:Point>),
            method,
            id,
            stamp
          ),
        else: ""

    ~s(<?xml version="1.0" encoding="UTF-8"?>) <>
      ~s(<presence xmlns="urn:ietf:params:xml:ns:pidf" ) <>
      ~s(xmlns:dm="urn:ietf:params:xml:ns:pidf:data-model" ) <>
      ~s(xmlns:gp="urn:ietf:params:xml:ns:pidf:geopriv10" ) <>
      ~s(xmlns:ca="urn:ietf:params:xml:ns:pidf:geopriv10:civicAddr" ) <>
      ~s(xmlns:gml="http://www.opengis.net/gml" entity="#{text(entity)}">) <>
      device("civic", "<ca:civicAddress>#{civic}</ca:civicAddress>", method, id, stamp) <>
      point <> "</presence>"
  end

  defp device(name, location_info, method, id, stamp) do
    ~s(<dm:device id="#{name}"><gp:geopriv><gp:location-info>#{location_info}</gp:location-info>) <>
      "<gp:usage-rules/><gp:method>#{method}</gp:method></gp:geopriv>" <>
      "<dm:deviceID>urn:uuid:#{id}</dm:deviceID><dm:timestamp>#{stamp}</dm:timestamp></dm:device>"
  end

  @doc """
  FreeSWITCH's `sip_multipart` value for the document: its content type, then (FreeSWITCH's `~`
  form) the part's own `Content-ID` header, the `Geolocation` header's target.
  """
  @spec part(String.t(), String.t()) :: String.t()
  def part(document, cid),
    do: "application/pidf+xml:~Content-ID: <#{cid}>\r\n\r\n" <> document

  @doc "The leg's SIP headers pointing at the part with Content-ID `cid`."
  @spec headers(String.t()) :: [{String.t(), String.t()}]
  def headers(cid),
    do: [{"sip_h_Geolocation", "<cid:#{cid}>"}, {"sip_h_Geolocation-Routing", "yes"}]

  # XML-escaped; no `$` (FreeSWITCH's `set` would expand `${...}`) or control characters.
  defp text(v) do
    v
    |> to_string()
    |> String.replace(~r/[$\x00-\x1f\x7f]/u, "")
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end
end
