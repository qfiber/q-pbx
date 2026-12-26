defmodule QPBX.Web.TotpController do
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Web.{Auth, LoginProtection}

  plug :put_view, QPBX.Web.AuthHTML
  plug LoginProtection
  plug :require_pending
  # With 2FA already on, the password alone must not replace or skip it: only the code step.
  plug :not_enrolled when action in [:setup, :enable, :enrol_passkey]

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

  @doc "The passkey's answer to the challenge `show` put in the session (used once)."
  def passkey(conn, params) do
    account = conn.assigns.pending
    challenge = get_session(conn, :passkey_challenge)
    conn = delete_session(conn, :passkey_challenge)

    case challenge && Core.verify_passkey(account, challenge, params["passkey"] || %{}) do
      {:ok, _} ->
        conn |> LoginProtection.succeeded(account) |> Auth.log_in(account, "passkey")

      _ ->
        code_failed(conn, &render_verify(&1, gettext("The passkey was not accepted.")))
    end
  end

  defp render_verify(conn, error) do
    account = conn.assigns.pending

    here? = passkeys_here?(conn)

    {conn, passkey} =
      if here? and Core.passkeys?(account) do
        {challenge, options} = Core.passkey_sign_in(account)
        {put_session(conn, :passkey_challenge, challenge), options}
      else
        {conn, nil}
      end

    render(conn, :totp,
      passkey: passkey,
      passkey_at: if(not here? and Core.passkeys?(account), do: Core.default_host(account)),
      form: Phoenix.Component.to_form(%{}, as: :totp),
      error: error,
      page_title: gettext("Two-factor authentication")
    )
  end

  # A passkey belongs to the platform's base domain: a browser refuses it on a domain of a
  # company's or reseller's own.
  defp passkeys_here?(conn), do: not Core.custom_domain?(conn.host)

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
        conn |> delete_session(:totp_secret) |> show_codes(account, codes)

      {:error, _} ->
        code_failed(
          conn,
          &render_setup(&1, secret, gettext("That code is not valid. Try the next one."))
        )
    end
  end

  @doc "A passkey as the first second factor, from the challenge `setup` put in the session."
  def enrol_passkey(conn, params) do
    account = conn.assigns.pending
    challenge = get_session(conn, :passkey_challenge)
    conn = delete_session(conn, :passkey_challenge)
    secret = conn |> get_session(:totp_secret) |> to_string() |> Base.decode32!(padding: false)

    case challenge && Core.enrol_passkey(account, challenge, params["passkey"] || %{}) do
      {:ok, account, codes} ->
        conn |> delete_session(:totp_secret) |> show_codes(account, codes)

      _ ->
        render_setup(conn, secret, gettext("The passkey was not set up. Try again."))
    end
  end

  defp show_codes(conn, account, codes) do
    conn
    |> put_session(:recovery_shown, account.id)
    |> render(:recovery, codes: codes, page_title: gettext("Save your recovery codes"))
  end

  @doc "After the recovery codes were shown (and only then): into the portal."
  def recovered(conn, _params) do
    account = conn.assigns.pending

    if get_session(conn, :recovery_shown) == account.id and Core.two_factor?(account),
      do:
        conn
        |> delete_session(:recovery_shown)
        |> LoginProtection.succeeded(account)
        |> Auth.log_in(account, if(Core.totp_enabled?(account), do: "totp", else: "passkey")),
      else: redirect(conn, to: ~p"/2fa")
  end

  defp render_setup(conn, secret, error) do
    account = conn.assigns.pending
    uri = Core.totp_uri(account, secret)

    {challenge, passkey} =
      if passkeys_here?(conn), do: Core.passkey_registration(account), else: {nil, nil}

    conn
    |> put_session(:passkey_challenge, challenge)
    |> render(:totp_setup,
      passkey: passkey,
      form: Phoenix.Component.to_form(%{}, as: :totp),
      qr_svg: uri |> EQRCode.encode() |> EQRCode.svg(width: 220),
      secret: Base.encode32(secret, padding: false),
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
        |> redirect(to: Auth.pending_login_path(conn))
        |> halt()

      account ->
        if Core.login_totp_check(account) == :ok,
          do: assign(conn, :pending, account),
          else: conn |> locked_out() |> halt()
    end
  end

  defp not_enrolled(conn, _opts) do
    if Core.two_factor?(conn.assigns.pending),
      do: conn |> redirect(to: ~p"/2fa") |> halt(),
      else: conn
  end

  # Too many wrong codes for this account: the pending login ends; it waits 15 minutes.
  defp locked_out(conn) do
    conn
    |> delete_session(:pending)
    |> put_flash(:error, gettext("Too many wrong codes. Try again in 15 minutes."))
    |> redirect(to: Auth.pending_login_path(conn))
  end
end
