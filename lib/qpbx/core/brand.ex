defmodule QPBX.Core.Brand do
  @moduledoc """
  A reseller's brand (`docs/RESELLERS.md`, Brand and Addresses): its product name, support
  email and link, logos for the light and dark themes, a portal address of its own, and the mail
  server its companies' emails leave through. Every field left empty is the platform's: its
  name, logo, default address `<slug>.<base domain>` and mail server (then only the sender's
  name is the reseller's, so mail is not refused by SPF or DMARC).
  """
  import Ecto.Changeset
  alias QPBX.Core.SmtpFields

  @look ~w(product_name support_email support_url)a
  @logo_max 512 * 1024
  @domain ~r/\A(?=.{4,253}\z)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z/

  @doc "The fields a brand form or the API sets (logos are put one by one, `logo/1`)."
  def fields, do: @look ++ [:portal_domain | SmtpFields.fields()]

  @doc "The fields a company's own brand has too."
  def look_fields, do: @look

  @doc "Checks a brand change: names, a public https link, a domain outside the platform's, a mail server with a sender."
  def changeset(reseller, attrs) do
    attrs = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end) |> SmtpFields.keep_password()

    reseller
    |> look(attrs)
    |> cast(attrs, [:portal_domain | SmtpFields.fields()], empty_values: [""])
    |> update_change(
      :portal_domain,
      &(&1 && &1 |> String.trim() |> String.downcase() |> String.trim_trailing("."))
    )
    |> validate_format(:portal_domain, @domain, message: "is not a domain name")
    |> validate_change(:portal_domain, &outside_platform/2)
    |> unique_constraint(:portal_domain, message: "is in use")
    |> SmtpFields.validate()
    |> then(&if(get_field(&1, :smtp_host), do: validate_required(&1, [:mail_from]), else: &1))
  end

  @doc "The name and support contacts of a reseller or a company."
  def look(owner, attrs) do
    owner
    |> cast(attrs, @look, empty_values: [""])
    |> validate_length(:product_name, max: 60)
    |> QPBX.Core.Formats.validate_email(:support_email)
    |> validate_format(:support_url, ~r/\Ahttps:\/\/[^\s]+\z/,
      message: "must start with https://"
    )
    |> validate_length(:support_url, max: 300)
  end

  defp outside_platform(field, domain) do
    base = QPBX.Core.sip_base_domain()

    if domain == base or String.ends_with?(domain, "." <> base),
      do: [{field, "is under the platform's own domain; it is already your default address"}],
      else: []
  end

  @doc "The reseller's default address, which always works."
  def default_address(%{slug: slug}), do: "#{slug}.#{QPBX.Core.sip_base_domain()}"

  @doc """
  An uploaded logo's type: `{:ok, "image/png" | "image/webp"}`, `{:error, :too_large}` past
  512 KB, or `{:error, :not_an_image}` (SVG among them: it can carry script).
  """
  def logo(bin) when byte_size(bin) > @logo_max, do: {:error, :too_large}
  def logo(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: {:ok, "image/png"}
  def logo(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: {:ok, "image/webp"}
  def logo(_), do: {:error, :not_an_image}
end
