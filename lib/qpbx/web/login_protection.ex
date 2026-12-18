defmodule QPBX.Web.LoginProtection do
  @moduledoc """
  Guards the login, 2FA and setup pages: blocked client IPs get HTTP 429 (limits in
  `QPBX.Core.LoginGuard`), forms carry the installation's human check (`QPBX.Web.Captcha`),
  and failures are counted. Every form carries the human check. IPs in a platform allow entry
  with scope "login" (Firewall page, "Sign-in limits") are never blocked by the limits; an
  account's wrong 2FA codes are limited from them too.
  """
  @behaviour Plug
  use Gettext, backend: QPBX.Web.Gettext
  import Plug.Conn
  import Phoenix.Controller
  alias QPBX.Core
  alias QPBX.Web.Captcha

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = assign(conn, :login_exempt, QPBX.Firewall.allowlisted?(conn.remote_ip, "login"))

    case conn.assigns.login_exempt || Core.login_check(conn.remote_ip) do
      {:blocked, until} -> conn |> blocked(until) |> halt()
      _ -> conn
    end
  end

  @doc """
  Counts a failure. Returns the conn, or a 429 response (halted) when the IP is now blocked.
  An exempt IP is never blocked, but its failures still count for the account.
  """
  def failed(conn, account \\ nil, kind \\ :password) do
    exempt? = conn.assigns.login_exempt

    case Core.login_failed(conn.remote_ip, account, kind, not exempt?) do
      {:blocked, until} -> {:halt, conn |> blocked(until) |> halt()}
      _ -> {:cont, conn}
    end
  end

  @doc """
  Signed in (the second step passed): the IP's count starts over, and the account's wrong 2FA
  codes. Not after the password alone, or wrong codes could be spread between correct passwords.
  """
  def succeeded(conn, account) do
    unless conn.assigns.login_exempt, do: Core.login_succeeded(conn.remote_ip, account)
    conn
  end

  @doc "Whether the human check passed (always true with provider `:none`)."
  def human?(conn, params), do: Captcha.verify(params, conn.remote_ip) == :ok

  @doc "Assigns for rendering the check in a form."
  def captcha_assigns(_conn) do
    [captcha_challenge: if(Captcha.pow?(), do: QPBX.Web.Captcha.Pow.challenge())]
  end

  defp blocked(conn, until) do
    conn
    |> put_status(429)
    |> put_view(QPBX.Web.AuthHTML)
    |> render(:blocked, until: until, page_title: gettext("Too many attempts"))
  end
end
