defmodule QPBX.Web.FaxPagesTest do
  @moduledoc "Fax boxes (admin), the fax inbox (admins and the users a box names), the PDF, the API."
  use QPBX.Web.ConnCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "t"}

  defp fax(t, box) do
    path = Path.join(System.tmp_dir!(), "#{Ecto.UUID.generate()}.tif")
    File.write!(path, "II*")

    {:ok, job} =
      QPBX.Fax.received(%{
        tenant_id: t.id,
        box_id: box.id,
        path: path,
        caller: "+97221234567",
        number: "+97239990000",
        call_id: Ecto.UUID.generate(),
        duration: 30,
        vars: %{
          "fax_success" => "1",
          "fax_document_transferred_pages" => "2",
          "fax_remote_station_id" => "ACME"
        }
      })

    perform_job(QPBX.Fax.ReceiveJob, job.args)
  end

  test "an admin makes a fax box; its faxes are listed, open as PDF, can be removed", %{
    conn: conn
  } do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, view, html} = live(conn, ~p"/app/fax-boxes")
    assert html =~ "does not include fax"

    view |> element("#new-box") |> render_click()

    html =
      view
      |> form("#box-form",
        box: %{
          name: "Accounts",
          email_recipients: "a@acme.test\nb@acme.test",
          retention_days: "90"
        }
      )
      |> render_submit()

    assert html =~ "Fax box Accounts saved."
    [box] = Core.list_fax_boxes(s)
    assert box.email_recipients == ["a@acme.test", "b@acme.test"] and box.retention_days == 90

    fax(t, box)
    {:ok, view, html} = live(conn, ~p"/app/faxes")
    assert html =~ "+97221234567" and html =~ "ACME" and html =~ "Accounts"
    [f] = QPBX.Fax.list(s, admin)

    resp = get(conn, ~p"/app/faxes/#{f.id}/document")
    assert response_content_type(resp, :pdf) =~ "application/pdf"
    assert resp.resp_body =~ "%PDF"

    view |> element("#fax-#{f.id} button") |> render_click()
    assert [] = QPBX.Fax.list(s, admin)
  end

  test "a user sees the faxes of the boxes that name them, nothing else", %{conn: conn} do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    s = Core.scope_for(admin)
    {conn, user} = signed_in(conn, user_fixture(t, "tenant_user"))
    {:ok, mine} = Core.create_fax_box(s, %{name: "Mine", user_ids: [user.id]}, @actor)
    {:ok, theirs} = Core.create_fax_box(s, %{name: "Theirs"}, @actor)
    fax(t, mine)
    fax(t, theirs)

    {:ok, _, html} = live(conn, ~p"/app/faxes")
    assert html =~ "Mine" and not (html =~ "Theirs")
    [other] = QPBX.Fax.list(s, admin, %{"box" => theirs.id})
    assert conn |> get(~p"/app/faxes/#{other.id}/document") |> response(404)
  end

  test "who may send by email: only on a server that takes mail; kept otherwise", %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, box} = Core.create_fax_box(s, %{name: "Out", allowed_senders: ["a@b.test"]}, @actor)
    page = ~p"/app/fax-boxes/#{box.id}"

    {:ok, view, html} = live(conn, page)
    refute html =~ "Send faxes by email"
    view |> form("#box-form", box: %{name: "Out 2"}) |> render_submit()
    assert [%{name: "Out 2", allowed_senders: ["a@b.test"]}] = Core.list_fax_boxes(s)

    old = Application.get_env(:qpbx, QPBX.Fax)
    Application.put_env(:qpbx, QPBX.Fax, Keyword.put(old, :mail_port, 2525))
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Fax, old) end)

    {:ok, view, html} = live(conn, page)
    assert html =~ "+442079460123@fax.#{t.sip_domain}"
    form = &form(view, "#box-form", box: %{allowed_senders: &1})
    assert form.("@gmail.com") |> render_submit() =~ "gmail.com is a public mail service"
    assert form.("a@b.test\n@acme.test") |> render_submit() =~ "sends by email for"
    assert [%{allowed_senders: ["a@b.test", "acme.test"]}] = Core.list_fax_boxes(s)
  end

  test "API: fax boxes and faxes", %{conn: _conn} do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"id" => id, "name" => "Sales"}} =
             api.()
             |> post("/v1/fax-boxes", %{name: "Sales", email_recipients: ["s@acme.test"]})
             |> json_response(201)

    fax(t, Core.get_fax_box!(s, id))

    assert %{"data" => [%{"id" => fid, "pages" => 2, "status" => "received"}]} =
             api.() |> get("/v1/faxes") |> json_response(200)

    refute Map.has_key?(hd(json_response(api.() |> get("/v1/faxes"), 200)["data"]), "storage_key")
    assert api.() |> get("/v1/faxes/#{fid}/document") |> response(200) =~ "%PDF"
    assert api.() |> delete("/v1/faxes/#{fid}") |> response(204)
    assert api.() |> delete("/v1/fax-boxes/#{id}") |> response(204)
  end

  # Several images at once: Sending's tests and the lab (LiveViewTest's upload client stops on
  # a second entry).
  test "sending an image: a JPEG becomes a one-page fax", %{conn: conn} do
    t = tenant_fixture()
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, @actor)
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, box} = Core.create_fax_box(s, %{name: "Out"}, @actor)

    {:ok, view, _} = live(conn, ~p"/app/faxes")
    view |> element("#compose") |> render_click()

    imgs =
      file_input(view, "#send-form", :document, [
        %{name: "p1.jpg", content: <<0xFF, 0xD8, 0xFF, "one">>, type: "image/jpeg"}
      ])

    render_upload(imgs, "p1.jpg")

    assert view |> form("#send-form", send: %{box: box.id, to: "0521234567"}) |> render_submit() =~
             "queued"

    assert [%{filename: "p1.jpg", original_key: key}] = QPBX.Fax.list(s, admin)
    assert {:ok, "%PDF-1.4 images page "} = QPBX.Storage.get(key)
  end

  test "sending: the form queues the fax and its first try; refusals in words; the API", %{
    conn: conn
  } do
    t = tenant_fixture()
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, @actor)
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, box} = Core.create_fax_box(s, %{name: "Out"}, @actor)

    {:ok, view, _} = live(conn, ~p"/app/faxes")
    view |> element("#compose") |> render_click()

    doc =
      file_input(view, "#send-form", :document, [
        %{name: "letter.pdf", content: "%PDF-1.4 page", type: "application/pdf"}
      ])

    render_upload(doc, "letter.pdf")
    html = view |> form("#send-form", send: %{box: box.id, to: "0521234567"}) |> render_submit()
    assert html =~ "Fax to +972521234567 queued"

    assert [%{direction: "out", status: "queued", filename: "letter.pdf", report_email: email}] =
             QPBX.Fax.list(s, admin)

    assert email == admin.email
    assert_enqueued(worker: QPBX.Telephony.FaxSend)

    view |> element("#compose") |> render_click()

    doc =
      file_input(view, "#send-form", :document, [
        %{name: "x.pdf", content: "not a pdf", type: "application/pdf"}
      ])

    render_upload(doc, "x.pdf")

    assert view |> form("#send-form", send: %{box: box.id, to: "0521234567"}) |> render_submit() =~
             "up to 20 JPEG or PNG images"

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)

    resp =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/pdf")
      |> post("/v1/faxes?to=0521234567&fax_box_id=#{box.id}", "%PDF-1.4 page")

    assert %{"data" => %{"status" => "queued", "remote_number" => "+972521234567"}} =
             json_response(resp, 201)

    bad =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/pdf")
      |> post("/v1/faxes?to=12&fax_box_id=#{box.id}", "%PDF-1.4")

    assert json_response(bad, 400)
  end
end
