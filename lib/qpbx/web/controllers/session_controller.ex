defmodule QPBX.Web.SessionController do
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Web.{Auth, LoginProtection, SsoController}

  plug :put_view, QPBX.Web.AuthHTML
  plug LoginProtection when action in [:new, :create]

  def new(conn, _params), do: render_login(conn, nil)

  def create(conn, %{"login" => %{"email" => email, "password" => password}} = params) do
    if LoginProtection.human?(conn, params) do
      case conn |> audience() |> authenticate(email, password) |> of_address(conn) do
        {:ok, account} ->
          Auth.after_password(conn, account)

        :error ->
          wrong_password(conn, email)

        {:error, :suspended} ->
          render_login(conn, suspended(audience(conn)))

        {:error, :disabled} ->
          render_login(conn, gettext("Your account is disabled. Ask your administrator."))

        {:error, :sso_only} ->
          render_login(conn, gettext("Your organization signs in with single sign-on."))
      end
    else
      fail(conn, nil, gettext("The automatic check did not pass. Please try again."))
    end
  end

  # Counted against an account of the kind this page signs in only.
  defp wrong_password(conn, email) do
    kind =
      case audience(conn) do
        :platform -> :platform_admin
        :reseller -> :reseller_admin
        :tenant -> :user
      end

    account = Core.find_account_by_email(email, kind)
    Auth.login_failed(conn, account, :password)
    fail(conn, account, gettext("Wrong email or password."))
  end

  defp authenticate(:platform, email, password),
    do: Core.authenticate_platform_admin(email, password)

  defp authenticate(:reseller, email, password),
    do: Core.authenticate_reseller_admin(email, password)

  defp authenticate(:tenant, email, password) do
    with {:ok, user} <- Core.authenticate_user(email, password) do
      if Core.sso_only?(user), do: {:error, :sso_only}, else: {:ok, user}
    end
  end

  # On a reseller's own address, its admins only.
  defp of_address({:ok, %Core.ResellerAdmin{reseller_id: id}} = ok, conn) do
    case Core.address_owner(conn.host) do
      %Core.Reseller{id: other} when other != id -> :error
      _ -> ok
    end
  end

  defp of_address(result, _conn), do: result

  defp suspended(:reseller), do: gettext("This reseller is suspended. Ask the platform.")
  defp suspended(_), do: gettext("This organization is suspended. Ask your provider.")

  defp fail(conn, account, message) do
    case LoginProtection.failed(conn, account) do
      {:halt, conn} -> conn
      {:cont, conn} -> render_login(conn, message)
    end
  end

  def delete(conn, _params), do: Auth.log_out(conn)

  defp render_login(conn, error) do
    platform? = audience(conn) == :platform

    action =
      case audience(conn) do
        :platform -> ~p"/platform/login"
        :reseller -> ~p"/reseller/login"
        :tenant -> ~p"/login"
      end

    render(
      conn,
      :login,
      [
        form: Phoenix.Component.to_form(%{"email" => ""}, as: :login),
        action: action,
        platform?: platform?,
        sso: if(audience(conn) == :tenant, do: SsoController.org(conn)),
        error: error,
        page_title: gettext("Log in")
      ] ++ LoginProtection.captcha_assigns(conn)
    )
  end

  defp audience(%{path_info: ["platform", "login"]}), do: :platform
  defp audience(%{path_info: ["reseller", "login"]}), do: :reseller
  defp audience(_conn), do: :tenant
end
