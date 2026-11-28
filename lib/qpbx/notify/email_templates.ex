defmodule QPBX.Notify.EmailTemplates do
  @moduledoc """
  The emails the platform sends, as templates a platform admin can reword per language: a
  subject and a plain text with placeholders in braces (`{name}`). A kind nobody reworded uses
  the built-in text, translated (`default/2`). The HTML part is made from the text: escaped,
  paragraphs by blank lines, links clickable, right to left for such languages.

  Kinds (`kinds/0`) and their placeholders (`placeholders/1`; `required/1` must stay):
  `setup_link`, `voicemail`, `alert_raised`, `alert_repeated`, `alert_resolved`, `test`.
  """
  use Gettext, backend: QPBX.Notify.Gettext
  import Ecto.Query
  alias QPBX.Notify.EmailTemplate
  alias QPBX.Repo

  @kinds ~w(setup_link voicemail alert_raised alert_repeated alert_resolved test)

  @placeholders %{
    "setup_link" => ~w(name url),
    "voicemail" => ~w(extension caller seconds at),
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
  `%{subject, text, html}`. A placeholder with no value stays as written.
  """
  # sobelow_skip ["XSS.HTML"]
  # An email body, not a page: the text is escaped in html/2; dir is "ltr" or "rtl" from config.
  def render(kind, locale, values) do
    %{subject: subject, body: body} = get(kind, locale)
    values = Map.new(values, fn {k, v} -> {to_string(k), to_string(v || "")} end)
    text = fill(body, values)

    %{
      subject: fill(subject, values),
      text: text <> "\n",
      html: html(text, dir(locale))
    }
  end

  @doc "Example values for the preview."
  def sample(kind) do
    %{
      "name" => "Dana Levi",
      "url" => "https://portal.example.com/setup/abc123",
      "extension" => "101",
      "caller" => "Noa (+972501234567)",
      "seconds" => "23",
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

  defp html(text, dir) do
    paragraphs =
      text
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.map_join("", fn p ->
        inner =
          p
          |> Phoenix.HTML.html_escape()
          |> Phoenix.HTML.safe_to_string()
          |> String.replace(~r{https?://[^\s<]+}, &~s(<a href="#{&1}">#{&1}</a>))
          |> String.replace("\n", "<br>")

        "<p>" <> inner <> "</p>"
      end)

    ~s(<div dir="#{dir}">#{paragraphs}</div>)
  end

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
          "Extension %{extension} has a new message from %{caller}, %{seconds} seconds long, left at %{at} (UTC).",
          extension: "{extension}",
          caller: "{caller}",
          seconds: "{seconds}",
          at: "{at}"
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
              gettext("%{count} more since %{time} (UTC).", count: "{count}", time: "{since}"),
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
