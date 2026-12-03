defmodule QPBX.Web.TotpController do
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Web.{Auth, LoginProtection}

  plug :put_view, QPBX.Web.AuthHTML
  plug LoginProtection
  plug :require_pending
  # With 2FA already on, the password alone must not replace or skip it: only the code step.
  plug :not_enrolled when action in [:setup, :enable, :skip]

  ## Login step

  def show(conn, _params), do: render_verify(conn, nil)

  def verify(conn, %{"totp" => %{"code" => code}}) do
    case Core.verify_totp(conn.assigns.pending, code) do
      {:ok, account} ->
        method = if Core.recovery_code?(code), do: "recovery", else: "totp"
        conn |> LoginProtection.succeeded(account) |> Auth.log_in(account, method)

      {:error, _} ->
        code_failed(
          conn,
          &render_verify(&1, gettext("That code is not valid. Try the next one."))
        )
    end
  end

  defp render_verify(conn, error) do
    render(conn, :totp,
      form: Phoenix.Component.to_form(%{}, as: :totp),
      error: error,
      page_title: gettext("Two-factor authentication")
    )
  end

  ## Enrolment

  def setup(conn, _params) do
    secret = Core.new_totp_secret()

    conn
    |> put_session(:totp_secret, Base.encode32(secret, padding: false))
    |> render_setup(secret, nil)
  end

  def enable(conn, %{"totp" => %{"code" => code}}) do
    secret = conn |> get_session(:totp_secret) |> to_string() |> Base.decode32!(padding: false)

    case Core.enable_totp(conn.assigns.pending, secret, code) do
      {:ok, account} ->
        # The recovery codes come before the portal; they are shown this once.
        {:ok, _account, codes} = Core.first_recovery_codes(account)

        conn
        |> delete_session(:totp_secret)
        |> put_session(:recovery_shown, account.id)
        |> render(:recovery, codes: codes, page_title: gettext("Save your recovery codes"))

      {:error, _} ->
        code_failed(
          conn,
          &render_setup(&1, secret, gettext("That code is not valid. Try the next one."))
        )
    end
  end

  @doc "After the recovery codes were shown (and only then): into the portal."
  def recovered(conn, _params) do
    account = conn.assigns.pending

    if get_session(conn, :recovery_shown) == account.id and Core.totp_enabled?(account),
      do: conn |> delete_session(:recovery_shown) |> Auth.log_in(account, "totp"),
      else: redirect(conn, to: ~p"/2fa")
  end

  @doc "Tenant users may skip enrolment; platform admins and tenant admins may not."
  def skip(conn, _params) do
    account = conn.assigns.pending

    if Core.totp_optional?(account) and not Core.totp_enabled?(account),
      do: Auth.log_in(conn, account),
      else: redirect(conn, to: ~p"/2fa/setup")
  end

  defp render_setup(conn, secret, error) do
    account = conn.assigns.pending
    uri = Core.totp_uri(account, secret)

    render(conn, :totp_setup,
      form: Phoenix.Component.to_form(%{}, as: :totp),
      qr_svg: uri |> EQRCode.encode() |> EQRCode.svg(width: 220),
      secret: Base.encode32(secret, padding: false),
      can_skip?: Core.totp_optional?(account),
      error: error,
      page_title: gettext("Set up two-factor authentication")
    )
  end

  defp code_failed(conn, render) do
    account = conn.assigns.pending
    Auth.login_failed(conn, account, :totp)

    case LoginProtection.failed(conn, account, :totp) do
      {:halt, conn} ->
        conn

      {:cont, conn} ->
        if Core.login_totp_check(account) == :ok, do: render.(conn), else: locked_out(conn)
    end
  end

  defp require_pending(conn, _opts) do
    case Auth.pending_account(conn) do
      nil ->
        conn
        |> put_flash(:error, gettext("Please log in again."))
        |> redirect(to: ~p"/login")
        |> halt()

      account ->
        if Core.login_totp_check(account) == :ok,
          do: assign(conn, :pending, account),
          else: conn |> locked_out() |> halt()
    end
  end

  defp not_enrolled(conn, _opts) do
    if Core.totp_enabled?(conn.assigns.pending),
      do: conn |> redirect(to: ~p"/2fa") |> halt(),
      else: conn
  end

  # Too many wrong codes for this account: the pending login ends; it waits 15 minutes.
  defp locked_out(conn) do
    conn
    |> delete_session(:pending)
    |> put_flash(:error, gettext("Too many wrong codes. Try again in 15 minutes."))
    |> redirect(to: ~p"/login")
  end
end
