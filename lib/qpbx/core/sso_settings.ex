defmodule QPBX.Core.SsoSettings do
  @moduledoc """
  A company's single sign-on (#92, one row per tenant; no row: off): its OpenID Connect provider,
  the email domains it accepts, and which of the provider's groups become which role.
  `provider` holds the endpoints read from the issuer when it was saved
  (`QPBX.Integrations.oidc_discover/1`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @fields ~w(client_id client_secret email_domains create_users required groups_claim
             admin_groups user_groups)a

  @primary_key {:tenant_id, :binary_id, autogenerate: false}
  schema "tenant_sso_settings" do
    field :issuer, :string
    field :client_id, :string
    field :client_secret, QPBX.Core.Encrypted.Binary, redact: true
    field :provider, :map
    field :email_domains, {:array, :string}, default: []
    field :create_users, :boolean, default: true

    # Organization users sign in through the provider only; admins keep their password as a way in.
    field :required, :boolean, default: false
    field :groups_claim, :string, default: "groups"
    field :admin_groups, {:array, :string}, default: []
    field :user_groups, {:array, :string}, default: []

    # The directory's token for /scim/v2 (QPBX.Core.Scim); nil: off.
    field :scim_token_hash, :binary, redact: true
    field :scim_last_used_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @doc "Lists come as arrays or as text, one a line. An empty secret keeps the saved one."
  def changeset(s, attrs) do
    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.reject(&(&1 == {"client_secret", ""}))
      |> lines("email_domains", ~r/[\s,]+/)
      |> lines("admin_groups", ~r/\R/)
      |> lines("user_groups", ~r/\R/)

    s
    |> cast(attrs, [:issuer | @fields])
    |> update_change(:issuer, &issuer/1)
    |> update_change(:email_domains, fn list ->
      list |> Enum.map(&(&1 |> String.downcase() |> String.trim_leading("@"))) |> Enum.uniq()
    end)
    |> validate_required([:issuer, :client_id, :client_secret, :groups_claim])
    |> validate_format(:issuer, ~r{^https://[^\s?#@]+$},
      message: "must be an https address without a query or a login"
    )
    |> validate_length(:issuer, max: 500)
    |> validate_length(:client_id, max: 500)
    |> validate_length(:client_secret, max: 1000)
    |> validate_length(:groups_claim, max: 200)
    |> validate_length(:admin_groups, max: 100)
    |> validate_length(:user_groups, max: 100)
    |> validate_length(:email_domains, max: 50)
    |> then(fn cs ->
      if get_field(cs, :email_domains) in [nil, []],
        do: add_error(cs, :email_domains, "add at least one"),
        else: cs
    end)
    |> validate_change(:email_domains, fn _, list ->
      if Enum.all?(list, &(&1 =~ ~r/^[a-z0-9-]+(\.[a-z0-9-]+)+$/)),
        do: [],
        else: [email_domains: "must be domains such as example.com"]
    end)
  end

  # People paste the discovery document's address too.
  defp issuer(nil), do: nil

  defp issuer(url),
    do: url |> String.trim() |> String.replace_suffix("/.well-known/openid-configuration", "")

  defp lines(attrs, key, separator) do
    case attrs do
      %{^key => text} when is_binary(text) ->
        list = text |> String.split(separator) |> Enum.map(&String.trim/1)
        Map.put(attrs, key, Enum.reject(list, &(&1 == "")))

      _ ->
        attrs
    end
  end
end
