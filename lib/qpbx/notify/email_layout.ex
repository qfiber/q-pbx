defmodule QPBX.Notify.EmailLayout do
  @moduledoc """
  The HTML around every email (`QPBX.Notify.EmailTemplates.render/4`): a 600 px card on a light
  page, the logo on the brand's night colour, an optional strip in the alert's colour, the
  text in paragraphs, links that stand alone (or follow a short "Label:") as buttons, and a
  footer with the portal's address, why the person gets the email and the brand's support. Tables and inline
  styles only: that is what email programs render. The logo is a PNG sent inside the email
  (`cid:qpbx-logo`, `logo/0` or the brand's); the portal's preview passes its own `logo_src`. Every text is
  escaped here.
  """

  @logo_path Path.expand("../../../priv/static/images/email-logo.png", __DIR__)
  @external_resource @logo_path
  @logo File.read!(@logo_path)

  @night "#0f2b38"
  @tones %{danger: "#d64545", warning: "#e8a33d", info: "#3cc4ea", ok: "#2f9e6e"}

  @doc "The platform's logo, attached inline as `qpbx-logo`: `{content_type, bytes}`."
  def logo, do: {"image/png", @logo}

  @doc """
  `text`: the filled-in plain text. Options: `:dir` ("ltr" or "rtl"), `:tone` (`:danger`,
  `:warning`, `:info`, `:ok` or nil), `:button` (the label for a link alone on its line),
  `:footer` (lines, plain text; links become clickable), `:logo_src`, `:product` (the logo's text), `:wordmark` (that text instead of a logo), `:heading` (the title
  above the text) and `:badge` (a small label above it, in the tone's colour).
  """
  def html(text, opts) do
    dir = opts[:dir] || "ltr"
    align = if dir == "rtl", do: "right", else: "left"

    # One button per email: the first link that qualifies; later ones stay links in the text.
    {blocks, _} =
      text
      |> String.split(~r/\n\s*\n/, trim: true)
      |> Enum.map_reduce(false, &block(&1, &2, opts[:button], dir))

    blocks = Enum.join(blocks)

    """
    <!doctype html>
    <html dir="#{dir}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light"></head>
    <body style="margin:0;padding:0;background:#eef2f5;">
    <div style="display:none;max-height:0;overflow:hidden;opacity:0;">#{preheader(text)}</div>
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#eef2f5;padding:24px 12px;">
    <tr><td align="center">
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" dir="#{dir}" style="max-width:600px;background:#ffffff;border-radius:12px;overflow:hidden;border:1px solid #dde4e9;font-family:-apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;">
    <tr><td style="background:#{@night};padding:22px 28px;text-align:#{align};">
    #{logo(opts)}
    </td></tr>
    #{strip(opts[:tone])}
    <tr><td style="padding:28px 28px 8px 28px;color:#16252d;font-size:16px;line-height:1.6;text-align:#{align};">#{heading(opts, dir)}#{blocks}</td></tr>
    <tr><td style="padding:16px 28px 26px 28px;border-top:1px solid #eef2f5;color:#6b7c86;font-size:12px;line-height:1.6;text-align:#{align};">#{footer(opts[:footer] || [])}</td></tr>
    </table>
    </td></tr></table>
    </body></html>
    """
  end

  defp logo(opts) do
    product = esc(opts[:product] || "Q-PBX")

    if opts[:wordmark],
      do:
        ~s(<span dir="auto" style="color:#ffffff;font-size:22px;line-height:36px;font-weight:700;">#{product}</span>),
      else:
        ~s(<img src="#{esc(opts[:logo_src] || "cid:qpbx-logo")}" height="36" alt="#{product}" style="display:inline-block;border:0;height:36px;width:auto;">)
  end

  defp heading(opts, dir) do
    badge =
      case opts[:badge] do
        nil ->
          ""

        text ->
          color = Map.get(@tones, opts[:tone], "#6b7c86")

          ~s(<div style="margin:0 0 8px 0;font-size:12px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:#{color};">#{esc(text)}</div>)
      end

    title =
      if opts[:heading] in [nil, ""],
        do: "",
        else:
          ~s(<h1 dir="#{text_dir(opts[:heading], dir)}" style="margin:0 0 20px 0;font-size:22px;line-height:1.3;font-weight:700;color:#0f2b38;">#{esc(opts[:heading])}</h1>)

    badge <> title
  end

  defp strip(nil), do: ""

  defp strip(tone),
    do:
      ~s(<tr><td style="background:#{Map.fetch!(@tones, tone)};height:5px;line-height:5px;font-size:0;">&nbsp;</td></tr>)

  # A link alone, or "Short label: link", is a button (the first one only); anything else is a
  # paragraph. Returns {html, a button made yet}.
  defp block(paragraph, done, label, dir) do
    p = String.trim(paragraph)
    align = if dir == "rtl", do: "right", else: "left"

    cond do
      done ->
        {paragraph(p, dir), true}

      Regex.match?(~r{\Ahttps?://\S+\z}, p) ->
        {button(label || p, p, align), true}

      m = Regex.run(~r|\A([^\n:]{1,40}):\s*(https?://\S+)\z|u, p) ->
        [_, l, url] = m
        {button(l, url, align), true}

      true ->
        {paragraph(p, dir), false}
    end
  end

  # "auto" goes by the first letter: wrong for Arabic text that begins with a Latin name.
  defp text_dir(text, "rtl"), do: if(text =~ ~r/\p{Arabic}|\p{Hebrew}/u, do: "rtl", else: "auto")
  defp text_dir(_, _), do: "auto"

  defp paragraph(p, dir),
    do:
      ~s(<p dir="#{text_dir(p, dir)}" style="margin:0 0 18px 0;">#{p |> esc() |> links("#0b6e8f") |> String.replace("\n", "<br>")}</p>)

  defp button(label, url, align) do
    """
    <table role="presentation" cellpadding="0" cellspacing="0" style="margin:6px 0 22px 0;" align="#{align}"><tr>
    <td style="background:#{@night};border-radius:8px;"><a href="#{esc(url)}" style="display:inline-block;padding:12px 24px;color:#ffffff;font-weight:600;font-size:15px;text-decoration:none;">#{esc(label)}</a></td>
    </tr></table>
    <div style="clear:both;"></div>
    """
  end

  defp footer(lines),
    do: Enum.map_join(lines, "<br>", &(&1 |> esc() |> links("#6b7c86")))

  defp links(escaped, color),
    do:
      String.replace(
        escaped,
        ~r{https?://[^\s<]+},
        &~s(<a href="#{&1}" style="color:#{color};text-decoration:underline;">#{&1}</a>)
      )

  # The first words, which inboxes show beside the subject.
  defp preheader(text),
    do:
      text
      |> String.replace(~r{https?://\S+}, "")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()
      |> String.slice(0, 140)
      |> esc()

  defp esc(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
