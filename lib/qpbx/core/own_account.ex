defmodule QPBX.Core.OwnAccount do
  @moduledoc """
  What a person changes on their own account ("My account"): name and language, password,
  two-factor authentication (a new phone, on, off where allowed) and recovery codes. Each change
  of credentials asks for the current password, ends the account's other sessions (the one in
  use, `keep`, stays) and is audited. Passwords are never reset here: an admin sends a setup
  link. `reset_totp/2` is the admin's way back for someone who lost their phone and codes.
  """
  alias Ecto.Multi
  alias QPBX.Core.{Accounts, Audit, Credentials, PlatformAdmin, RecoveryCodes, Sessions, User}

  @doc "Name and language."
  def update_profile(%mod{} = account, attrs, _actor) when mod in [User, PlatformAdmin] do
    account
    |> Ecto.Changeset.cast(attrs, [:name, :locale])
    |> Ecto.Changeset.validate_required([:name])
    |> Ecto.Changeset.validate_length(:name, max: 200)
    |> Ecto.Changeset.validate_inclusion(:locale, QPBX.Core.locales())
    |> audited(account, "account.profile")
  end

  @doc "A new password after the current one; other sessions end."
  def change_password(account, current, attrs, keep) do
    cs = Credentials.password_changeset(account, attrs)

    if Credentials.valid_password?(account, current),
      do: cs |> audited(account, "account.password_change") |> others_out(account, keep),
      else: {:error, Ecto.Changeset.add_error(cs, :current_password, "is not correct")}
  end

  @doc """
  Two-factor authentication on, or moved to a new phone: `secret` confirmed by a `code` from it,
  after the current password. Returns `{:ok, account, recovery_codes}` (new codes, shown once).
  """
  def set_totp(account, current, secret, code, keep) do
    cond do
      not Credentials.valid_password?(account, current) ->
        {:error, :password}

      not Accounts.valid_totp_code?(secret, code, nil) ->
        {:error, :code}

      true ->
        {codes, hashes} = RecoveryCodes.generate()

        action =
          if Accounts.totp_enabled?(account),
            do: "account.totp_change",
            else: "account.totp_enable"

        with {:ok, account} <-
               account
               |> Ecto.Changeset.change(
                 totp_secret: secret,
                 totp_last_used_at: now(),
                 recovery_codes: hashes
               )
               |> audited(account, action)
               |> others_out(account, keep),
             do: {:ok, account, codes}
    end
  end

  @doc "Two-factor authentication off: only where it is optional (tenant users)."
  def disable_totp(account, current, keep) do
    cond do
      not Accounts.totp_optional?(account) ->
        {:error, :required}

      not Credentials.valid_password?(account, current) ->
        {:error, :password}

      true ->
        account
        |> Ecto.Changeset.change(totp_secret: nil, totp_last_used_at: nil, recovery_codes: [])
        |> audited(account, "account.totp_disable")
        |> others_out(account, keep)
    end
  end

  @doc """
  The first codes, right after 2FA was set up at sign-in (the password and a code were just
  given): only for an account with 2FA and no codes yet. `{:ok, account, codes}`.
  """
  def first_recovery_codes(account) do
    if Accounts.totp_enabled?(account) and (account.recovery_codes || []) == [] do
      {codes, hashes} = RecoveryCodes.generate()

      with {:ok, account} <-
             account
             |> Ecto.Changeset.change(recovery_codes: hashes)
             |> audited(account, "account.recovery_codes"),
           do: {:ok, account, codes}
    else
      {:error, :not_allowed}
    end
  end

  @doc "New recovery codes (the old ones stop working): `{:ok, account, codes}`."
  def new_recovery_codes(account, current) do
    cond do
      not Accounts.totp_enabled?(account) ->
        {:error, :no_totp}

      not Credentials.valid_password?(account, current) ->
        {:error, :password}

      true ->
        {codes, hashes} = RecoveryCodes.generate()

        with {:ok, account} <-
               account
               |> Ecto.Changeset.change(recovery_codes: hashes)
               |> audited(account, "account.recovery_codes"),
             do: {:ok, account, codes}
    end
  end

  @doc """
  An admin clears someone's 2FA and recovery codes (lost phone): they set it up again at their
  next sign-in (required for admins). Every session of theirs ends.
  """
  def reset_totp(account, actor) do
    result =
      account
      |> Ecto.Changeset.change(totp_secret: nil, totp_last_used_at: nil, recovery_codes: [])
      |> audited(actor, "account.totp_reset")

    with {:ok, _} <- result do
      {:ok, _} = Sessions.revoke_all(account, {:system, "totp-reset"})
      result
    end
  end

  @doc "The recovery codes left."
  def recovery_codes_left(account), do: length(account.recovery_codes || [])

  defp audited(cs, actor, action) do
    Multi.new()
    |> Multi.update(:account, cs)
    |> Audit.add(actor, action, :account, %{})
    |> Audit.commit(:account)
  end

  defp others_out({:ok, _} = ok, account, keep) do
    {:ok, _} = Sessions.revoke_all(account, {:system, "credentials-changed"}, except: keep)
    ok
  end

  defp others_out(error, _account, _keep), do: error

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
