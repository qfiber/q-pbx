defmodule QPBX.Web.SessionController do
  use QPBX.Web, :controller
  alias QPBX.{Core, Directory}
  alias QPBX.Web.{Auth, LiveHelpers, LoginProtection, SsoController}

  plug :put_view, QPBX.Web.AuthHTML
  plug LoginProtection when action in [:new, :create]
  plug :find_cell when action == :create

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

        {:error, :moving} ->
          render_login(conn, LiveHelpers.moving())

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

  # On the directory of several cells: a company's person goes on to their cell's own address.
  defp find_cell(conn, _) do
    cond do
      not in_a_cell?(conn) ->
        conn

      LoginProtection.human?(conn, conn.params) ->
        conn |> to_cell(conn.params["login"]) |> halt()

      # Not counted: nobody signs in here, which would start an office's count over.
      true ->
        conn
        |> render_login(gettext("The automatic check did not pass. Please try again."))
        |> halt()
    end
  end

  defp to_cell(conn, %{"email" => email}) when is_binary(email) and byte_size(email) <= 255 do
    email = String.trim(email)

    case Directory.login_cell("user_email", email) do
      nil ->
        render_login(
          conn,
          gettext(
            "Signing in is not possible at the moment. Try again later, or ask your provider."
          )
        )

      %{address: "https://" <> host = address} ->
        # In the fragment: no server, log or referrer sees the email. A page and not a redirect: the
        # browser would hold a redirect against the form's CSP (form-action).
        fragment = "#email=" <> URI.encode(email, &URI.char_unreserved?/1)
        url = address <> login_path(conn) <> fragment

        render(conn, :to_cell,
          url: url,
          host: host,
          action: login_path(conn),
          intro: gettext("Your sign-in page is at this address:"),
          page_title: gettext("Log in")
        )
    end
  end

  # Nothing a browser's email field sends.
  defp to_cell(conn, _), do: render_login(conn, nil)

  # Companies live in the cells; the platform's admins and the resellers' sign in here.
  defp in_a_cell?(conn), do: Directory.enabled?() and audience(conn) == :tenant

  defp login_path(conn) do
    case audience(conn) do
      :platform -> ~p"/platform/login"
      :reseller -> ~p"/reseller/login"
      :tenant -> ~p"/login"
    end
  end

  # In a cell, on its shared address or one of a reseller the directory has: back to the directory's email page after a
  # mistyped one, or to where an admin whose account is there opens this cell.
  defp directory(conn) do
    if Directory.Reservations.member?() and not here?(Core.address_owner(conn.host)) do
      path =
        case audience(conn) do
          :platform -> ~p"/platform/cells"
          :reseller -> ~p"/reseller"
          :tenant -> ~p"/login"
        end

      Directory.membership().address <> path
    end
  end

  defp here?(%Core.Reseller{from_directory: copy?}), do: not copy?
  defp here?(owner), do: owner != nil

  defp render_login(conn, error) do
    render(
      conn,
      if(in_a_cell?(conn), do: :find_cell, else: :login),
      [
        form: Phoenix.Component.to_form(%{"email" => ""}, as: :login),
        action: login_path(conn),
        platform?: audience(conn) == :platform,
        platform_login?: QPBX.Firewall.admin_allowed?(conn.remote_ip),
        directory: directory(conn),
        shared_email?: audience(conn) == :tenant,
        # Both said to everyone: a refused email shows nothing about who has an account.
        reseller?: audience(conn) == :reseller,
        some_in_cells?: Directory.enabled?() and audience(conn) == :reseller,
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
