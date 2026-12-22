defmodule QPBX.Web.Api.CSVImportTest do
  @moduledoc "/v1 CSV imports: templates, a dry run, the import, files refused, the key's kind."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  defp call(token, method, path, body \\ nil) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "text/csv")

    if body,
      do: dispatch(conn, @endpoint, method, path, body),
      else: dispatch(conn, @endpoint, method, path)
  end

  defp json(conn), do: {conn.status, Jason.decode!(conn.resp_body)}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t))
    plat = Core.scope_for(platform_admin_fixture())

    %{
      t: t,
      scope: scope,
      tok: api_token_fixture(scope, ~w(read write)),
      ptok: api_token_fixture(plat, ~w(read write))
    }
  end

  test "extensions: the template, a dry run, the import", %{tok: k, scope: scope} do
    conn = call(k, :get, "/v1/extensions/import-template")
    assert conn.status == 200
    assert hd(get_resp_header(conn, "content-type")) =~ "text/csv"
    assert conn.resp_body =~ "number,name,caller_id"

    csv = "number,name\n401,Ann\n402,\n"

    assert {200, %{"data" => %{"items" => [a, b]}}} =
             json(call(k, :post, "/v1/extensions/import", csv))

    assert {a["status"], b["status"]} == {"new", "skipped"}
    assert Core.list_extensions(scope) == []

    assert {200, %{"data" => %{"items" => [a, _]}}} =
             json(call(k, :post, "/v1/extensions/import?apply=true", csv))

    assert ["SIP login 401, new password: " <> _] = a["notes"]
    assert [%{number: "401"}] = Core.list_extensions(scope)
  end

  test "contacts: the template, the import, a second run updating by name", %{
    tok: k,
    scope: scope
  } do
    assert call(k, :get, "/v1/contacts/import-template").resp_body =~ "name,company,numbers"

    csv =
      "name,company,numbers,speed_dial\nDana,Acme,\"0501234567; 03-999-0001\",55\nBad,,123x,\n"

    assert {200, %{"data" => %{"items" => items}}} =
             json(call(k, :post, "/v1/contacts/import", csv))

    assert [%{"status" => "new"}, %{"status" => "skipped"}] = items
    assert Core.list_contacts(scope) == []

    {200, _} = json(call(k, :post, "/v1/contacts/import?apply=true", csv))

    assert [%{numbers: ["+972501234567", "+97239990001"], speed_dial: "55"}] =
             Core.list_contacts(scope)

    {200, %{"data" => %{"items" => [%{"status" => "exists"}]}}} =
      json(call(k, :post, "/v1/contacts/import?apply=true", "name,company\ndana,Other\n"))

    # The numbers column was not in the file: the numbers stay.
    assert [%{name: "dana", company: "Other", numbers: [_, _]}] = Core.list_contacts(scope)

    assert {400, _} = json(call(k, :post, "/v1/contacts/import", "company\nAcme\n"))
  end

  test "files that cannot be read, and a read-only key", %{tok: k, scope: scope} do
    assert {400, %{"error" => %{"message" => msg}}} =
             json(call(k, :post, "/v1/extensions/import", <<0xFF, 0xFE, 0x41>>))

    assert msg =~ "UTF-8"

    assert {400, %{"error" => %{"message" => msg}}} =
             json(call(k, :post, "/v1/extensions/import", "name\nAnn\n"))

    assert msg =~ "number"

    ro = api_token_fixture(scope, ~w(read))
    assert call(ro, :post, "/v1/extensions/import", "number,name\n1,A\n").status == 403
  end

  test "numbers: the platform's columns with a platform key, the tenant's with a tenant key", %{
    tok: k,
    ptok: pk,
    t: t,
    scope: scope
  } do
    assert call(pk, :get, "/v1/numbers/import-template").resp_body =~
             "number,trunk,reseller,company"

    assert call(k, :get, "/v1/numbers/import-template").resp_body =~ "number,destination_type"

    {:ok, _} =
      Core.create_trunk(
        %Core.Scope{kind: :platform},
        %{name: "carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    assert {200, %{"data" => %{"items" => [%{"status" => "new"}]}}} =
             json(
               call(
                 pk,
                 :post,
                 "/v1/numbers/import?apply=true",
                 "number,trunk,company\n039990011,carrier,#{t.slug}\n"
               )
             )

    assert [%{number: "+97239990011"}] = Core.list_dids(scope)

    assert {200, %{"data" => %{"items" => [%{"status" => "new"}]}}} =
             json(
               call(
                 k,
                 :post,
                 "/v1/numbers/import?apply=true",
                 "number,destination_type\n039990011,hangup\n"
               )
             )

    assert [%{destination_type: "hangup"}] = Core.list_dids(scope)
    assert call(pk, :post, "/v1/extensions/import", "number\n1\n").status == 403
  end
end
