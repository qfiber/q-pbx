defmodule QPBX.Core.PlatformSettings do
  @moduledoc """
  The platform's settings changed in the portal (one row): outgoing email, the human check
  on the sign-in pages and push (the provider, the gateway's address and token, notification
  pushes). A field left empty falls back to the installation's value (Ansible);
  passwords and secrets are encrypted and never shown again.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @captcha_providers ~w(pow turnstile friendly_captcha captcha_eu none)
  @push_providers ~w(gateway none)

  @primary_key {:id, :boolean, autogenerate: false}
  schema "platform_settings" do
    field :smtp_host, :string
    field :smtp_port, :integer
    field :smtp_username, :string
    field :smtp_password, QPBX.Core.Encrypted.Binary, redact: true
    field :mail_from, :string
    field :captcha_provider, :string
    field :captcha_site_key, :string
    field :captcha_secret, QPBX.Core.Encrypted.Binary, redact: true
    # Proof-of-work strength: the numbers a browser searches (empty: 60,000).
    field :pow_max_number, :integer
    field :push_provider, :string
    field :push_url, :string
    field :push_token, QPBX.Core.Encrypted.Binary, redact: true
    field :push_notifications, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def captcha_providers, do: @captcha_providers
  def push_providers, do: @push_providers

  @doc "The push gateway used when no address is saved (qFiber's)."
  def default_push_url, do: "https://meow.qfiber.co.il/api/v1/push/notify"

  @doc """
  An empty password or secret keeps the stored one (they are never shown, so a form sends
  them empty); `nil` given on purpose clears it.
  """
  def changeset(settings, attrs) do
    attrs = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end) |> drop_blank_secrets()

    settings
    |> cast(attrs, ~w(smtp_host smtp_port smtp_username smtp_password mail_from
                      captcha_provider captcha_site_key captcha_secret pow_max_number
                      push_provider push_url push_token push_notifications)a, empty_values: [""])
    |> update_change(:smtp_host, &(&1 && String.trim(&1)))
    |> validate_number(:smtp_port, greater_than: 0, less_than: 65_536)
    |> validate_format(:smtp_host, ~r/^[A-Za-z0-9.-]+$/)
    |> validate_format(:mail_from, ~r/^[^@\s]+@[^@\s]+\.[^@\s]+$/)
    |> validate_inclusion(:captcha_provider, @captcha_providers)
    |> validate_length(:smtp_username, max: 200)
    |> validate_length(:captcha_site_key, max: 200)
    |> validate_number(:pow_max_number,
      greater_than_or_equal_to: 10_000,
      less_than_or_equal_to: 2_000_000
    )
    |> validate_service_keys()
    |> validate_inclusion(:push_provider, @push_providers)
    |> update_change(:push_url, &(&1 && String.trim(&1)))
    |> validate_change(:push_url, &https_url/2)
    |> validate_length(:push_token, max: 500)
    |> token_follows_host(settings)
  end

  defp https_url(:push_url, url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: h, userinfo: nil, query: nil} when is_binary(h) and h != "" ->
        []

      _ ->
        [push_url: "must be an https address without a query or a login"]
    end
  end

  # A token goes only to the gateway it was saved for: another host drops it (else a typed
  # address would receive it), unless a new token comes with it.
  defp token_follows_host(cs, settings) do
    host = fn url -> URI.parse(url || default_push_url()).host end
    {old, new} = {host.(settings.push_url), host.(get_field(cs, :push_url))}

    if changed?(cs, :push_url) and old != new and not changed?(cs, :push_token),
      do: put_change(cs, :push_token, nil),
      else: cs
  end

  # An outside service needs its site key and secret (saved now or before).
  defp validate_service_keys(cs) do
    if get_field(cs, :captcha_provider) in ~w(turnstile friendly_captcha captcha_eu) do
      cs
      |> then(
        &if get_field(&1, :captcha_site_key),
          do: &1,
          else: add_error(&1, :captcha_site_key, "can't be blank")
      )
      |> then(
        &if get_field(&1, :captcha_secret),
          do: &1,
          else: add_error(&1, :captcha_secret, "can't be blank")
      )
    else
      cs
    end
  end

  defp drop_blank_secrets(attrs) do
    Enum.reduce(~w(smtp_password captcha_secret push_token), attrs, fn k, acc ->
      if acc[k] == "", do: Map.delete(acc, k), else: acc
    end)
  end
end
