defmodule QPBX.Directory.SettingsTest do
  @moduledoc "What a directory decides for its cells, over HTTPS: this installation is one, then the other."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Core, Directory, DirectoryNginx, Events, Notify, Repo}

  alias QPBX.Core.{
    CountrySpecialNumbers,
    DestinationClass,
    NumberClass,
    NumberRule,
    Plan,
    PlatformLimits,
    PlatformSettings,
    Scope
  }

  alias QPBX.Directory.{Membership, Settings}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
  end

  test "a cell takes all of it at once, tells call control, and asks again only for another version" do
    currency("EUR")

    {:ok, _} =
      Core.put_number_rule(@platform, %{country_code: "44", special_numbers: ["1XX"]}, @actor)

    class("satellite", %{position: 900, risky: true})
    prefix("+8816", "satellite")

    {:ok, _} =
      Core.put_special_numbers(@platform, %{country_code: "49", numbers: ["11X"]}, @actor)

    basic =
      plan(%{
        name: "Basic",
        max_users: nil,
        max_extensions: 7,
        features: %{"fax" => true},
        class_minutes: %{"minutes_satellite_per_day" => 5}
      })

    price(basic, %{minute_prices: %{"satellite" => "1.25"}})

    {:ok, _} =
      Core.update_platform_limits(%{session_hours: 5, directory_names_per_cell: 5000}, @actor)

    {:ok, _} = Core.update_platform_settings(%{date_format: "ymd", clock: "12"}, @actor)

    {:ok, _} =
      Notify.save_email_template("test", "en", %{subject: "Hi", body: "From {product}"}, @actor)

    {:ok, _} = Core.create_reseller(%{name: "R", slug: "rs", plan_ids: [basic.id]}, @actor)
    content = DirectoryNginx.content()

    refute content["platform_limits"]["directory_names_per_cell"]

    assert Enum.sort(Map.keys(content["platform_settings"])) ==
             ~w(billing_currency clock date_format)

    # The cell has none of it.
    for schema <- [
          Plan,
          NumberClass,
          CountrySpecialNumbers,
          NumberRule,
          QPBX.Notify.EmailTemplate,
          Core.Reseller
        ],
        do: Repo.delete_all(schema)

    Repo.delete_all(from c in DestinationClass, where: c.key == "satellite")
    Repo.update_all(PlatformLimits, set: [session_hours: 12, directory_names_per_cell: 6000])

    Repo.update_all(PlatformSettings,
      set: [date_format: "dmy", clock: "24", billing_currency: nil]
    )

    Events.subscribe(Events.ConfigChanged)

    assert %{settings_error: nil, settings_at: %DateTime{}} = DirectoryNginx.copy(content)
    assert_received {:asked, 0}
    assert DirectoryNginx.content() == content
    assert Core.get_plan!(basic.id).from_directory
    assert Core.platform_limits().directory_names_per_cell == 6000

    for kind <- ~w(plans number_classes number_rules),
        do: assert_received({:event, %{kind: ^kind, tenant_id: nil}})

    assert [%{"changed" => changed}] = applied()
    assert Enum.sort(changed) == Enum.sort(Map.keys(content))

    Membership.beat()
    refute_received {:asked, _}
    assert [_] = applied()

    # After a new start once more: a newer release may know more of it.
    :persistent_term.erase({Settings, :taken})
    Membership.beat()
    assert_received {:asked, 0}
    assert [_] = applied()

    out = capture_io(fn -> QPBX.Release.directory_status() end)
    assert out =~ "settings copied\t2"
    assert out =~ "settings error\tnone"
  end

  test "of several app servers one writes it" do
    m = Directory.membership()

    version =
      DirectoryNginx.cell_of(Map.put(DirectoryNginx.content(), "plans", [plan_row("Basic")]))

    Settings.follow(m, version)
    Settings.follow(m, version)
    assert_received {:asked, 0}
    assert_received {:asked, 0}
    assert [_] = applied()
  end

  test "more than one answer may hold comes in parts" do
    now = DateTime.utc_now(:second)
    note = String.duplicate("א", 200)

    Repo.insert_all(
      NumberClass,
      for(
        n <- 10_000..12_000,
        do: %{prefix: "+999#{n}", class: "local", note: note, inserted_at: now, updated_at: now}
      )
    )

    Settings.changing()
    assert {:ok, %{parts: 2, version: version, part: first}} = Directory.settings_part(0)
    assert {:ok, %{parts: 2, version: ^version, part: second}} = Directory.settings_part(1)
    assert Directory.settings_part(2) == {:error, :invalid_request}
    assert Directory.settings_version() == version
    json = Base.decode64!(first) <> Base.decode64!(second)
    assert length(Jason.decode!(json)["number_classes"]) == 2001
  end

  test "a version that changes between two parts is not taken; the next is" do
    seeds = DirectoryNginx.content()
    json = Jason.encode!(Map.put(seeds, "plans", [plan_row("Half")]))
    old = :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)

    DirectoryNginx.cell_at(old, fn
      0 -> %{version: old, parts: 2, part: json |> binary_part(0, 100) |> Base.encode64()}
      1 -> %{version: "new", parts: 2, part: "AAAA"}
    end)

    Membership.beat()
    assert %{settings_error: "changed while" <> _, settings_version: nil} = Directory.membership()
    assert Core.list_plans() == []

    version = DirectoryNginx.cell_of(Map.put(seeds, "plans", [plan_row("Whole")]), 3)
    Membership.beat()
    assert %{settings_error: nil, settings_version: ^version} = Directory.membership()
    for n <- 0..2, do: assert_received({:asked, ^n})
    assert [%{name: "Whole"}] = Core.list_plans()
  end

  test "an older directory, which sends none: the cell's own stay its own" do
    DirectoryNginx.cell_at(nil, fn _ -> %{} end)
    Membership.beat()
    assert %{settings_error: nil, settings_version: nil, last_error: nil} = Directory.membership()
    refute_received {:asked, _}
    assert Directory.managed_by() == nil
    assert %{name: "Mine"} = plan(%{name: "Mine"})
  end

  test "a directory that is its own cell keeps its admin's change" do
    m = Directory.membership()
    version = DirectoryNginx.cell_of(DirectoryNginx.content())
    config = Application.get_env(:qpbx, Directory)
    Application.put_env(:qpbx, Directory, Keyword.put(config, :enabled, true))
    plan(%{name: "Made meanwhile"})
    Settings.follow(m, version)
    refute_received {:asked, _}
    assert [%{name: "Made meanwhile"}] = Core.list_plans()
  end

  test "a leader that ended before it told call control: the next one tells it everything" do
    m = Directory.membership()

    content =
      Map.put(DirectoryNginx.content(), "number_classes", [prefix_row("+4490", "premium")])

    Settings.follow(m, DirectoryNginx.cell_of(content))
    Events.subscribe(Events.ConfigChanged)
    {:ok, _} = Directory.Heartbeat.init(nil)
    Membership.beat()

    for kind <- ~w(plans number_classes number_rules),
        do: assert_received({:event, %{kind: ^kind, tenant_id: nil}})

    Membership.beat()
    refute_received {:event, _}
    assert [_] = applied()
  end

  test "the version is made once for many heartbeats, and again after a change here" do
    before = Directory.settings_version()
    Repo.update_all(PlatformLimits, set: [session_hours: 3])
    assert Directory.settings_version() == before
    {:ok, _} = Core.update_platform_limits(%{api_requests_per_minute: 1000}, @actor)
    changed = Directory.settings_version()
    assert changed != before

    {:ok, _} =
      Notify.save_email_template("test", "en", %{subject: "Hi", body: "B"}, @actor)

    assert Directory.settings_version() != changed
  end

  test "why it is refused is on the cell's dashboard, and beside the cell on the directory", %{
    conn: conn
  } do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    content = Map.put(DirectoryNginx.content(), "platform_settings", %{"clock" => "36"})

    assert %{settings_error: "platform_settings: clock" <> _ = text} =
             DirectoryNginx.copy(content)

    {:ok, view, _} = live(conn, "/platform")
    assert view |> element("#settings-refused") |> render() =~ "clock"

    Membership.beat()
    assert_received {:heartbeat, %{"settings_error" => ^text}}

    [cell] = Directory.list_cells()
    Directory.settings_refused(cell, text <> "\e[2J\u202E\u2066\n")
    Application.put_env(:qpbx, Directory, enabled: true)
    out = capture_io(fn -> QPBX.Release.directory_cells() end)
    assert out =~ "settings refused: " <> text
    refute out =~ ~r/\e|\p{Cf}/u
    Directory.settings_refused(hd(Directory.list_cells()), nil)
    refute capture_io(fn -> QPBX.Release.directory_cells() end) =~ "refused"

    assert %{settings_error: nil} = DirectoryNginx.copy(Map.delete(content, "platform_settings"))
    {:ok, view, _} = live(conn, "/platform")
    refute has_element?(view, "#settings-refused")
  end

  test "only a cell with its certificate gets it" do
    conn = build_conn() |> post("/directory/settings", %{part: 0})
    assert json_response(conn, 401)["error"] == "unknown_cell"
  end

  test "with anything invalid all of it is refused, and the old copy goes on" do
    old = DirectoryNginx.content()
    good = Map.put(old, "plans", [plan_row("Good")])
    [first | others] = old["destination_classes"]

    for {wrong, says} <- [
          {Map.put(good, "number_classes", [%{"prefix" => "x", "class" => "local"}]),
           "number_classes: prefix"},
          {Map.put(good, "number_classes", [%{"prefix" => "+44", "class" => "nope"}]),
           "number_classes: class"},
          {Map.put(good, "destination_classes", [
             %{first | "home" => false, "abroad" => false}
             | Enum.map(others, &%{&1 | "home" => false})
           ]), "destination_classes"},
          {Map.put(good, "plans", [plan_row("")]), "plans: name"},
          {Map.put(good, "plans", [plan_row("A", %{"id" => "1"})]), "plans: id"},
          {Map.put(good, "plans", "x"), "plans: not a list"},
          {Map.put(good, "prices", [%{"plan_id" => Ecto.UUID.generate(), "monthly" => "1"}]),
           "billing_prices"},
          {Map.put(good, "platform_limits", %{"session_hours" => 13}),
           "platform_limits: session_hours"},
          {Map.put(good, "platform_settings", %{"clock" => "36"}), "platform_settings: clock"},
          {Map.put(good, "number_format", %{"country_code" => "0"}),
           "number_rules: country_code"},
          {Map.put(good, "email_texts", [
             %{"kind" => "setup_link", "locale" => "en", "subject" => "S", "body" => "no link"}
           ]), "email_templates: body"},
          {Map.put(good, "email_texts", [
             %{"kind" => "test", "locale" => "en", "subject" => "a\nb", "body" => "b"}
           ]), "email_templates: subject"}
        ] do
      m = DirectoryNginx.copy(wrong)
      assert m.settings_error =~ says
      assert m.settings_error_at
      refute m.settings_version
      assert DirectoryNginx.content() == old
    end

    assert applied() == []
    assert %{settings_error: nil, settings_version: "" <> _} = DirectoryNginx.copy(good)
    assert [%{name: "Good"}] = Core.list_plans()
  end

  test "what a newer directory adds is ignored, and what an older one has not stays" do
    prefix("+8816", "premium")
    old = DirectoryNginx.content()
    limits = %{"minutes_local_per_week" => 5, "minutes_local_per_day" => 6}

    row =
      plan_row("New", %{
        "max_robots" => 1,
        "features" => %{"robots" => true, "fax" => true},
        "class_minutes" => limits
      })

    texts = [
      %{"kind" => "robot", "locale" => "en", "subject" => "S", "body" => "B"},
      %{"kind" => "test", "locale" => "tlh", "subject" => "S", "body" => "B"}
    ]

    content = %{"plans" => [row], "email_texts" => texts, "robots" => [1]}

    assert %{settings_error: nil} = DirectoryNginx.copy(content)
    assert [plan] = Core.list_plans()
    assert plan.features == %{"fax" => true}
    assert plan.class_minutes == %{"minutes_local_per_day" => 6}
    now = DirectoryNginx.content()
    assert Map.drop(now, ["plans"]) == Map.drop(old, ["plans"])
  end
end
