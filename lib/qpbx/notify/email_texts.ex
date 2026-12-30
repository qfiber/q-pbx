defmodule QPBX.Notify.EmailTexts do
  @moduledoc """
  The built-in words of every email (`QPBX.Notify.EmailTemplates`), translated, with
  placeholders in braces: what is sent until a platform admin rewords it.
  """
  use Gettext, backend: QPBX.Notify.Gettext

  @doc "A kind's subject and text in the current language."
  def builtin("setup_link") do
    %{
      subject: gettext("Set up your %{product} account", product: "{product}"),
      body:
        Enum.join(
          [
            gettext("Hello %{name},", name: "{name}"),
            gettext(
              "An account was created for you on %{product}. Open this link to choose your password and set up two-factor authentication:",
              product: "{product}"
            ),
            "{url}",
            gettext("The link works once and expires in 48 hours.")
          ],
          "\n\n"
        )
    }
  end

  def builtin("setup_link_moved") do
    %{
      subject: gettext("Your %{product} account has moved", product: "{product}"),
      body:
        Enum.join(
          [
            gettext("Hello %{name},", name: "{name}"),
            gettext(
              "From now on you sign in to %{product} at a new address. Open this link to choose your password and set up two-factor authentication there:",
              product: "{product}"
            ),
            "{url}",
            gettext(
              "This sign-in replaces the one you have now: once both are set up, your old password and second factor stop working."
            ),
            gettext("The link works once and expires in 48 hours.")
          ],
          "\n\n"
        )
    }
  end

  def builtin("voicemail") do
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

  def builtin("fax_received") do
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

  def builtin("fax_report") do
    %{
      subject: gettext("Your fax to %{to}: %{status}", to: "{to}", status: "{status}"),
      body:
        gettext("Your fax to %{to}: %{status}.", to: "{to}", status: "{status}") <>
          "\n\n" <>
          Enum.join(
            [
              gettext("Result: %{reason}", reason: "{reason}"),
              gettext("Pages: %{pages}", pages: "{pages}"),
              gettext("Tries: %{attempts}", attempts: "{attempts}"),
              gettext("Last try: %{at}", at: "{at}")
            ],
            "\n"
          )
    }
  end

  def builtin("fax_refused_" <> reason), do: not_faxed(reason)

  def builtin("alert_raised") do
    %{
      subject: "[{severity}] {title}",
      body: Enum.join(["{message}", acknowledge(), settings()], "\n\n")
    }
  end

  def builtin("alert_repeated") do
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

  def builtin("alert_resolved") do
    %{
      subject: gettext("Back to normal: %{title}", title: "{title}"),
      body: gettext("This alert is resolved: %{title}", title: "{title}") <> "\n\n" <> settings()
    }
  end

  def builtin("test") do
    %{
      subject: dgettext("default", "%{product} test email", product: "{product}"),
      body:
        dgettext("default", "This is a test email from %{product}. Email from this server works.",
          product: "{product}"
        )
    }
  end

  defp not_faxed(kind) do
    %{
      subject: gettext("Not faxed: %{to}", to: "{to}"),
      body:
        Enum.join(
          [
            gettext("Your email to %{to} was not sent as a fax.", to: "{to}"),
            refused(kind),
            gettext("Nothing was faxed to anyone. Correct it and send the email again.")
          ],
          "\n\n"
        )
    }
  end

  defp refused("not_allowed"),
    do:
      gettext(
        "%{address} may not send faxes here. An administrator of the company can add it to a fax box.",
        address: "{address}"
      )

  defp refused("number"),
    do:
      gettext(
        "%{address} has no fax number in it. Write the number before the @, with its country code, such as +442079460123.",
        address: "{address}"
      )

  defp refused("file_type"),
    do:
      gettext("“%{name}” cannot be faxed. Attach a PDF or a TIFF, or pictures (JPEG or PNG).",
        name: "{file}"
      )

  defp refused("no_file"),
    do: gettext("The email has no document. Attach a PDF or a TIFF, or pictures (JPEG or PNG).")

  defp refused("documents"),
    do:
      gettext(
        "The document cannot be read. Attach one PDF or TIFF, or up to 20 pictures, without a password."
      )

  defp refused("too_large"), do: gettext("The document is too large.")

  defp refused("recipients"),
    do: gettext("It was for more fax numbers than the company allows in an hour.")

  # Under its label: the layout makes both one button.
  defp acknowledge,
    do:
      "Acknowledge: %{link}"
      |> gettext(link: "\n{acknowledge_url}")
      |> String.replace(" \n", "\n")

  defp settings,
    do: gettext("Your notification settings are in the portal: %{url}", url: "{portal_url}")
end
