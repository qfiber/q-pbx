defmodule QPBX.Notify.EmailTemplates do
  @moduledoc """
  The emails the platform sends, as templates a platform admin can reword per language: a
  subject and a plain text with placeholders in braces (`{name}`). A kind nobody reworded uses
  the built-in text, translated (`default/2`). The HTML part puts the text in the branded
  layout (`QPBX.Notify.EmailLayout`): logo, paragraphs, buttons, footer, the alert's colour.

  Kinds (`kinds/0`) and their placeholders (`placeholders/1`; `required/1` must stay):
  `setup_link`, `setup_link_moved`, `voicemail`, `fax_received`, `fax_report`, `fax_refused_*`, `alert_raised`,
  `alert_repeated`, `alert_resolved`, `test`.
  """
  use Gettext, backend: QPBX.Notify.Gettext
  import Ecto.Query
  alias QPBX.Core.{DateStyle, SharedSettings}
  alias QPBX.Notify.{EmailLayout, EmailTemplate, EmailTexts}
  alias QPBX.Repo

  # One email for each reason a message to a fax address was not faxed, so that all its words can
  # be changed (`QPBX.Fax.ByMail` names the reason).
  @fax_refused ~w(not_allowed number file_type no_file documents too_large recipients)
               |> Enum.map(&("fax_refused_" <> &1))

  @kinds ~w(setup_link setup_link_moved voicemail fax_received fax_report) ++
           @fax_refused ++ ~w(alert_raised alert_repeated
             alert_resolved test)

  @placeholders Map.merge(Map.new(@fax_refused, &{&1, ~w(to)}), %{
                  "fax_refused_not_allowed" => ~w(to address),
                  "fax_refused_number" => ~w(to address),
                  "fax_refused_file_type" => ~w(to file),
                  "setup_link" => ~w(name url),
                  "setup_link_moved" => ~w(name url),
                  "voicemail" => ~w(extension caller seconds at),
                  "fax_received" => ~w(box sender pages at),
                  "fax_report" => ~w(to status pages attempts reason at),
                  "alert_raised" => ~w(severity title message acknowledge_url portal_url),
                  "alert_repeated" =>
                    ~w(severity title message count since acknowledge_url portal_url),
                  "alert_resolved" => ~w(title portal_url),
                  "test" => []
                })

  @required %{"setup_link" => ~w(url), "setup_link_moved" => ~w(url)}
  # Links that carry a one-time token: nothing beside one on its line could make it part of another address.
  @secret_links %{
    "setup_link" => "url",
    "setup_link_moved" => "url",
    "alert_raised" => "acknowledge_url",
    "alert_repeated" => "acknowledge_url"
  }

  def kinds, do: @kinds
  def placeholders(kind), do: Map.fetch!(@placeholders, kind) ++ ["product"]
  def required(kind), do: Map.get(@required, kind, [])

  @doc "Every kind in every language: `%{kind, locale, subject, body, edited}`."
  def list do
    saved = Map.new(Repo.all(EmailTemplate), &{{&1.kind, &1.locale}, &1})

    for kind <- @kinds, locale <- locales() do
      case saved[{kind, locale}] do
        nil -> Map.merge(default(kind, locale), %{kind: kind, locale: locale, edited: false})
        t -> Map.merge(in_use(t), %{kind: kind, locale: locale, edited: true})
      end
    end
  end

  @doc "The template in use for a kind and language: `%{subject, body}`."
  def get(kind, locale) when kind in @kinds do
    case Repo.get_by(EmailTemplate, kind: kind, locale: locale) do
      nil -> default(kind, locale)
      t -> in_use(t)
    end
  end

  # Never sent, however it was saved or copied: a token that goes to another address.
  defp in_use(t) do
    if link_inside_address?(t),
      do: default(t.kind, t.locale),
      else: %{subject: t.subject, body: t.body}
  end

  @doc "Reworded emails sent with the built-in text, since theirs has a one-time link in another address."
  @spec not_used() :: [String.t()]
  def not_used do
    for t <- Repo.all(from t in EmailTemplate, order_by: [t.kind, t.locale]),
        link_inside_address?(t),
        do: "#{t.kind} #{t.locale}"
  end

  # Only what ends an address in the email layout too: it joins what a Unicode space parts.
  @spaces [" ", "\t", "\r", "\n"]

  # An older text may have the link in a sentence: then only what ends one may touch it.
  defp link_inside_address?(%{kind: kind} = t) when is_map_key(@secret_links, kind) do
    link = "{#{@secret_links[kind]}}"

    "#{t.subject} #{t.body}"
    |> String.split(@spaces)
    |> Enum.any?(&(String.contains?(&1, link) and not alone?(&1, link)))
  end

  defp link_inside_address?(_), do: false

  defp alone?(word, link),
    do:
      String.starts_with?(word, link) and
        String.replace_prefix(word, link, "") =~ ~r/\A[.,;:!?)،؛؟]*\z/u

  @doc "Rewords a kind in a language. `{:ok, template}` or `{:error, changeset}`."
  def save(kind, locale, attrs, actor) when kind in @kinds do
    with :ok <- known_locale(locale), :ok <- SharedSettings.changeable() do
      t =
        Repo.get_by(EmailTemplate, kind: kind, locale: locale) ||
          %EmailTemplate{kind: kind, locale: locale}

      cs = t |> checked(attrs) |> check_link(kind)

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
    with :ok <- SharedSettings.changeable() do
      Repo.delete_all(from t in EmailTemplate, where: t.kind == ^kind and t.locale == ^locale)
      QPBX.Core.audit(actor, "email_template.reset", nil, %{kind: kind, locale: locale})
      :ok
    end
  end

  def reset(_kind, _locale, _actor), do: {:error, :not_found}

  def change(kind, locale, attrs \\ %{}) do
    %{subject: s, body: b} = get(kind, locale)

    %EmailTemplate{kind: kind, locale: locale, subject: s, body: b}
    |> checked(attrs)
    |> check_link(kind)
  end

  defp checked(t, attrs), do: t |> EmailTemplate.changeset(attrs) |> check_placeholders(t.kind)

  @doc "The reworded emails, for the cells of a directory (`QPBX.Core.SharedSettings`)."
  def shared do
    texts = SharedSettings.rows(EmailTemplate, [:kind, :locale])
    %{"email_texts" => Enum.filter(texts, &known?(&1.kind, &1.locale))}
  end

  @doc "Writes the directory's over this cell's, in the caller's transaction; an email or language unknown here is left out."
  def apply_shared(%{"email_texts" => rows}) when is_list(rows) do
    rows = Enum.reject(rows, &(is_map(&1) and not known?(&1["kind"], &1["locale"])))
    key = [:kind, :locale]

    SharedSettings.changed(&shared/0, fn ->
      with :ok <- SharedSettings.drop(EmailTemplate, key, rows) do
        new = &%EmailTemplate{kind: &1["kind"], locale: &1["locale"]}
        SharedSettings.write(EmailTemplate, key, rows, &checked/2, new)
      end
    end)
  end

  def apply_shared(%{"email_texts" => _}), do: {:error, "email_templates: not a list of records"}
  def apply_shared(_), do: {:ok, %{}}

  @doc "The copied ones are the cell's own from here on (`QPBX.Core.SharedSettings.own/0`)."
  def own do
    Repo.update_all(EmailTemplate, set: [from_directory: false])
    :ok
  end

  defp known?(kind, locale), do: kind in @kinds and locale in locales()

  @doc """
  The email for `kind` in `locale` with `values` (placeholder name => text):
  `%{subject, text, html, logo}`, in the brand of the `tenant_id` among the values (a company's
  id or a reseller; `QPBX.Core.brand/1`). A placeholder with no value stays as written. The HTML is the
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
    {tenant_id, values} = Map.pop(values, "tenant_id")
    values = Map.new(values, fn {k, v} -> {k, value(k, v, rtl, {tz || "Etc/UTC", tenant_id})} end)
    brand = QPBX.Core.brand(tenant_id)
    logo = logo(brand)
    values = Map.put(values, "product", brand.name)
    text = fill(body, values)

    layout =
      Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
        [
          dir: dir(locale),
          tone: opts[:tone] || tone(kind),
          button: button(kind),
          footer: [why(kind), QPBX.Core.portal_url(tenant_id) | support(brand)],
          product: brand.name,
          logo_src: opts[:logo_src],
          wordmark: logo == nil
        ]
      end)

    subject = fill(subject, values)
    layout = layout ++ [heading: opts[:heading] || subject, badge: opts[:badge]]

    %{
      subject: subject,
      text: text <> "\n",
      html: EmailLayout.html(text, layout),
      logo: logo
    }
  end

  # The dark theme's: the email's header is night-coloured.
  defp logo(brand) do
    case QPBX.Notify.logo_file(brand.dark && brand.dark.key) do
      {:ok, type, bin} -> {type, bin}
      # A brand without a logo: its name (nil), never ours.
      :error -> if brand.own?, do: nil, else: EmailLayout.logo()
    end
  end

  defp support(brand) do
    case Enum.filter([brand.support_email, brand.support_url], & &1) do
      [] -> []
      contacts -> [gettext("Support: %{contacts}", contacts: Enum.join(contacts, " "))]
    end
  end

  # A value inside a sentence keeps its own direction (Unicode FSI ... PDI) where directions
  # mix: "+44..." or a date in an Arabic email, Arabic in an English one. A link stays bare:
  # the layout turns a line that is only a link into a button. A time reads
  # the company's way (`QPBX.Core.DateStyle`), not ISO 8601.
  defp value(_key, nil, _rtl, _where), do: ""

  defp value(key, v, rtl, {tz, tenant_id}) do
    v = to_string(v)

    v =
      with "at" <- key,
           {:ok, dt, _} <- DateTime.from_iso8601(v),
           do: DateStyle.named(dt, tz, :datetime, DateStyle.of(tenant_id)),
           else: (_ -> v)

    cond do
      v == "" or String.match?(v, ~r{\Ahttps?://}) -> v
      rtl or String.match?(v, ~r/[\x{0590}-\x{08FF}]/u) -> "\u2068" <> v <> "\u2069"
      true -> v
    end
  end

  defp tone("alert_resolved"), do: :ok
  defp tone("alert_" <> _), do: :warning
  defp tone("fax_refused_" <> _), do: :danger
  defp tone(_), do: nil

  # The label of a link that stands alone in the text.
  defp button("setup_link" <> _), do: gettext("Set up your account")
  defp button("voicemail"), do: gettext("Listen in the portal")
  defp button("fax_received"), do: gettext("See it in the portal")
  defp button(_), do: gettext("Open the portal")

  defp why("setup_link"),
    do: gettext("You get this email because an account was created for you.")

  defp why("setup_link_moved"),
    do: gettext("You get this email because your account has moved here.")

  defp why("voicemail"),
    do: gettext("You get this email because your mailbox sends new messages here.")

  defp why("fax_report"),
    do: gettext("You get this email because you sent this fax.")

  defp why("fax_refused_" <> _),
    do: gettext("You get this email because you emailed a document to a fax address.")

  defp why("fax_received"),
    do: gettext("You get this email because a fax box sends its faxes here.")

  defp why("test"), do: gettext("Sent from the platform's settings page to check outgoing email.")
  defp why(_), do: gettext("You get this email because of your notification settings.")

  @doc "Example values for the preview."
  def sample(kind) do
    %{
      "product" => "Q-PBX",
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
      "address" => "dana@example.com",
      "file" => "letter.docx",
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

  defp check_link(cs, kind) when not is_map_key(@secret_links, kind), do: cs

  defp check_link(cs, kind) do
    link = "{#{@secret_links[kind]}}"
    lines = cs |> Ecto.Changeset.get_field(:body) |> to_string() |> String.split("\n")
    beside = Enum.reject(lines, &(String.split(&1, @spaces, trim: true) == [link]))

    if Enum.any?(
         ["#{Ecto.Changeset.get_field(cs, :subject)}" | beside],
         &String.contains?(&1, link)
       ),
       do: Ecto.Changeset.add_error(cs, :body, "%{name} must be alone on its line", name: link),
       else: cs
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
    do: Gettext.with_locale(QPBX.Notify.Gettext, locale, fn -> EmailTexts.builtin(kind) end)
end
