defmodule QPBX.Notify.EmailTemplates do
  @moduledoc """
  The emails the platform sends, as templates a platform admin can reword per language: a
  subject and a plain text with placeholders in braces (`{name}`). A kind nobody reworded uses
  the built-in text, translated (`default/2`). The HTML part puts the text in the branded
  layout (`QPBX.Notify.EmailLayout`): logo, paragraphs, buttons, footer, the alert's colour.

  Kinds (`kinds/0`) and their placeholders (`placeholders/1`; `required/1` must stay):
  `setup_link`, `voicemail`, `fax_received`, `fax_report`, `alert_raised`, `alert_repeated`, `alert_resolved`,
  `test`.
  """
  use Gettext, backend: QPBX.Notify.Gettext
  import Ecto.Query
  alias QPBX.Notify.EmailTemplate
  alias QPBX.Repo

  @kinds ~w(setup_link voicemail fax_received fax_report alert_raised alert_repeated
             alert_resolved test)

  @placeholders %{
    "setup_link" => ~w(name url),
    "voicemail" => ~w(extension caller seconds at),
    "fax_received" => ~w(box sender pages at),
    "fax_report" => ~w(to status pages attempts reason at),
    "alert_raised" => ~w(severity title message acknowledge_url portal_url),
    "alert_repeated" => ~w(severity title message count since acknowledge_url portal_url),
    "alert_resolved" => ~w(title portal_url),
    "test" => []
  }

  @required %{"setup_link" => ~w(url)}

  def kinds, do: @kinds
  def placeholders(kind), do: Map.fetch!(@placeholders, kind)
  def required(kind), do: Map.get(@required, kind, [])

  @doc "Every kind in every language: `%{kind, locale, subject, body, edited}`."
  def list do
    saved = Map.new(Repo.all(EmailTemplate), &{{&1.kind, &1.locale}, &1})

    for kind <- @kinds, locale <- locales() do
      case saved[{kind, locale}] do
        nil -> Map.merge(default(kind, locale), %{kind: kind, locale: locale, edited: false})
        t -> %{kind: kind, locale: locale, subject: t.subject, body: t.body, edited: true}
      end
    end
  end

  @doc "The template in use for a kind and language: `%{subject, body}`."
  def get(kind, locale) when kind in @kinds do
    case Repo.get_by(EmailTemplate, kind: kind, locale: locale) do
      nil -> default(kind, locale)
      t -> %{subject: t.subject, body: t.body}
    end
  end

  @doc "Rewords a kind in a language. `{:ok, template}` or `{:error, changeset}`."
  def save(kind, locale, attrs, actor) when kind in @kinds do
    with :ok <- known_locale(locale) do
      t =
        Repo.get_by(EmailTemplate, kind: kind, locale: locale) ||
          %EmailTemplate{kind: kind, locale: locale}

      cs = t |> EmailTemplate.changeset(attrs) |> check_placeholders(kind)

      Repo.transaction(fn -> store(cs, kind, locale, actor) end)
    end
  end

  def save(_kind, _locale, _attrs, _actor), do: {:error, :not_found}

  defp store(cs, kind, locale, actor) do
    with {:ok, saved} <- Repo.insert_or_update(cs),
         {:ok, _} <-
           QPBX.Core.audit(actor, "email_template.update", nil, %{kind: kind, locale: locale}) do
      saved
    else
      {:error, e} -> Repo.rollback(e)
    end
  end

  @doc "Back to the built-in text."
  def reset(kind, locale, actor) when kind in @kinds do
    Repo.delete_all(from t in EmailTemplate, where: t.kind == ^kind and t.locale == ^locale)
    QPBX.Core.audit(actor, "email_template.reset", nil, %{kind: kind, locale: locale})
    :ok
  end

  def reset(_kind, _locale, _actor), do: {:error, :not_found}

  def change(kind, locale, attrs \\ %{}) do
    %{subject: s, body: b} = get(kind, locale)

    %EmailTemplate{kind: kind, locale: locale, subject: s, body: b}
    |> EmailTemplate.changeset(attrs)
    |> check_placeholders(kind)
  end

  @doc """
  The email for `kind` in `locale` with `values` (placeholder name => text):
  `%{subject, text, html}`. A placeholder with no value stays as written. The HTML is the
  branded layout (`QPBX.Notify.EmailLayout`). Options: `:tone` (an alert's colour), `:logo_src`
  (the portal's preview; emails carry the logo inside), `:template` (`%{subject, body}` to
  render instead of the saved one: the preview of unsaved words), `:heading` (the title in
  the email, else the subject) and `:badge` (a label above it, e.g. an alert's severity).
  """
  def render(kind, locale, values, opts \\ []) do
    %{subject: subject, body: body} = opts[:template] || get(kind, locale)
    rtl = dir(locale) == "rtl"
    values = Map.new(values, fn {k, v} -> {to_string(k), v} end)
    {tz, values} = Map.pop(values, "timezone")
    values = Map.new(values, fn {k, v} -> {k, value(k, v, rtl, tz || "Etc/UTC")} end)
    text = fill(body, values)

    layout =
      Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
        [
          dir: dir(locale),
          tone: opts[:tone] || tone(kind),
          button: button(kind),
          footer: footer(kind),
          logo_src: opts[:logo_src]
        ]
      end)

    subject = fill(subject, values)
    layout = layout ++ [heading: opts[:heading] || subject, badge: opts[:badge]]

    %{subject: subject, text: text <> "\n", html: QPBX.Notify.EmailLayout.html(text, layout)}
  end

  # A value inside a sentence keeps its own direction (Unicode FSI ... PDI) where directions
  # mix: "+44..." or a date in an Arabic email, Arabic in an English one. A link stays bare:
  # the layout turns a line that is only a link into a button. A time reads
  # "2026-12-03 08:53", not ISO 8601.
  defp value(_key, nil, _rtl, _tz), do: ""

  defp value(key, v, rtl, tz) do
    v = to_string(v)

    v =
      with "at" <- key,
           {:ok, dt, _} <- DateTime.from_iso8601(v),
           do: local(dt, tz),
           else: (_ -> v)

    cond do
      v == "" or String.match?(v, ~r{\Ahttps?://}) -> v
      rtl or String.match?(v, ~r/[\x{0590}-\x{08FF}]/u) -> "\u2068" <> v <> "\u2069"
      true -> v
    end
  end

  # A time in the tenant's zone, named: "2026-12-03 10:53 IST" (UTC when the zone is unknown).
  defp local(dt, tz) do
    case DateTime.shift_zone(dt, tz) do
      {:ok, l} -> Calendar.strftime(l, "%Y-%m-%d %H:%M ") <> l.zone_abbr
      _ -> Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
    end
  end

  defp tone("alert_resolved"), do: :ok
  defp tone("alert_" <> _), do: :warning
  defp tone(_), do: nil

  # The label of a link that stands alone in the text.
  defp button("setup_link"), do: gettext("Set up your account")
  defp button("voicemail"), do: gettext("Listen in the portal")
  defp button("fax_received"), do: gettext("See it in the portal")
  defp button(_), do: gettext("Open the portal")

  defp footer(kind), do: [why(kind), portal()]

  defp why("setup_link"),
    do: gettext("You get this email because an account was created for you.")

  defp why("voicemail"),
    do: gettext("You get this email because your mailbox sends new messages here.")

  defp why("fax_report"),
    do: gettext("You get this email because you sent this fax.")

  defp why("fax_received"),
    do: gettext("You get this email because a fax box sends its faxes here.")

  defp why("test"), do: gettext("Sent from the platform's settings page to check outgoing email.")
  defp why(_), do: gettext("You get this email because of your notification settings.")

  defp portal, do: Application.get_env(:qpbx, :portal_url, "http://localhost:4000")

  @doc "Example values for the preview."
  def sample(kind) do
    %{
      "name" => "Dana Levi",
      "url" => "https://portal.example.com/setup/abc123",
      "extension" => "101",
      "caller" => "Noa (+447700900123)",
      "seconds" => "23",
      "box" => gettext("Accounts"),
      "sender" => "+442079460123",
      "pages" => "3",
      "to" => "+442079460123",
      "status" => gettext("sent"),
      "attempts" => "1",
      "reason" => "OK",
      "at" => "2026-11-28 09:15",
      "severity" => gettext("Warning"),
      "title" => gettext("Trunk not answering"),
      "message" => gettext("The carrier has not answered for 5 minutes."),
      "count" => "3",
      "since" => "09:10",
      "acknowledge_url" => "https://portal.example.com/alerts/ack/xyz",
      "portal_url" => "https://portal.example.com"
    }
    |> Map.take(placeholders(kind))
  end

  defp fill(template, values),
    do: Regex.replace(~r/\{(\w+)\}/, template, fn whole, key -> Map.get(values, key, whole) end)

  defp check_placeholders(cs, kind) do
    text = "#{Ecto.Changeset.get_field(cs, :subject)} #{Ecto.Changeset.get_field(cs, :body)}"
    used = for [_, k] <- Regex.scan(~r/\{(\w+)\}/, text), uniq: true, do: k
    unknown = used -- placeholders(kind)
    missing = required(kind) -- used

    cs =
      if unknown == [],
        do: cs,
        else:
          Ecto.Changeset.add_error(cs, :body, "unknown placeholder: %{names}",
            names: Enum.map_join(unknown, ", ", &"{#{&1}}")
          )

    if missing == [],
      do: cs,
      else:
        Ecto.Changeset.add_error(cs, :body, "must contain %{names}",
          names: Enum.map_join(missing, ", ", &"{#{&1}}")
        )
  end

  defp known_locale(locale), do: if(locale in locales(), do: :ok, else: {:error, :not_found})
  defp locales, do: Enum.map(Application.fetch_env!(:qpbx, :locales), & &1.code)

  defp dir(locale),
    do:
      Enum.find_value(
        Application.fetch_env!(:qpbx, :locales),
        "ltr",
        &(&1.code == locale && &1.dir)
      )

  @doc "The built-in subject and text for a kind, in a language (placeholders in braces)."
  def default(kind, locale),
    do: Gettext.with_locale(QPBX.Notify.Gettext, locale, fn -> builtin(kind) end)

  defp builtin("setup_link") do
    %{
      subject: gettext("Set up your Q-PBX account"),
      body:
        Enum.join(
          [
            gettext("Hello %{name},", name: "{name}"),
            gettext(
              "An account was created for you on Q-PBX. Open this link to choose your password and set up two-factor authentication:"
            ),
            "{url}",
            gettext("The link works once and expires in 48 hours.")
          ],
          "\n\n"
        )
    }
  end

  defp builtin("voicemail") do
    %{
      subject: gettext("New voicemail from %{caller}", caller: "{caller}"),
      body:
        gettext(
          "Extension %{extension} has a new message from %{caller}, %{seconds} seconds long, left at %{at}.",
          extension: "{extension}",
          caller: "{caller}",
          seconds: "{seconds}",
          at: "{at}"
        )
    }
  end

  defp builtin("fax_received") do
    %{
      subject:
        gettext("New fax from %{sender}, %{pages} pages", sender: "{sender}", pages: "{pages}"),
      body:
        gettext(
          "Fax box %{box} received a fax from %{sender}: %{pages} pages, at %{at}. The fax is attached as a PDF.",
          box: "{box}",
          sender: "{sender}",
          pages: "{pages}",
          at: "{at}"
        )
    }
  end

  defp builtin("fax_report") do
    %{
      subject: gettext("Your fax to %{to}: %{status}", to: "{to}", status: "{status}"),
      body:
        gettext(
          "Your fax to %{to}: %{status}. Pages: %{pages}. Tries: %{attempts}. Last try at %{at}. The far end said: %{reason}.",
          to: "{to}",
          status: "{status}",
          pages: "{pages}",
          attempts: "{attempts}",
          at: "{at}",
          reason: "{reason}"
        )
    }
  end

  defp builtin("alert_raised") do
    %{
      subject: "[{severity}] {title}",
      body: Enum.join(["{message}", acknowledge(), settings()], "\n\n")
    }
  end

  defp builtin("alert_repeated") do
    %{
      subject: "[{severity}] {title}",
      body:
        Enum.join(
          [
            "{message}\n\n" <>
              gettext("%{count} more since %{time}.", count: "{count}", time: "{since}"),
            acknowledge(),
            settings()
          ],
          "\n\n"
        )
    }
  end

  defp builtin("alert_resolved") do
    %{
      subject: gettext("Back to normal: %{title}", title: "{title}"),
      body: gettext("This alert is resolved: %{title}", title: "{title}") <> "\n\n" <> settings()
    }
  end

  defp builtin("test") do
    %{
      subject: dgettext("default", "Q-PBX test email"),
      body: dgettext("default", "This is a test email from Q-PBX. Email from this server works.")
    }
  end

  defp acknowledge, do: gettext("Acknowledge: %{link}", link: "{acknowledge_url}")

  defp settings,
    do: gettext("Your notification settings are in the portal: %{url}", url: "{portal_url}")
end
