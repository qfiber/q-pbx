defmodule QPBX.Notify.EmailTemplatesTest do
  use QPBX.DataCase, async: true
  alias QPBX.Notify.{EmailTemplate, EmailTemplates, SetupLinkEmail}
  alias QPBX.Repo

  @actor {:system, "test"}

  test "built-in texts, translated, with the placeholders in braces" do
    assert %{subject: "Set up your {product} account", body: body} =
             EmailTemplates.get("setup_link", "en")

    assert body =~ "Hello {name}," and body =~ "\n\n{url}\n\n"
    assert %{body: ar} = EmailTemplates.get("setup_link", "ar")
    assert ar =~ "{url}" and ar != body

    for kind <- EmailTemplates.kinds(), locale <- ~w(en ar) do
      %{subject: s, body: b} = EmailTemplates.get(kind, locale)
      used = for [_, k] <- Regex.scan(~r/\{(\w+)\}/, s <> b), uniq: true, do: k

      assert used -- EmailTemplates.placeholders(kind) == [],
             "#{kind} #{locale}: #{inspect(used)}"
    end
  end

  test "a reworded email is sent as written, per language; reset brings the built-in back" do
    assert {:ok, _} =
             EmailTemplates.save(
               "setup_link",
               "en",
               %{subject: "Welcome to Acme Phones", body: "Hi {name}!\n\nStart here:\n{url}"},
               @actor
             )

    email = SetupLinkEmail.build("a@x.test", "Dana <D>", "en", "https://p.test/setup/t")
    assert email.subject == "Welcome to Acme Phones"
    assert email.text_body == "Hi Dana <D>!\n\nStart here:\nhttps://p.test/setup/t\n"
    assert email.html_body =~ "Hi Dana &lt;D&gt;!"
    # "Short label: link" is a button with that label.
    assert email.html_body =~ ~r{<a href="https://p.test/setup/t"[^>]*>Start here</a>}
    assert [%{type: :inline, cid: "qpbx-logo", content_type: "image/png"}] = email.attachments

    # Arabic is untouched.
    assert SetupLinkEmail.build("a@x.test", "D", "ar", "https://p.test/s").html_body =~
             ~s(dir="rtl")

    assert [%{edited: true}] =
             Enum.filter(EmailTemplates.list(), &(&1.kind == "setup_link" and &1.locale == "en"))

    :ok = EmailTemplates.reset("setup_link", "en", @actor)

    assert SetupLinkEmail.build("a@x.test", "D", "en", "https://p.test/s").subject ==
             "Set up your Q-PBX account"
  end

  test "a link with a one-time token stands alone on its line; an older text is still sent" do
    for %{kind: kind, locale: locale} <- EmailTemplates.list(),
        do: assert(EmailTemplates.change(kind, locale).valid?, "#{kind} #{locale}")

    for {kind, link} <- [
          {"setup_link", "{url}"},
          {"alert_raised", "{acknowledge_url}"},
          {"alert_repeated", "{acknowledge_url}"}
        ],
        {subject, body} <- [
          {"S", "Here:\nhttps://other.test/?to=#{link}"},
          {"S", "#{link}.other.test\n#{link}"},
          {"S #{link}", link}
        ] do
      assert {:error, cs} =
               EmailTemplates.save(kind, "en", %{subject: subject, body: body}, @actor)

      assert "#{link} must be alone on its line" in errors_on(cs).body
    end

    # The spaces Unicode adds end no address in the email's HTML.
    for code <- [0x85, 0xA0, 0x1680, 0x2003, 0x2028, 0x2029, 0x205F, 0x3000] do
      space = <<code::utf8>>
      body = "https://evil.test/?u=#{space}{url}"

      assert {:error, _} =
               EmailTemplates.save("setup_link", "en", %{subject: "S", body: body}, @actor)

      assert {:error, _} =
               EmailTemplates.save(
                 "setup_link",
                 "en",
                 %{subject: "S", body: space <> "{url}"},
                 @actor
               )

      old =
        Repo.insert!(%EmailTemplate{kind: "setup_link", locale: "en", subject: "S", body: body})

      assert EmailTemplates.not_used() == ["setup_link en"]
      email = SetupLinkEmail.build("a@x.test", "Dana", "en", "https://p.test/setup/t")
      refute email.html_body =~ "evil.test"
      refute email.text_body =~ "evil.test"
      Repo.delete!(old)
    end

    body = "Hi {name}, open {url} now"
    Repo.insert!(%EmailTemplate{kind: "setup_link", locale: "en", subject: "S", body: body})
    email = SetupLinkEmail.build("a@x.test", "Dana", "en", "https://p.test/setup/t")
    assert email.text_body == "Hi Dana, open https://p.test/setup/t now\n"
  end

  test "unknown placeholders, a missing required one, a two-line subject are refused" do
    assert {:error, cs} =
             EmailTemplates.save("setup_link", "en", %{subject: "Hi", body: "Hi {name}"}, @actor)

    assert "must contain {url}" in errors_on(cs).body

    assert {:error, cs} =
             EmailTemplates.save(
               "voicemail",
               "en",
               %{subject: "VM", body: "From {caler}"},
               @actor
             )

    assert "unknown placeholder: {caler}" in errors_on(cs).body

    assert {:error, cs} = EmailTemplates.save("test", "en", %{subject: "a\nb", body: "x"}, @actor)
    assert errors_on(cs)[:subject]

    assert {:error, :not_found} =
             EmailTemplates.save("test", "xx", %{subject: "a", body: "b"}, @actor)

    assert {:error, :not_found} =
             EmailTemplates.save("nope", "en", %{subject: "a", body: "b"}, @actor)
  end

  test "the branded layout: logo, a button for a lone link, the alert colour, right to left, escaped" do
    m = EmailTemplates.render("setup_link", "en", %{name: "<script>", url: "https://p.test/s"})
    assert m.html =~ ~s(src="cid:qpbx-logo")
    assert m.html =~ ~r{<a href="https://p.test/s"[^>]*>Set up your account</a>}
    assert m.html =~ "&lt;script&gt;" and not (m.html =~ "<script>")
    assert m.html =~ "an account was created for you"
    refute m.html =~ "qFiber"

    alert =
      EmailTemplates.render("alert_raised", "ar", %{title: "T", message: "M"}, tone: :danger)

    assert alert.html =~ ~s(dir="rtl") and alert.html =~ "#d64545"

    # Arabic that begins with a Latin name is still read from the right; plain English is not.
    for {title, dir} <- [{"FreeSWITCH لا يعمل", "rtl"}, {"FreeSWITCH is down", "auto"}] do
      mail = EmailTemplates.render("alert_raised", "ar", %{title: title, message: "M"}, [])
      assert mail.html =~ ~s(<h1 dir="#{dir}")
    end

    # A long sentence ending in a link stays a sentence, its link clickable.
    resolved =
      EmailTemplates.render("alert_resolved", "en", %{title: "T", portal_url: "https://p.test"})

    assert resolved.html =~
             ~s(Your notification settings are in the portal: <a href="https://p.test")

    preview = EmailTemplates.render("test", "en", %{}, logo_src: "/images/email-logo.png")
    assert preview.html =~ ~s(src="/images/email-logo.png")
  end
end
