defmodule QPBX.Fax.ByMailTest do
  @moduledoc "Faxes by email: who may, what is taken, and the SMTP session as Postfix speaks it."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Fax}
  alias QPBX.Fax.{ByMail, MailDoor}
  alias QPBX.Notify.FaxRefusedEmail

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, @actor)
    s = Core.scope_for(user_fixture(t, "tenant_admin"))

    {:ok, box} =
      Core.create_fax_box(s, %{name: "Accounts", allowed_senders: ["dana@acme.test"]}, @actor)

    %{t: t, s: s, box: box, to: "0521234567@fax.#{t.sip_domain}"}
  end

  defp mail(verdict) do
    {envelope, verdict} = Map.pop(verdict, :envelope, "dana@acme.test")
    verdict = Map.merge(%{from: "dana@acme.test", spf: true}, verdict)

    %{
      data: Jason.encode!(verdict),
      ip: "192.0.2.10",
      helo: "mx.acme.test",
      envelope: envelope
    }
  end

  defp assert_told(email, reason, detail),
    do:
      assert_enqueued(
        worker: FaxRefusedEmail,
        args: %{email: email, reason: reason, detail: detail}
      )

  defp take(c, verdict \\ %{}, to \\ nil) do
    recipients =
      for a <- List.wrap(to || c.to) do
        {:ok, r} = ByMail.recipient(a)
        r
      end

    me = self()
    ByMail.take(recipients, mail(verdict), fn id -> {:ok, send(me, {:queued, id})} end)
  end

  defp faxes(c), do: Fax.list(c.s, :tenant)

  test "recipient: the number before the @, an organization's fax domain, its plan", c do
    tid = c.t.id
    assert {:ok, %{tenant_id: ^tid, to: "+972521234567"}} = ByMail.recipient(c.to)

    assert {:ok, %{to: "+97221234567"}} =
             ByMail.recipient("+97221234567@FAX.#{String.upcase(c.t.sip_domain)}")

    assert {:ok, %{to: nil}} = ByMail.recipient("sales@fax.#{c.t.sip_domain}")
    assert {:error, "550" <> _} = ByMail.recipient("0521234567@#{c.t.sip_domain}")
    assert {:error, "550" <> _} = ByMail.recipient("0521234567@fax.nobody.test")

    {:ok, _} = Core.update_plan(Core.get_plan!(c.t.plan_id), %{features: %{}}, @actor)
    assert {:error, "550" <> _} = ByMail.recipient(c.to)
  end

  test "an allowed, proven sender's document is queued from the box, the report to them", c do
    assert :ok = take(c)
    [f] = faxes(c)
    id = f.id
    assert_received {:queued, ^id}

    assert %{
             direction: "out",
             status: "queued",
             remote_number: "+972521234567",
             filename: "a.pdf",
             sent_by: "dana@acme.test",
             report_email: "dana@acme.test"
           } = f

    assert f.fax_box_id == c.box.id
    assert {:ok, "%PDF-1.4 page"} = QPBX.Storage.get(f.original_key)
  end

  test "a sender nothing proves is refused, and told to the admins when it is an allowed one",
       c do
    Events.subscribe(Events.FaxMailForged)
    assert {:error, "550 5.7.1 Not faxed: nothing proves" <> _} = take(c, %{spf: false})

    assert_receive {:event, %Events.FaxMailForged{sender: "dana@acme.test", ip: "192.0.2.10"}}

    assert {:error, "550 5.7.1 Not faxed: nothing proves" <> _} =
             take(c, %{spf: false, from: "x@other.test"})

    refute_receive {:event, %Events.FaxMailForged{}}, 50
    assert {:error, "451" <> _} = take(c, %{spf: false, temporary: true})
    assert faxes(c) == []
  end

  test "a signature proves only the addresses it covers", c do
    assert :ok = take(c, %{spf: false, dkim_to: [c.to]})
    other = "0529999999@fax.#{c.t.sip_domain}"
    assert {:error, "550" <> _} = take(c, %{spf: false, dkim_to: [c.to]}, [c.to, other])
    assert length(faxes(c)) == 1
  end

  test "not allowed; a whole domain; the box naming the address wins", c do
    assert {:ok, :told} = take(c, %{from: "eve@acme.test"})
    assert_told("eve@acme.test", "not_allowed", "eve@acme.test")

    {:ok, all} =
      Core.create_fax_box(c.s, %{name: "A first", allowed_senders: ["@Acme.test"]}, @actor)

    assert :ok = take(c, %{from: "eve@acme.test"})
    assert :ok = take(c, %{from: "dana@acme.test"})
    assert {:ok, :told} = take(c, %{from: "eve@sub.acme.test"})

    assert Map.new(faxes(c), &{&1.sent_by, &1.fax_box_id}) ==
             %{"eve@acme.test" => all.id, "dana@acme.test" => c.box.id}
  end

  test "the same message again is not a second fax; another number is", c do
    assert :ok = take(c)
    assert :ok = take(c)
    assert :ok = take(c, %{}, [c.to, "0529999999@fax.#{c.t.sip_domain}"])

    assert Enum.sort(Enum.map(faxes(c), & &1.remote_number)) == [
             "+972521234567",
             "+972529999999"
           ]
  end

  test "the same message is not faxed again once its fax is gone; forgotten after the signature's days",
       c do
    signed = %{spf: false, dkim_to: [c.to]}
    assert :ok = take(c, signed)
    Repo.delete_all(Fax.Record)
    assert :ok = take(c, signed)
    assert faxes(c) == []

    age =
      &Repo.update_all(Fax.MailSeen,
        set: [inserted_at: DateTime.add(DateTime.utc_now(:second), &1, :day)]
      )

    age.(-10)
    Fax.prune()
    assert Repo.aggregate(Fax.MailSeen, :count) == 1
    age.(-12)
    Fax.prune()
    assert Repo.aggregate(Fax.MailSeen, :count) == 0
  end

  test "an address allowed by itself: SPF needs the same envelope sender, a signature does not",
       c do
    other = %{envelope: "mallory@acme.test"}
    assert {:error, "550" <> _} = take(c, other)
    assert faxes(c) == []
    assert {:error, "451" <> _} = take(c, Map.put(other, :temporary, true))
    assert :ok = take(c, Map.put(other, :dkim_to, [c.to]))
    assert :ok = take(c, %{envelope: "Dana@Acme.test", message_id: "<2@acme.test>"})

    # The whole domain allowed: who in it wrote it does not matter.
    {:ok, _} =
      Core.create_fax_box(c.s, %{name: "All", allowed_senders: ["@acme.test"]}, @actor)

    assert :ok = take(c, Map.put(other, :message_id, "<3@acme.test>"))
    assert length(faxes(c)) == 3
  end

  test "a message that stops the check counts against who brought it, the server's failures do not",
       c do
    refused = fn ->
      Repo.aggregate(from(e in Fax.MailGuard.Entry, where: e.outcome == "refused"), :count)
    end

    assert {:error, "451" <> _} = take(c, %{crash: "boom", code: 1})
    assert refused.() == 0
    assert {:error, "451" <> _} = take(c, %{crash: "", code: 124})
    assert {:error, "451" <> _} = take(c, %{crash: "", code: 139})
    assert refused.() == 2
  end

  test "documents: none, one that cannot be faxed, two PDFs; nothing is queued", c do
    assert {:ok, :told} = take(c, %{files: []})
    assert_told("dana@acme.test", "no_file", nil)
    assert {:ok, :told} = take(c, %{other: ["a.docx"]})
    assert_told("dana@acme.test", "file_type", "a.docx")
    pdf = ["a.pdf", "%PDF-1.4"]
    assert {:ok, :told} = take(c, %{files: [pdf, pdf]})
    assert_told("dana@acme.test", "documents", nil)
    assert {:error, "554 5.6.0 Not faxed: no From"} = take(c, %{refused: "no From"})
    assert {:error, "451" <> _} = take(c, %{crash: "boom"})
    assert faxes(c) == []
  end

  test "too many in an hour: asked to wait", c do
    to = for n <- 1..20, do: "05212345#{n + 10}@fax.#{c.t.sip_domain}"
    assert :ok = take(c, %{}, to)
    assert {:error, "452" <> _} = take(c, %{message_id: "<2@acme.test>"}, to)
  end

  test "the company's own limits; a message over one by itself is refused for good", c do
    {:ok, _} = Core.save_call_settings(c.s, %{fax_mail_sender_per_hour: 1}, @actor)
    other = "0529999999@fax.#{c.t.sip_domain}"
    assert {:ok, :told} = take(c, %{}, [c.to, other])
    assert_told("dana@acme.test", "recipients", nil)
    assert :ok = take(c)
    assert {:error, "452" <> _} = take(c, %{message_id: "<2@acme.test>"}, [other])
  end

  test "an address without a number: nothing of the message is faxed, the sender is told", c do
    bad = "sales@fax.#{c.t.sip_domain}"
    assert {:ok, :told} = take(c, %{}, [c.to, bad])
    assert_told("dana@acme.test", "number", bad)
    assert faxes(c) == []
  end

  test "told a few times a day; a machine, or a stranger's domain past its share, only refused",
       c do
    {:ok, _} = Fax.update_mail_settings(%{replies_per_day: 2}, @actor)
    assert {:error, "554" <> _} = take(c, %{files: [], automatic: true})
    for _ <- 1..2, do: assert({:ok, :told} = take(c, %{files: []}))
    assert {:error, "554 5.6.0 Not faxed: attach" <> _} = take(c, %{files: []})

    for n <- 1..2, do: assert({:ok, :told} = take(c, %{from: "x#{n}@other.test"}))
    assert {:error, "550 5.7.1 Not faxed: x3@other.test" <> _} = take(c, %{from: "x3@other.test"})
    assert length(all_enqueued(worker: FaxRefusedEmail)) == 4
  end

  describe "who keeps being refused" do
    setup do
      {:ok, _} = Fax.update_mail_settings(%{refusals_per_hour: 3, block_minutes: 10}, @actor)
      :ok
    end

    defp blocked do
      for e <- QPBX.Firewall.list_entries(level: "platform"),
          e.kind == "block",
          do: {e.cidr, e.scope}
    end

    test "is blocked for mail only; an allowed sender's own mistakes are no reason", c do
      for _ <- 1..4, do: take(c, %{files: []})
      for _ <- 1..2, do: take(c, %{spf: false})
      assert blocked() == []
      ByMail.unknown_recipient("192.0.2.10")
      assert blocked() == [{"192.0.2.10", "mail"}]
      QPBX.Firewall.sync_status()
    end

    test "never an address that brought a fax today, nor when blocking is off", c do
      :ok = take(c)
      for _ <- 1..5, do: take(c, %{spf: false})
      assert blocked() == []
      {:ok, _} = Fax.update_mail_settings(%{refusals_per_hour: 0}, @actor)
      for _ <- 1..5, do: ByMail.unknown_recipient("198.51.100.7")
      assert blocked() == []
    end
  end

  test "the email: why, in the company's language, not answerable by a machine", c do
    take(c, %{other: ["<b>.docx"]})
    [%{args: args}] = all_enqueued(worker: FaxRefusedEmail)
    email = FaxRefusedEmail.build(args)
    assert email.subject == "Not faxed: #{c.to}"
    assert email.text_body =~ "“<b>.docx” cannot be faxed"
    assert email.html_body =~ "&lt;b&gt;.docx"
    assert email.headers["Auto-Submitted"] == "auto-replied"
    assert email.to == [{"", "dana@acme.test"}]

    for r <- ~w(not_allowed number file_type no_file documents too_large recipients) do
      ar = FaxRefusedEmail.build(%{args | "reason" => r, "detail" => "x", "locale" => "ar"})
      assert ar.subject =~ ~r/\p{Arabic}/u
      refute ar.text_body == email.text_body
    end
  end

  test "a platform admin rewords it", c do
    words = %{subject: "No fax", body: "Ask for {address}"}
    {:ok, _} = QPBX.Notify.save_email_template("fax_refused_not_allowed", "en", words, @actor)
    take(c, %{from: "eve@acme.test"})
    [%{args: args}] = all_enqueued(worker: FaxRefusedEmail)

    assert %{subject: "No fax", text_body: "Ask for eve@acme.test\n"} =
             FaxRefusedEmail.build(args)
  end

  test "allowed senders: addresses and domains, never a public mail service", c do
    save = &Core.update_fax_box(c.s, c.box, %{allowed_senders: &1}, @actor)

    assert {:ok, %{allowed_senders: ["a@b.test", "acme.co.il"]}} =
             save.(["A@b.test, @acme.co.il", "acme.co.il"])

    assert {:ok, %{allowed_senders: ["dana@gmail.com"]}} = save.(["dana@gmail.com"])
    assert {:error, cs} = save.(["@gmail.com"])

    assert errors_on(cs).allowed_senders ==
             ["gmail.com is a public mail service: list the addresses instead"]

    assert {:error, _} = save.(["nobody"])
    assert {:error, _} = save.(["com"])
  end

  describe "the SMTP session" do
    setup c do
      old = Application.get_env(:qpbx, Fax)
      Application.put_env(:qpbx, Fax, Keyword.put(old, :mail_port, 0))
      on_exit(fn -> Application.put_env(:qpbx, Fax, old) end)
      me = self()
      queue = fn id -> {:ok, send(me, {:queued, id})} end
      start_supervised!(MailDoor.child_spec(queue: queue))
      port = :ranch.get_port(MailDoor)

      {:ok, sock} =
        :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false, packet: :line])

      {:ok, "220" <> _} = :gen_tcp.recv(sock, 0, 5000)
      Map.put(c, :sock, sock)
    end

    defp say(sock, line) do
      :ok = :gen_tcp.send(sock, line <> "\r\n")
      reply(sock)
    end

    defp reply(sock) do
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, <<_::binary-size(3), "-", _::binary>> = line} -> line <> reply(sock)
        {:ok, line} -> line
      end
    end

    test "as Postfix speaks it: queued, and refused while connected", c do
      ehlo = say(c.sock, "EHLO portal.test")
      assert ehlo =~ "XFORWARD NAME ADDR" and ehlo =~ "SIZE 14000000"
      refute ehlo =~ "SMTPUTF8"

      # Without the sending server's address there is nothing to check.
      send_mail(c, %{spf: true}, "451")

      "250" <> _ = say(c.sock, "XFORWARD NAME=mx.acme.test ADDR=IPV6:2001:db8::1 PORT=4711")
      "250" <> _ = say(c.sock, "XFORWARD PROTO=ESMTP HELO=mx.acme.test SOURCE=REMOTE")
      send_mail(c, %{spf: true}, "250 2.0.0 Fax queued")
      assert_received {:queued, _}
      send_mail(c, %{spf: false}, "550 5.7.1")

      other = tenant_fixture()
      plan = Core.get_plan!(other.plan_id)
      {:ok, _} = Core.update_plan(plan, %{features: %{"fax" => true}}, @actor)
      "250" <> _ = say(c.sock, "MAIL FROM:<dana@acme.test> SIZE=100 BODY=8BITMIME")
      "250" <> _ = say(c.sock, "RCPT TO:<#{c.to}>")
      "452 4.5.3" <> _ = say(c.sock, "RCPT TO:<0521234567@fax.#{other.sip_domain}>")
      "550 5.1.1" <> _ = say(c.sock, "RCPT TO:<postmaster@fax.nobody.test>")
      "250" <> _ = say(c.sock, "RSET")
      "552" <> _ = say(c.sock, "MAIL FROM:<dana@acme.test> SIZE=99000000")
    end

    defp send_mail(c, verdict, answer) do
      "250" <> _ = say(c.sock, "MAIL FROM:<dana@acme.test> SIZE=100 BODY=8BITMIME")
      "250" <> _ = say(c.sock, "RCPT TO:<#{c.to}>")
      "354" <> _ = say(c.sock, "DATA")
      assert say(c.sock, mail(verdict).data <> "\r\n.") =~ answer
    end
  end
end
