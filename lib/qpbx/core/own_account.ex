defmodule QPBX.Core.OwnAccount do
  @moduledoc """
  What a person changes on their own account ("My account"): name and language, password,
  two-factor authentication (a new phone, off while a passkey remains) and recovery codes. Each
  change of credentials asks for the current password (and for a second factor, its current code:
  `Accounts.confirm/2`), ends the account's other sessions (the one in use, `keep`, stays) and is
  audited. Passwords are never reset here: an admin sends a setup
  link. `reset_totp/2` is the admin's way back for someone who lost their phone and codes.
  """
  alias Ecto.Multi
  alias QPBX.Core.{Accounts, Audit, Credentials, DirectoryAccounts, Passkeys, PlatformAdmin}
  alias QPBX.Core.{RecoveryCodes, ResellerAdmin, Sessions, User}

  @doc "Name and language; `{:error, :directory_account}` for one whose are the directory's."
  def update_profile(%mod{} = account, attrs, _actor)
      when mod in [User, PlatformAdmin, ResellerAdmin] do
    with :ok <- DirectoryAccounts.own(account), do: save_profile(account, attrs)
  end

  defp save_profile(account, attrs) do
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
  after `proof` (`Accounts.confirm/2`). Returns `{:ok, account, recovery_codes}` (new codes,
  shown once).
  """
  def set_totp(account, proof, secret, code, keep) do
    with true <- Accounts.valid_totp_code?(secret, code, nil) || {:error, :code},
         {:ok, account} <- Accounts.confirm(account, proof) do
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

  @doc """
  The app's codes off, only while a passkey remains (it keeps the recovery codes): every account
  keeps a second factor.
  """
  def disable_totp(account, proof, keep) do
    with true <- Passkeys.any?(account) || {:error, :required},
         {:ok, account} <- Accounts.confirm(account, proof) do
      account
      |> Ecto.Changeset.change(totp_secret: nil, totp_last_used_at: nil)
      |> audited(account, "account.totp_disable")
      |> others_out(account, keep)
    end
  end

  @doc """
  The first codes, right after 2FA was set up at sign-in (the password and a code were just
  given): only for an account with 2FA and no codes yet. `{:ok, account, codes}`.
  """
  def first_recovery_codes(account) do
    if Accounts.two_factor?(account) and (account.recovery_codes || []) == [] do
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
  def new_recovery_codes(account, proof) do
    with true <- Accounts.two_factor?(account) || {:error, :no_totp},
         {:ok, account} <- Accounts.confirm(account, proof) do
      {codes, hashes} = RecoveryCodes.generate()

      with {:ok, account} <-
             account
             |> Ecto.Changeset.change(recovery_codes: hashes)
             |> audited(account, "account.recovery_codes"),
           do: {:ok, account, codes}
    end
  end

  @doc """
  An admin clears someone's 2FA, passkeys and recovery codes (lost phone): they set it up again
  at their next sign-in (required for admins). Every session of theirs ends.
  """
  def reset_totp(account, actor) do
    with :ok <- DirectoryAccounts.own(account), do: do_reset_totp(account, actor)
  end

  defp do_reset_totp(account, actor) do
    result =
      Multi.new()
      |> Multi.update(
        :account,
        Ecto.Changeset.change(account,
          totp_secret: nil,
          totp_last_used_at: nil,
          recovery_codes: []
        )
      )
      |> Multi.run(:passkeys, fn _, _ -> {:ok, Passkeys.delete_all(account)} end)
      |> Audit.add(actor, "account.totp_reset", :account, %{})
      |> Audit.commit(:account)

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
