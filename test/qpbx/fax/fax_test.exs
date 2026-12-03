defmodule QPBX.FaxTest do
  @moduledoc "Receiving: the job stores the PDF, logs, emails, announces; failures; who sees what; quota; retention."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Fax}
  alias QPBX.Events.FaxReceived

  @actor {:system, "test"}

  setup do
    Application.put_env(
      :qpbx,
      QPBX.Storage,
      Keyword.merge(Application.get_env(:qpbx, QPBX.Storage, []), [])
    )

    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    user = user_fixture(t, "tenant_user")
    s = Core.scope_for(admin)

    {:ok, box} =
      Core.create_fax_box(
        s,
        %{name: "Accounts", email_recipients: ["acc@acme.test, boss@acme.test"]},
        @actor
      )

    {:ok, other} = Core.create_fax_box(s, %{name: "Legal", user_ids: [user.id]}, @actor)
    %{t: t, s: s, admin: admin, user: user, box: box, other: other}
  end

  defp tiff(name \\ nil) do
    dir = Path.join(System.tmp_dir!(), "qpbx-fax-test")
    File.mkdir_p!(dir)
    path = Path.join(dir, name || "#{Ecto.UUID.generate()}.tif")
    File.write!(path, "II*\\0 pages")
    path
  end

  defp receive_fax(c, box, extra \\ %{}) do
    {:ok, job} =
      Fax.received(
        Map.merge(
          %{
            tenant_id: c.t.id,
            box_id: box.id,
            path: tiff(),
            caller: "+97221234567",
            number: "+97239990000",
            call_id: Ecto.UUID.generate(),
            duration: 42,
            vars: %{
              "fax_success" => "1",
              "fax_result_code" => "0",
              "fax_result_text" => "OK",
              "fax_document_transferred_pages" => "3",
              "fax_remote_station_id" => "ACME HQ",
              "fax_ecm_used" => "on"
            }
          },
          extra
        )
      )

    perform_job(QPBX.Fax.ReceiveJob, job.args)
    job
  end

  test "a received fax: PDF stored, logged, emailed to each recipient, announced; the TIFF removed",
       c do
    Events.subscribe(FaxReceived)
    job = receive_fax(c, c.box)

    assert [f] = Fax.list(c.s, c.admin)

    assert %{
             status: "received",
             pages: 3,
             remote_station: "ACME HQ",
             remote_number: "+97221234567",
             ecm: true,
             duration: 42
           } = f

    assert {:ok, "%PDF-1.4 fake of " <> _} = Fax.document(c.s, c.admin, f.id)
    refute File.exists?(job.args[:path] || job.args["path"])

    assert_enqueued(
      worker: QPBX.Notify.FaxEmail,
      args: %{email: "acc@acme.test", pages: 3, box: "Accounts"}
    )

    assert_enqueued(worker: QPBX.Notify.FaxEmail, args: %{email: "boss@acme.test"})
    assert_receive {:event, %FaxReceived{status: "received", pages: 3, from: "+97221234567"}}

    # The email itself: subject and the PDF attached.
    [email_job | _] = all_enqueued(worker: QPBX.Notify.FaxEmail)
    {:ok, email} = QPBX.Notify.FaxEmail.build(email_job.args)
    assert email.subject =~ "New fax from +97221234567, 3 pages"
    assert Enum.any?(email.attachments, &(&1.content_type == "application/pdf"))

    # A retry of the same job does not log it twice.
    perform_job(QPBX.Fax.ReceiveJob, job.args)
    assert [_] = Fax.list(c.s, c.admin)
  end

  test "a failed fax (no page) is logged with FreeSWITCH's reason and no document; no email", c do
    receive_fax(c, c.box, %{
      path: nil,
      vars: %{
        "fax_success" => "0",
        "fax_result_text" => "Disconnected after permitted retries",
        "fax_document_transferred_pages" => "0"
      }
    })

    assert [
             %{
               status: "failed",
               pages: 0,
               storage_key: nil,
               result_text: "Disconnected after permitted retries"
             }
           ] = Fax.list(c.s, c.admin)

    refute_enqueued(worker: QPBX.Notify.FaxEmail)
  end

  test "a broken file: the job fails and is retried (nothing logged half-way)", c do
    {:ok, job} =
      Fax.received(%{
        tenant_id: c.t.id,
        box_id: c.box.id,
        path: tiff("bad.tif"),
        caller: "1",
        number: "2",
        call_id: Ecto.UUID.generate(),
        duration: 1,
        vars: %{"fax_document_transferred_pages" => "1"}
      })

    assert {:error, :broken} = perform_job(QPBX.Fax.ReceiveJob, job.args)
    assert [] = Fax.list(c.s, c.admin)
  end

  test "who sees what: admins every box, a user the boxes naming them; another tenant nothing",
       c do
    receive_fax(c, c.box)
    receive_fax(c, c.other)
    assert length(Fax.list(c.s, c.admin)) == 2
    user_scope = Core.scope_for(c.user)
    assert [%{fax_box_id: id}] = Fax.list(user_scope, c.user)
    assert id == c.other.id
    [mine] = Fax.list(user_scope, c.user)
    [theirs] = Fax.list(c.s, c.admin, %{"box" => c.box.id})
    assert {:ok, _} = Fax.document(user_scope, c.user, mine.id)
    assert {:error, :not_found} = Fax.document(user_scope, c.user, theirs.id)
    assert %{id: id} = Fax.get(user_scope, c.user, mine.id)
    assert id == mine.id
    assert Fax.get(user_scope, c.user, theirs.id) == nil
    assert Fax.get(user_scope, c.user, "not-an-id") == nil

    stranger = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert [] = Fax.list(stranger, user_fixture(tenant_fixture(), "tenant_admin"))
  end

  test "delete, retention, the plan's fax storage", c do
    receive_fax(c, c.box)
    [f] = Fax.list(c.s, c.admin)
    assert {:ok, _} = Fax.delete(c.s, f.id, @actor)
    assert [] = Fax.list(c.s, c.admin)

    {:ok, box} = Core.update_fax_box(c.s, c.box, %{retention_days: 30}, @actor)
    receive_fax(c, box)
    [f] = Fax.list(c.s, c.admin)

    QPBX.Repo.update_all(QPBX.Fax.Record,
      set: [
        received_at: DateTime.add(DateTime.utc_now(), -31 * 86_400) |> DateTime.truncate(:second)
      ]
    )

    assert Fax.prune() == 1
    assert [] = Fax.list(c.s, c.admin)
    _ = f

    # Storage over the plan's limit: the oldest document goes, the record stays.
    {:ok, _} = Core.update_tenant(c.t, %{limit_overrides: %{"fax_storage_gb" => 0}}, @actor)
    receive_fax(c, c.box)
    assert [%{storage_key: nil, status: "received"}] = Fax.list(c.s, c.admin)
  end

  test "a fax box: recipients tidied and checked, users must be the tenant's, a destination", c do
    {:ok, b} =
      Core.create_fax_box(c.s, %{name: "Sales", email_recipients: ["A@x.test; b@x.test"]}, @actor)

    assert b.email_recipients == ["a@x.test", "b@x.test"]

    assert {:error, cs} =
             Core.create_fax_box(c.s, %{name: "Bad", email_recipients: ["nope"]}, @actor)

    assert cs.errors[:email_recipients]
    stranger = user_fixture(tenant_fixture(), "tenant_user")
    assert {:error, cs} = Core.create_fax_box(c.s, %{name: "X", user_ids: [stranger.id]}, @actor)
    assert cs.errors[:user_ids]

    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.80"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97239990001", trunk_id: trunk.id, tenant_id: c.t.id}, @actor)

    did = Core.get_did!(c.s, did.id)

    assert {:ok, %{destination_type: "fax_box"}} =
             Core.set_did_destination(
               c.s,
               did,
               %{destination_type: "fax_box", destination_id: b.id},
               @actor
             )

    other_box =
      Core.create_fax_box(
        Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin")),
        %{name: "Theirs"},
        @actor
      )
      |> elem(1)

    assert {:error, _} =
             Core.set_did_destination(
               c.s,
               did,
               %{destination_type: "fax_box", destination_id: other_box.id},
               @actor
             )
  end
end
