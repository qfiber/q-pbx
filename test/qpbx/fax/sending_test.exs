defmodule QPBX.Fax.SendingTest do
  @moduledoc "Sending, the fax area's side: submit, prepare, outcomes, retries, the report, the page limit."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Fax}
  alias QPBX.Events.FaxSent

  @actor {:system, "test"}
  @pdf "%PDF-1.4 page one, page two"

  setup do
    t = tenant_fixture()
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, @actor)
    s = Core.scope_for(user_fixture(t, "tenant_admin"))

    {:ok, box} =
      Core.create_fax_box(s, %{name: "Accounts", retry_attempts: 2, retry_minutes: 3}, @actor)

    %{t: t, s: s, box: box}
  end

  defp submit(c, extra \\ %{}, opts \\ [report_email: "dana@acme.test", sent_by: "Dana"]) do
    Fax.submit(
      c.s,
      Map.merge(
        %{
          "to" => "0521234567",
          "fax_box_id" => c.box.id,
          "document" => @pdf,
          "filename" => "x.pdf"
        },
        extra
      ),
      @actor,
      opts
    )
  end

  test "submit: the number in E.164, the document kept, queued; refusals", c do
    assert {:ok, f} = submit(c)
    assert %{direction: "out", status: "queued", remote_number: "+972521234567", attempts: 0} = f
    assert {:ok, @pdf} = QPBX.Storage.get(f.original_key)

    assert {:error, :number} = submit(c, %{"to" => "12"})
    assert {:error, :document_type} = submit(c, %{"document" => "GIF89a"})
    assert {:error, :fax_box} = submit(c, %{"fax_box_id" => Ecto.UUID.generate()})
    assert {:ok, _} = submit(c, %{"document" => <<"II*", 0, "tiff">>})

    {:ok, _} = Core.update_plan(Core.get_plan!(c.t.plan_id), %{features: %{}}, @actor)
    assert {:error, :no_fax} = submit(c)
  end

  test "the caller ID: the box's own number, else one through a fax extension", c do
    ext = fn number, type ->
      {:ok, e} =
        Core.create_extension(
          c.s,
          %{number: number, name: "Fax", call_type: type, fax_box_id: c.box.id},
          @actor
        )

      e
    end

    did = fn number, type, id ->
      QPBX.Repo.insert!(%QPBX.Core.Did{
        number: number,
        tenant_id: c.t.id,
        destination_type: type,
        destination_id: id
      })
    end

    did.("+97221110001", "extension", ext.("101", "audio").id)
    assert {:ok, %{local_number: nil}} = submit(c)

    did.("+97221110002", "extension", ext.("102", "fax").id)
    assert {:ok, %{local_number: "+97221110002"}} = submit(c)

    did.("+97221110003", "fax_box", c.box.id)
    assert {:ok, %{local_number: "+97221110003"}} = submit(c)
  end

  test "a tenant user sends only from the boxes that name them; an admin from any", c do
    user = user_fixture(c.t, "tenant_user")
    admin = user_fixture(c.t, "tenant_admin")

    {:ok, theirs} =
      Core.create_fax_box(c.s, %{name: "Theirs", user_ids: [user.id]}, @actor)

    attrs = fn box -> %{"to" => "0521234567", "fax_box_id" => box.id, "document" => @pdf} end
    us = Core.scope_for(user)

    assert {:error, :fax_box} = Fax.submit(us, attrs.(c.box), user)
    assert {:ok, %{fax_box_id: id}} = Fax.submit(us, attrs.(theirs), user)
    assert id == theirs.id
    assert {:ok, _} = Fax.submit(Core.scope_for(admin), attrs.(c.box), admin)
  end

  test "images: JPEG and PNG become one PDF, a page each; a mix or a broken image is refused",
       c do
    jpeg = <<0xFF, 0xD8, 0xFF, 0xE0, "photo">>
    png = <<0x89, "PNG\r\n", 0x1A, "\n", "scan">>

    assert {:ok, f} = submit(c, %{"documents" => [jpeg, png, jpeg]})
    assert {:ok, "%PDF" <> _ = pdf} = QPBX.Storage.get(f.original_key)
    assert {:ok, %{pages: 3, path: path}} = Fax.prepare(f.id)
    File.rm(path)
    assert pdf =~ "images"

    assert {:ok, _} = submit(c, %{"document" => png})
    assert {:error, :document_type} = submit(c, %{"documents" => [jpeg, @pdf]})
    assert {:error, :document_type} = submit(c, %{"documents" => [jpeg <> "broken"]})
    assert {:error, :document_type} = submit(c, %{"documents" => List.duplicate(png, 21)})
    assert {:error, :document_type} = submit(c, %{"documents" => []})

    big = <<0xFF, 0xD8, 0xFF>> <> :binary.copy("x", 11 * 1024 * 1024)
    assert {:error, :too_large} = submit(c, %{"documents" => [big, big]})
  end

  test "prepare: the TIFF and its pages; the plan's monthly pages are a limit", c do
    {:ok, f} = submit(c)
    assert {:ok, %{pages: 2, to: "+972521234567", path: path}} = Fax.prepare(f.id)
    assert File.exists?(path)
    File.rm(path)

    {:ok, _} = Core.update_plan(Core.get_plan!(c.t.plan_id), %{fax_pages_per_month: 3}, @actor)
    assert :done = Fax.outcome(f.id, %{status: :sent, pages: 2})
    {:ok, f2} = submit(c)
    assert {:error, :page_limit} = Fax.prepare(f2.id)
    # Refused, nothing of it stays in the temporary folder.
    refute File.exists?(String.replace(path, f.id, f2.id))
  end

  test "outcomes: busy is tried again after the box's interval, then failed with a report; sent ends it",
       c do
    Events.subscribe(FaxSent)
    {:ok, f} = submit(c)
    assert {:retry, 180} = Fax.outcome(f.id, %{status: :busy, result_text: "USER_BUSY"})
    assert %{status: "queued", attempts: 1} = QPBX.Repo.get!(Fax.Record, f.id)
    assert :done = Fax.outcome(f.id, %{status: :busy, result_text: "USER_BUSY"})

    assert %{status: "failed", attempts: 2, result_text: "USER_BUSY"} =
             QPBX.Repo.get!(Fax.Record, f.id)

    assert_receive {:event, %FaxSent{status: "failed", attempts: 2}}

    assert_enqueued(
      worker: QPBX.Notify.FaxReportEmail,
      args: %{email: "dana@acme.test", status: "not sent", attempts: 2}
    )

    {:ok, g} = submit(c)

    assert :done =
             Fax.outcome(g.id, %{
               status: :sent,
               pages: 2,
               result_text: "OK",
               remote_station: "FAR"
             })

    assert %{status: "sent", pages: 2, remote_station: "FAR"} = QPBX.Repo.get!(Fax.Record, g.id)
    assert_receive {:event, %FaxSent{status: "sent"}}

    # Refused for good (a dial rule): no retry whatever the tries left.
    {:ok, h} = submit(c, %{}, [])
    assert :done = Fax.outcome(h.id, %{status: :refused, result_text: "dial rule: Abroad"})
    assert %{status: "failed"} = QPBX.Repo.get!(Fax.Record, h.id)
  end

  test "the report email: subject and text", c do
    {:ok, f} = submit(c)
    Fax.outcome(f.id, %{status: :sent, pages: 2, result_text: "OK"})
    [job] = all_enqueued(worker: QPBX.Notify.FaxReportEmail)
    email = QPBX.Notify.FaxReportEmail.build(job.args)
    assert email.subject == "Your fax to +972521234567: sent"
    assert email.text_body =~ "Result: received by the other side\nPages: 2\nTries: 1"
  end
end
