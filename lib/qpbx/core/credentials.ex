defmodule QPBX.Core.Credentials do
  @moduledoc """
  Fields and changesets shared by platform admins and tenant users:
  password (Argon2) and TOTP 2FA.
  """
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  @min_password 12
  @max_password 256

  defmacro fields do
    quote do
      field :email, :string
      field :name, :string
      field :hashed_password, :string, redact: true
      field :password, :string, virtual: true, redact: true
      field :locale, :string
      field :totp_secret, QPBX.Core.Encrypted.Binary, redact: true
      field :totp_last_used_at, :utc_datetime
      # Single-use 2FA recovery codes, salted hashes (QPBX.Core.RecoveryCodes).
      field :recovery_codes, {:array, :string}, default: [], redact: true
      # Raised by every setup link issued: only the newest link works.
      field :setup_link_counter, :integer, default: 0
      # Addresses of the last logins (newest first, at most 10).
      field :login_ips, {:array, :string}, default: []
    end
  end

  def profile_changeset(cs) do
    cs
    |> validate_required([:email, :name])
    |> update_change(:email, &String.trim/1)
    |> QPBX.Core.Formats.validate_email(:email)
    |> validate_length(:email, max: 160)
    |> validate_length(:name, max: 200)
    |> validate_inclusion(:locale, QPBX.Core.locales())
    |> unsafe_validate_unique(:email, QPBX.Repo, query: own(cs.data.__struct__))
    |> unique_constraint(:email)
  end

  # An account of the directory's in this cell (`from_directory`) may have the same one.
  defp own(schema) do
    if :from_directory in schema.__schema__(:fields),
      do: from(a in schema, where: not a.from_directory),
      else: schema
  end

  def password_changeset(account, attrs) do
    account
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: @min_password, max: @max_password)
    |> validate_confirmation(:password, message: "does not match")
    |> not_breached()
    |> then(fn cs ->
      case cs do
        %{valid?: true, changes: %{password: pw}} ->
          cs |> put_change(:hashed_password, Argon2.hash_pwd_salt(pw)) |> delete_change(:password)

        cs ->
          cs
      end
    end)
  end

  # Asked only of a password that passed every other check: the outside lookup runs once, on save.
  defp not_breached(%{valid?: true, changes: %{password: pw}} = cs) do
    if QPBX.Core.BreachedPasswords.breached?(pw),
      do: add_error(cs, :password, "has appeared in a data breach; choose another"),
      else: cs
  end

  defp not_breached(cs), do: cs

  def valid_password?(%{hashed_password: hash}, password)
      when is_binary(hash) and is_binary(password),
      do: Argon2.verify_pass(password, hash)

  # Same work as a real check, so timing does not reveal whether an account exists.
  def valid_password?(_, _), do: Argon2.no_user_verify()
end
