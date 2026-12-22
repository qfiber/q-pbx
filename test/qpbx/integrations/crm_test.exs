defmodule QPBX.Integrations.CrmTest do
  @moduledoc """
  HubSpot links (`QPBX.Integrations.Crm`) against a fake HubSpot on 127.0.0.1: the key checked
  when saved, outside calls queued and logged on the caller's contact (or without one), a
  refused key or a call failing every try pausing the connection and raising its alert, saving
  again resuming it. Requests are HubSpot's API as documented; not yet tried with a real account.
  """
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Integrations}
  alias QPBX.Events.{CallRecorded, CrmStatusChanged}
  alias QPBX.Integrations.Crm
  alias QPBX.Integrations.Crm.{Call, HubSpot, Worker}
  alias QPBX.Notify.Sources

  @actor {:system, "test"}

  setup do
    test = self()
    {:ok, answers} = Agent.start_link(fn -> %{} end)

    base =
      QPBX.HttpsReceiver.start(fn conn, body ->
        send(test, {:hubspot, conn.method, conn.request_path, Map.new(conn.req_headers), body})
        Agent.get(answers, &Map.get(&1, conn.request_path, {200, ~s({"results": []})}))
      end)

    old = Application.get_env(:qpbx, HubSpot)
    Application.put_env(:qpbx, HubSpot, base: base)
    on_exit(fn -> Application.put_env(:qpbx, HubSpot, old || []) end)

    t = tenant_fixture()
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"crm" => true}}, @actor)
    scope = Core.scope_for(user_fixture(t))

    answer = fn path, status, body ->
      Agent.update(answers, &Map.put(&1, path, {status, body}))
    end

    %{t: t, scope: scope, answer: answer}
  end

  @contacts "/crm/v3/objects/contacts"
  @search "/crm/v3/objects/contacts/search"
  @calls "/crm/v3/objects/calls"

  defp recorded(t, attrs \\ %{}) do
    struct!(
      %CallRecorded{
        tenant_id: t.id,
        call_id: Ecto.UUID.generate(),
        direction: "inbound",
        caller_number: "+97235551234",
        destination: "+97239990000",
        started_at: ~U[2026-12-22 08:00:00Z],
        billsec: 42,
        disposition: "answered"
      },
      attrs
    )
  end

  defp connect(scope) do
    {:ok, c} = Integrations.put_crm(scope, "hubspot", %{"token" => "pat-eu1-good"}, @actor)
    assert_receive {:hubspot, "GET", @contacts, %{"authorization" => "Bearer pat-eu1-good"}, _}
    c
  end

  test "the national numbers HubSpot may hold" do
    assert HubSpot.national("+97235551234") == ["35551234"]
    assert HubSpot.national("+12125550100") == ["2125550100"]
    assert HubSpot.national("+2348012345678") == ["348012345678", "48012345678", "8012345678"]
  end

  test "the key is checked when saved, needs the plan, and is never in the audit", %{
    t: t,
    scope: scope,
    answer: answer
  } do
    answer.(@contacts, 401, ~s({"message": "Authentication credentials not found."}))

    assert {:error, cs} = Integrations.put_crm(scope, "hubspot", %{"token" => "bad"}, @actor)
    assert errors_on(cs).token == ["was refused: HTTP 401: Authentication credentials not found."]
    assert Integrations.get_crm(scope, "hubspot") == nil

    answer.(@contacts, 200, ~s({"results": []}))
    c = connect(scope)
    assert c.token == "pat-eu1-good" and c.enabled
    assert Integrations.test_crm(scope, "hubspot") == :ok

    entry = Repo.get_by!(QPBX.Core.AuditLog, action: "crm.create", tenant_id: t.id)
    assert entry.changes["key_changed"] == true
    refute inspect(entry.changes) =~ "pat-eu1"

    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{}}, @actor)

    assert Integrations.put_crm(scope, "hubspot", %{"enabled" => false}, @actor) ==
             {:error, :not_in_plan}
  end

  test "an outside call is logged on the caller's contact", %{t: t, scope: scope, answer: answer} do
    c = connect(scope)
    answer.(@search, 200, ~s({"results": [{"id": "501"}]}))
    answer.(@calls, 201, ~s({"id": "9001"}))

    e = recorded(t)
    Crm.dispatch(e)
    Crm.dispatch(e)
    Crm.dispatch(recorded(t, %{direction: "internal"}))

    assert [%Call{status: "pending"} = call] = Integrations.crm_calls(scope, c)
    assert [%{args: %{"call_id" => id}}] = all_enqueued(worker: Worker)
    assert id == call.id
    assert :ok = perform_job(Worker, %{"call_id" => call.id})

    assert_receive {:hubspot, "POST", @search, _, search}
    groups = Jason.decode!(search)["filterGroups"]

    assert [
             %{
               "filters" => [
                 %{
                   "propertyName" => "hs_searchable_calculated_phone_number",
                   "operator" => "IN",
                   "values" => ["35551234"]
                 }
               ]
             },
             %{"filters" => [%{"propertyName" => "hs_searchable_calculated_mobile_number"}]}
           ] = groups

    assert_receive {:hubspot, "POST", @calls, _, body}
    %{"properties" => p, "associations" => [a]} = Jason.decode!(body)

    assert p["hs_call_direction"] == "INBOUND" and p["hs_call_status"] == "COMPLETED"
    assert p["hs_call_duration"] == "42000" and p["hs_timestamp"] == "2026-12-22T08:00:00Z"
    assert p["hs_call_from_number"] == "+97235551234" and p["hs_call_to_number"] == "+97239990000"
    assert p["hs_call_body"] =~ "/app/calls/#{e.call_id}"

    assert a == %{
             "to" => %{"id" => "501"},
             "types" => [
               %{"associationCategory" => "HUBSPOT_DEFINED", "associationTypeId" => 194}
             ]
           }

    assert [%Call{status: "logged", contact_id: "501", crm_id: "9001"}] =
             Integrations.crm_calls(scope, c)

    assert Integrations.get_crm(scope, "hubspot").last_ok_at
  end

  test "a number HubSpot does not know is logged without a contact", %{
    t: t,
    scope: scope,
    answer: answer
  } do
    c = connect(scope)
    answer.(@calls, 201, ~s({"id": "9002"}))

    Crm.dispatch(
      recorded(t, %{
        direction: "outbound",
        caller_number: "201",
        destination: "+12125550100",
        disposition: "no_answer",
        billsec: 0
      })
    )

    [call] = Integrations.crm_calls(scope, c)
    assert :ok = perform_job(Worker, %{"call_id" => call.id})

    assert_receive {:hubspot, "POST", @calls, _, body}
    %{"properties" => p, "associations" => []} = Jason.decode!(body)
    assert p["hs_call_direction"] == "OUTBOUND" and p["hs_call_status"] == "NO_ANSWER"
    assert p["hs_call_to_number"] == "+12125550100"
    assert [%Call{status: "logged", contact_id: nil}] = Integrations.crm_calls(scope, c)
  end

  test "a refused key pauses the connection with an alert; saving it again resumes it", %{
    t: t,
    scope: scope,
    answer: answer
  } do
    c = connect(scope)
    Events.subscribe(CrmStatusChanged)
    answer.(@search, 401, ~s({"message": "The key was expired"}))
    Crm.dispatch(recorded(t))
    [call] = Integrations.crm_calls(scope, c)
    assert {:cancel, :unauthorized} = perform_job(Worker, %{"call_id" => call.id})

    assert_receive {:event,
                    %CrmStatusChanged{status: "paused", reason: "HTTP 401: The key was expired"} =
                      ev}

    assert [{:raise, %{kind: "crm_paused", key: "crm:hubspot"}}] = Sources.actions(ev)
    assert Integrations.get_crm(scope, "hubspot").paused_at
    assert [%Call{status: "failed"}] = Integrations.crm_calls(scope, c)

    Crm.dispatch(recorded(t))
    assert length(Integrations.crm_calls(scope, c)) == 1

    {:ok, c} = Integrations.put_crm(scope, "hubspot", %{"enabled" => true}, @actor)
    assert c.paused_at == nil
    assert_receive {:event, %CrmStatusChanged{status: "working"} = ev}
    assert [{:resolve, _, "crm:hubspot"}] = Sources.actions(ev)
  end

  test "a request HubSpot refuses fails that call only; HubSpot down through every try pauses", %{
    t: t,
    scope: scope,
    answer: answer
  } do
    c = connect(scope)
    answer.(@calls, 400, ~s({"message": "Property values were not valid"}))
    Crm.dispatch(recorded(t))
    [call] = Integrations.crm_calls(scope, c)
    assert {:cancel, :refused} = perform_job(Worker, %{"call_id" => call.id})
    assert Integrations.get_crm(scope, "hubspot").paused_at == nil

    answer.(@search, 503, "down")
    Crm.dispatch(recorded(t))
    call = scope |> Integrations.crm_calls(c) |> Enum.find(&(&1.status == "pending"))
    assert {:error, "HTTP 503"} = perform_job(Worker, %{"call_id" => call.id})
    assert Repo.get(Call, call.id).status == "pending"

    assert {:cancel, :gave_up} = perform_job(Worker, %{"call_id" => call.id}, attempt: 10)
    assert Repo.get(Call, call.id).status == "failed"
    assert Integrations.get_crm(scope, "hubspot").last_error == "HTTP 503"
  end
end
