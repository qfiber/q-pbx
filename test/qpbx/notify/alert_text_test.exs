defmodule QPBX.Notify.AlertTextTest do
  @moduledoc "Alert words: English for webhooks, each reader's language in emails and the portal."
  use QPBX.DataCase, async: true
  alias QPBX.Events.TrunkStatusChanged
  alias QPBX.Notify.{AlertText, EmailTemplates, Sources}

  defp raised(event) do
    [{:raise, attrs}] = Sources.actions(event)
    # As read back from the database (string keys).
    %{attrs | data: Jason.decode!(Jason.encode!(attrs.data))}
  end

  test "a trunk down: English words kept for webhooks; Arabic for an Arabic reader, values isolated" do
    a =
      raised(%TrunkStatusChanged{
        trunk_id: "t1",
        tenant_id: nil,
        name: "Carrier A",
        up: false,
        reason: "no answer to OPTIONS",
        at: DateTime.utc_now()
      })

    assert a.title == "Trunk down: Carrier A"

    assert a.message ==
             "Carrier A: no answer to OPTIONS. Calls go to the next trunk of each route."

    {title, message} = AlertText.localize(a, "ar")
    assert title == "الخط متوقف: \u2068Carrier A\u2069"
    assert message =~ "تذهب المكالمات إلى الخط التالي"

    assert AlertText.localize(a, "en") ==
             {"Trunk down: \u2068Carrier A\u2069",
              "\u2068Carrier A\u2069: \u2068no answer to OPTIONS\u2069. Calls go to the next trunk of each route."}
  end

  test "the trunk monitor's reasons are whole sentences, translated" do
    a =
      raised(%TrunkStatusChanged{
        trunk_id: "t2",
        tenant_id: nil,
        name: "Carrier B",
        up: false,
        reason: "registration failed",
        at: DateTime.utc_now()
      })

    assert a.message =~ "the carrier refused the registration"
    assert elem(AlertText.localize(a, "ar"), 1) =~ "رفض المزوّد التسجيل"
  end

  test "a server's restart: one line saying so, what it puts in use as a list, then the advice" do
    a =
      raised(%QPBX.Events.ServerUpdatesWaiting{
        urgent: true,
        at: DateTime.utc_now(),
        servers: [%{name: "pbx", updates: 0, security: [], restart: "Linux 6.12, chrony, nginx"}]
      })

    assert a.title == "A server needs a restart"

    assert a.message ==
             "The Q-PBX server pbx finished installing updates that need a restart:\n" <>
               "• Linux 6.12\n• chrony\n• nginx\n\n" <>
               "Debian installs its updates by itself within a day; a restart is yours to do, " <>
               "when there are no calls. Platform > Server health has the details."

    {_, ar} = AlertText.localize(a, "ar")
    assert ar =~ "\n• chrony\n"

    html =
      EmailTemplates.render("alert_raised", "en", %{
        severity: "Warning",
        title: a.title,
        message: a.message,
        count: 1,
        since: nil,
        acknowledge_url: "https://p/ack",
        portal_url: "https://p"
      }).html

    assert html =~ "need a restart:<br>• Linux 6.12<br>• chrony"
  end

  test "an alert without sentences (older, or raised by hand) keeps its words" do
    assert AlertText.localize(%{title: "T", message: "M", data: %{}}, "ar") == {"T", "M"}
  end

  test "an Arabic email isolates a number and shows a readable time in the tenant's zone" do
    m =
      EmailTemplates.render("fax_report", "ar", %{
        to: "+97239990077",
        status: "x",
        pages: 2,
        attempts: 1,
        reason: "",
        at: "2026-12-03T08:53:52Z",
        timezone: "Asia/Jerusalem"
      })

    assert m.text =~ "\u2068+97239990077\u2069"
    # In the tenant's zone, named (Israel is UTC+2 in December).
    assert m.text =~ "\u206803/12/2026 10:53 IST\u2069"
    refute m.text =~ "T08:53:52Z"
  end
end
