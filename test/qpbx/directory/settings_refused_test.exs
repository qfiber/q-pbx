defmodule QPBX.Directory.SettingsRefusedTest do
  @moduledoc """
  A copy never makes a refused call allowed, an expensive number cheap, a risky class not risky or a
  billed company unbilled: all of it is refused, and says what the directory lacks.
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Core.{Numbers, Scope}
  alias QPBX.Telephony.{Admission, Fraud}
  alias QPBX.Telephony.Router.Extensions

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    Fraud.reset()
    on_exit(&Fraud.reset/0)

    {:ok, _} =
      Core.put_number_rule(@platform, %{country_code: "972", special_numbers: []}, @actor)

    seeds = DirectoryNginx.content()

    own = plan(%{name: "Own", allowed_destination_classes: ["local", "mobile", "international"]})
    %{seeds: seeds, own: own, tenant: tenant_fixture(%{plan_id: own.id})}
  end

  defp call(tenant, number) do
    rule = Core.number_rule(%Scope{kind: :tenant, tenant_id: tenant.id})
    class = Numbers.classify(number, rule, Core.telephony_platform())
    call = %{e164: number, class: class, emergency: false}

    {class,
     tenant.id |> Core.telephony_tenant() |> Admission.admit_outbound(call, "101") |> elem(0)}
  end

  # Nothing of the copy is there, and the cell's own can still be changed.
  defp refused(content, text) do
    before = DirectoryNginx.content()
    assert %{settings_error: error, settings_version: nil} = DirectoryNginx.copy(content)
    assert error =~ text
    assert DirectoryNginx.content() == before
    assert applied() == []
    assert Core.SharedSettings.changeable() == :ok
    error
  end

  test "a prefix of the cell's own the directory has not, or in another class", c do
    %{seeds: seeds, tenant: tenant} = c
    prefix("+9721900", "premium")
    prefix("+97255", "mobile")
    assert call(tenant, "+972190012345") == {"premium", :reject}
    theirs = &Map.put(seeds, "number_classes", &1)
    mobile = prefix_row("+97255", "mobile")

    refused(theirs.([mobile]), "prefixes: +9721900 is premium here and local on the directory")

    refused(
      theirs.([mobile, prefix_row("+9721900", "local")]),
      "+9721900 is premium here and local"
    )

    assert call(tenant, "+972190012345") == {"premium", :reject}

    premium = prefix_row("+9721900", "premium")
    assert %{settings_error: nil} = DirectoryNginx.copy(theirs.([premium, mobile]))
    assert call(tenant, "+972190012345") == {"premium", :reject}

    # From here on the directory's list is its admin's decision.
    assert %{settings_error: nil} = DirectoryNginx.copy(theirs.([mobile]))
    assert call(tenant, "+972190012345") == {"local", :ok}
  end

  test "a shorter prefix there that has the same class is enough", c do
    prefix("+97219001", "premium")
    row = prefix_row("+9721900", "premium")
    assert %{settings_error: nil} = DirectoryNginx.copy(Map.put(c.seeds, "number_classes", [row]))
    assert call(c.tenant, "+972190012345") == {"premium", :reject}
  end

  test "a prefix only the directory has: dearer is taken, cheaper or let through is not", c do
    theirs = &Map.put(c.seeds, "number_classes", [&1])
    refused(theirs.(prefix_row("+44", "local")), "+44 is international here and local")

    {:ok, _} =
      Core.update_plan(c.own, %{allowed_destination_classes: ["local", "premium"]}, @actor)

    assert call(c.tenant, "+88212345678") == {"international", :reject}
    refused(theirs.(prefix_row("+882", "premium")), "+882 is international here and premium")

    {:ok, _} =
      Core.update_plan(
        Core.get_plan!(c.own.id),
        %{allowed_destination_classes: ["international"]},
        @actor
      )

    assert %{settings_error: nil} = DirectoryNginx.copy(theirs.(prefix_row("+882", "premium")))
    assert call(c.tenant, "+88212345678") == {"premium", :reject}
  end

  test "thousands are counted, not named", c do
    now = DateTime.utc_now(:second)
    row = %{class: "premium", inserted_at: now, updated_at: now}
    rows = for n <- 1000..3999, do: Map.put(row, :prefix, "+9721#{n}")
    Repo.insert_all(Core.NumberClass, rows)
    seeds = Map.put(c.seeds, "number_classes", [prefix_row("+4490", "premium")])
    text = refused(seeds, "and 2995 more: list them there with the class they have here")
    assert String.length(text) < 500
  end

  test "a directory just installed: the class of numbers abroad, and what is risky", c do
    class("costly", %{position: 900, risky: true, abroad: true})
    assert call(c.tenant, "+88212345678") == {"costly", :reject}

    refused(
      c.seeds,
      "numbers of no prefix: those abroad are costly here and international on the directory"
    )

    assert call(c.tenant, "+88212345678") == {"costly", :reject}
    assert "costly" in Core.telephony_platform().risky_classes

    kinds = DirectoryNginx.content()["destination_classes"]
    calm = Enum.map(kinds, &%{&1 | "risky" => &1["risky"] and &1["key"] != "costly"})

    refused(
      Map.put(c.seeds, "destination_classes", calm),
      "classes risky here and not on the directory: costly"
    )

    same = Map.put(c.seeds, "destination_classes", kinds)
    assert %{settings_error: nil} = DirectoryNginx.copy(same)
    assert call(c.tenant, "+88212345678") == {"costly", :reject}

    # The directory's own later decision.
    assert %{settings_error: nil} =
             DirectoryNginx.copy(Map.put(c.seeds, "destination_classes", calm))

    refute "costly" in Core.telephony_platform().risky_classes
  end

  test "the order of classes, by which numbers rung at once are admitted", c do
    %{seeds: seeds, own: own} = c
    prefix("+9721900", "premium")
    prefix("+97255", "mobile")

    {:ok, _} =
      Core.update_plan(own, %{allowed_destination_classes: ["mobile", "premium"]}, @actor)

    rung = ["+972551234567", "+972190012345"]
    allow_outside(%Scope{kind: :tenant, tenant_id: c.tenant.id})

    costliest = fn ->
      tenant = Core.telephony_tenant(c.tenant.id)
      ctx = %{tenant: tenant, platform: Core.telephony_platform()}
      Extensions.outside_meta(rung, ctx).class
    end

    rows = [prefix_row("+9721900", "premium"), prefix_row("+97255", "mobile")]
    theirs = Map.put(seeds, "number_classes", rows)
    assert costliest.() == "premium"

    # The two swapped, then both at one place, where the key decides.
    at = Map.new(theirs["destination_classes"], &{&1["key"], &1["position"]})
    premium = at["premium"]
    swapped = %{"mobile" => premium, "premium" => at["mobile"]}
    refused(moved(theirs, swapped), "order of classes: ")
    assert costliest.() == "premium"

    # One only the cell has, which its plan keeps.
    class("abc", %{position: premium + 1})
    allowed = ["mobile", "premium", "abc"]
    {:ok, _} = Core.update_plan(own, %{allowed_destination_classes: allowed}, @actor)
    text = refused(moved(theirs, %{"premium" => premium + 2}), "order of classes: ")
    assert text =~ "abc is after premium here and before it on the directory"
    assert costliest.() == "premium"

    # Numbered in another way, in the same order.
    same = Map.new(at, fn {key, p} -> {key, if(p > premium, do: p + 5, else: p)} end)
    assert %{settings_error: nil} = DirectoryNginx.copy(moved(theirs, same))
    assert costliest.() == "premium"
  end

  test "classes at one place are ordered by their key, here and there", c do
    class("aaa", %{position: 500})
    class("bbb", %{position: 500})
    classes = c.seeds["destination_classes"]
    mine = &Map.merge(a_class(c.seeds), %{"key" => &1, "name" => &1, "position" => &2})

    theirs =
      &Map.put(c.seeds, "destination_classes", classes ++ [mine.("aaa", &1), mine.("bbb", &2)])

    refused(theirs.(501, 500), "bbb is after aaa here and before it on the directory")
    assert %{settings_error: nil} = DirectoryNginx.copy(theirs.(500, 501))
  end

  defp a_class(content), do: Enum.find(content["destination_classes"], &(&1["key"] == "premium"))

  defp moved(content, positions) do
    Map.update!(content, "destination_classes", fn rows ->
      for r <- rows, do: %{r | "position" => positions[r["key"]] || r["position"]}
    end)
  end

  test "a cell that follows and refuses the next copy can be changed until it takes one", c do
    # The cell's own, which the directory has too from the second copy on.
    class("costly", %{position: 900, risky: true})
    prefix("+883", "costly")
    assert %{settings_error: nil} = DirectoryNginx.copy(c.seeds)
    follows = {:error, :directory}
    assert Core.SharedSettings.changeable() == follows
    assert Directory.refusal() == nil

    row = Map.merge(a_class(c.seeds), %{"key" => "costly", "name" => "C"})
    row = Map.merge(row, %{"position" => 900, "risky" => false})
    calm = Map.update!(c.seeds, "destination_classes", &(&1 ++ [row]))
    assert %{settings_error: error} = DirectoryNginx.copy(calm)
    assert error =~ "classes risky here and not on the directory: costly"
    assert error =~ "can be changed in the cell too"
    assert Directory.refusal() == error
    assert Directory.managed_by() == nil
    assert Core.SharedSettings.changeable() == :ok

    # The directory is away: the refusal stands.
    Repo.update_all(Directory.Membership, set: [address: DirectoryNginx.closed()])
    Directory.Membership.beat()
    assert Core.SharedSettings.changeable() == :ok

    # Put right here; what else was changed meanwhile goes with the copy.
    costly = Enum.find(Core.list_destination_classes(), &(&1.key == "costly"))
    {:ok, _} = Core.update_destination_class(@platform, costly, %{risky: false}, @actor)
    {:ok, _} = Core.update_platform_limits(%{session_hours: 3}, @actor)
    assert %{settings_error: nil, settings_refused: false} = DirectoryNginx.copy(calm)
    refute Core.platform_limits().session_hours == 3
    assert Core.SharedSettings.changeable() == follows

    # Any other error leaves it closed.
    broken = %{"platform_settings" => %{"clock" => "36"}}
    assert %{settings_error: "" <> _, settings_refused: false} = DirectoryNginx.copy(broken)
    assert Core.SharedSettings.changeable() == follows
  end

  test "the version it follows, sent again after a refusal, replaces what was changed meanwhile",
       c do
    class("costly", %{position: 900, risky: true})
    prefix("+883", "costly")
    assert %{settings_error: nil} = DirectoryNginx.copy(c.seeds)
    row = Map.merge(a_class(c.seeds), %{"key" => "costly", "name" => "C"})
    calm = Map.update!(c.seeds, "destination_classes", &(&1 ++ [%{row | "risky" => false}]))
    assert %{settings_refused: true} = DirectoryNginx.copy(calm)
    {:ok, _} = Core.update_platform_limits(%{session_hours: 3}, @actor)
    assert %{settings_error: nil} = DirectoryNginx.copy(c.seeds)
    refute Core.platform_limits().session_hours == 3
  end

  test "an old email text stops nothing, and one with its link in another address is never sent",
       c do
    text = &%{"kind" => &1, "locale" => "en", "subject" => "S", "body" => &2}
    built_in = Notify.EmailTemplates.get("alert_raised", "en")
    old = "Open {url} now, or {url}."
    bad = "https://evil.example/?{acknowledge_url}"
    texts = [text.("setup_link", old), text.("alert_raised", bad)]
    content = Map.merge(c.seeds, %{"email_texts" => texts, "plans" => [plan_row("New")]})
    assert %{settings_error: nil} = DirectoryNginx.copy(content)
    assert "New" in Enum.map(Core.list_plans(), & &1.name)
    assert Notify.EmailTemplates.get("setup_link", "en").body == old
    assert Notify.EmailTemplates.get("alert_raised", "en") == built_in
    assert [%{"emails_built_in" => ["alert_raised en"]}] = applied()

    for bad <- ["x{url}", "<{url}>", "{url}@evil.example", "{url}{url}", "{url}.evil.example"] do
      DirectoryNginx.copy(Map.put(c.seeds, "email_texts", [text.("setup_link", bad)]))
      refute Notify.EmailTemplates.get("setup_link", "en").body == bad
    end
  end

  test "special numbers, which no plan's classes hold back", c do
    {:ok, _} =
      Core.put_special_numbers(@platform, %{country_code: "49", numbers: ["11X"]}, @actor)

    row = &%{"country_code" => &1, "numbers" => &2}
    theirs = &Map.put(c.seeds, "special_numbers", &1)
    refused(theirs.([row.("33", ["1X"])]), "country 49: 11X only here")
    refused(theirs.([row.("49", ["11X", "19XX"])]), "country 49: 19XX only on the directory")
    # A company of this cell dials in this country, which has none here.
    format = %{"country_code" => "972", "special_numbers" => ["1900XXXXXX"]}
    both = Map.put(theirs.([row.("49", ["11X"])]), "number_format", format)
    refused(both, "country 972: 1900XXXXXX only on the directory: make the lists alike")

    lists = [row.("33", ["1X"]), row.("49", ["11X"])]
    assert %{settings_error: nil} = DirectoryNginx.copy(theirs.(lists))
    assert Enum.map(Core.list_special_numbers(), & &1.country_code) == ["33", "49"]
  end

  describe "prices" do
    setup %{own: own} do
      currency("ILS")
      price(own, %{monthly: "99"})
      now = ~U[2026-11-10 12:00:00Z]
      Billing.Day.record(now)
      :ok
    end

    defp draft do
      {:ok, _} = Billing.Statements.draft(~D[2026-11-10], false, ~U[2026-12-05 12:00:00Z])

      for s <- Repo.all(Billing.Statement),
          do: {s.currency, Decimal.to_string(Decimal.normalize(s.total), :normal)}
    end

    defp sold(currency, prices) do
      row = plan_row("Sold")

      price = %{
        "monthly" => "20",
        "included_extensions" => 1,
        "extension_price" => "2.5",
        "included_minutes" => 0
      }

      %{
        "plans" => [row],
        "prices" => Enum.take([Map.put(price, "plan_id", row["id"])], prices),
        "platform_settings" => %{"billing_currency" => currency}
      }
    end

    test "another currency, also before the directory has a price", c do
      assert [{"ILS", _}] = drafts = draft()

      for prices <- [1, 0] do
        text =
          "the billing currency is ILS here, for plans with prices (Own), and EUR on the directory"

        refused(Map.merge(c.seeds, sold("EUR", prices)), text)
        assert draft() == drafts
      end

      assert %{settings_error: nil} = DirectoryNginx.copy(Map.merge(c.seeds, sold("ILS", 1)))
      assert Decimal.equal?(Billing.prices(c.own).monthly, 99)
      assert draft() == drafts
    end

    test "a plan of the same id there, as after leaving, with another price or none", c do
      content = Map.take(DirectoryNginx.content(), ["prices", "plans"])
      [price] = content["prices"]
      other = %{content | "prices" => [%{price | "monthly" => "5"}]}
      refused(other, "another price here than on the directory, or none there: Own")
      refused(%{content | "prices" => []}, "or none there: Own")
      assert %{settings_error: nil} = DirectoryNginx.copy(content)
      assert %{settings_error: nil} = DirectoryNginx.copy(other)
      assert Decimal.equal?(Billing.prices(c.own).monthly, 5)
    end
  end

  test "what is replaced is in the audit log as it was, a long list cut", c do
    prefix("+97255", "mobile")

    assert %{settings_error: nil} =
             DirectoryNginx.copy(
               Map.put(c.seeds, "number_classes", [prefix_row("+97255", "mobile")])
             )

    texts = [%{"kind" => "test", "locale" => "en", "subject" => "First", "body" => "B"}]
    many = for n <- 100..199, do: prefix_row("+4490#{n}", "premium")
    limits = Map.put(c.seeds["platform_limits"], "session_hours", 3)
    settings = %{c.seeds["platform_settings"] | "clock" => "12"}

    first =
      Map.merge(c.seeds, %{
        "email_texts" => texts,
        "number_classes" => many,
        "platform_limits" => limits,
        "platform_settings" => settings
      })

    assert %{settings_error: nil} = DirectoryNginx.copy(first)
    old = List.last(applied())

    assert old["old_number_classes"] == [
             %{"prefix" => "+97255", "class" => "mobile", "note" => nil}
           ]

    assert old["old_platform_limits"] == %{
             "session_hours" => c.seeds["platform_limits"]["session_hours"]
           }

    assert old["old_platform_settings"] == %{"clock" => "24"}
    refute old["old_email_texts"]

    other = [%{"kind" => "test", "locale" => "en", "subject" => "Second", "body" => "B"}]

    DirectoryNginx.copy(%{
      first
      | "email_texts" => other,
        "number_classes" => [prefix_row("+4490", "premium")]
    })

    old = List.last(applied())
    assert [%{"subject" => "First", "kind" => "test"}] = old["old_email_texts"]
    assert length(old["old_number_classes"]) == 51
    assert List.last(old["old_number_classes"]) == "and 50 more"
    assert Notify.email_template("test", "en").subject == "Second"
  end
end
