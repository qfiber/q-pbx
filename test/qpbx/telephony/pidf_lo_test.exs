defmodule QPBX.Telephony.PidfLoTest do
  @moduledoc "The location sent with an emergency call (#61), checked against the PIDF-LO schemas."
  use ExUnit.Case, async: true
  alias QPBX.Core.Location
  alias QPBX.Telephony.PidfLo

  @schema Path.expand("../../support/pidf_lo/pidf-lo.xsd", __DIR__)
  @at ~U[2026-12-14 10:00:00.123Z]
  @id "6f2a7c1e-0000-4000-8000-000000000001"

  defp valid!(doc) do
    path = Path.join(System.tmp_dir!(), "pidf-#{System.unique_integer([:positive])}.xml")
    File.write!(path, doc)
    xmllint = System.find_executable("xmllint") || flunk("xmllint is needed (libxml2-utils)")

    {out, status} =
      System.cmd(xmllint, ["--noout", "--nonet", "--schema", @schema, path],
        stderr_to_stdout: true
      )

    File.rm(path)
    assert status == 0, out
    doc
  end

  test "a full address and a point: two devices, the civic fields in RFC 5139's order, valid" do
    l = %Location{
      name: "HQ & Co",
      country: "IL",
      region: "Haifa District",
      city: "Haifa",
      street: "Herzl",
      house_number: "10",
      house_suffix: "A",
      floor: "3",
      room: "301",
      postcode: "3303110",
      extra: "<back door>",
      latitude: 32.8191,
      longitude: 34.9983
    }

    doc = valid!(PidfLo.document(l, :network, "tel:+97248123456", @id, @at))

    assert doc =~
             "<ca:civicAddress><ca:country>IL</ca:country><ca:A1>Haifa District</ca:A1>" <>
               "<ca:A3>Haifa</ca:A3><ca:RD>Herzl</ca:RD><ca:HNO>10</ca:HNO><ca:HNS>A</ca:HNS>" <>
               "<ca:LOC>&lt;back door&gt;</ca:LOC><ca:FLR>3</ca:FLR><ca:NAM>HQ &amp; Co</ca:NAM>" <>
               "<ca:PC>3303110</ca:PC><ca:ROOM>301</ca:ROOM></ca:civicAddress>"

    assert doc =~
             ~s(<dm:device id="geo">) <>
               ~s(<gp:geopriv><gp:location-info><gml:Point srsName="urn:ogc:def:crs:EPSG::4326">) <>
               "<gml:pos>32.8191 34.9983</gml:pos></gml:Point>"

    assert doc =~ ~s(entity="tel:+97248123456")
    assert doc =~ "<gp:method>Wiremap</gp:method>"
    assert doc =~ "<dm:deviceID>urn:uuid:#{@id}</dm:deviceID><dm:timestamp>2026-12-14T10:00:00Z"
  end

  test "an address set by hand without coordinates: one device, Manual; no $ for FreeSWITCH" do
    l = %Location{name: "Branch", country: "IL", city: "Tel ${Aviv}"}
    doc = valid!(PidfLo.document(l, :default, "tel:+97231234567", @id, @at))
    refute doc =~ "gml:Point" or doc =~ "$"
    assert doc =~ "<ca:A3>Tel {Aviv}</ca:A3>" and doc =~ "<gp:method>Manual</gp:method>"
  end

  test "the multipart value and the headers point at the same Content-ID" do
    assert PidfLo.part("<x/>", "location-1@qpbx") ==
             "application/pidf+xml:~Content-ID: <location-1@qpbx>\r\n\r\n<x/>"

    assert PidfLo.headers("location-1@qpbx") == [
             {"sip_h_Geolocation", "<cid:location-1@qpbx>"},
             {"sip_h_Geolocation-Routing", "yes"}
           ]
  end
end
