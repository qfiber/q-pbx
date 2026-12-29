defmodule QPBX.Web.CellController do
  @moduledoc """
  A platform admin or a reseller's admin, signed in on the directory, opens a cell there (`open/2`) and comes
  into it with the pass (`enter/2`, `confirm/2`, in the cell; `QPBX.Directory.Passes`). The pass travels in the
  address's fragment, which no server, log or referrer sees, and is confirmed with a click: another site cannot
  sign a browser in unnoticed.
  """
  use QPBX.Web, :controller
  alias QPBX.{Core, Directory, Firewall}
  alias QPBX.Web.{Auth, CellPage, LoginProtection}

  plug :put_view, QPBX.Web.AuthHTML
  plug :cell_only when action in [:enter, :confirm]
  plug LoginProtection when action in [:enter, :confirm]

  @doc "`page` and `id` (`QPBX.Web.CellPage`): where in the cell; none: its first page."
  def open(conn, %{"name" => name} = params) do
    %{current_account: account, current_session: session} = conn.assigns
    home = Auth.home_path(account)

    with {:ok, page} <- CellPage.to(session.account_type, params["page"], params["id"]),
         {:ok, "https://" <> host = address, token} <-
           Directory.issue_pass(name, account, session, page) do
      # A page and not a redirect: the browser would hold that against the form's CSP (form-action).
      render(conn, :to_cell,
        url: address <> ~p"/enter" <> "#pass=" <> token,
        host: host,
        action: home,
        intro: gettext("You are signed in to the cell at this address:"),
        page_title: gettext("Open cell")
      )
    else
      _ ->
        conn
        |> put_flash(:error, gettext("This cell cannot be opened now."))
        |> redirect(to: home)
    end
  end

  def enter(conn, _params), do: render_enter(conn, nil)

  def confirm(conn, params) do
    with {:ok, person} <- Directory.take_pass(params["token"]),
         :ok <- address_allowed(conn, person),
         {:ok, conn} <- Auth.enter(conn, person) do
      # Its failures were expired passes: an office would end up blocked.
      LoginProtection.succeeded(conn, nil)
    else
      {:error, :invalid_pass} -> invalid(conn)
      {:error, reason} -> render_enter(conn, refusal(reason))
    end
  end

  # As for the cell's own platform admins (`QPBX.Web.AdminIP`), before a session starts.
  defp address_allowed(conn, %{kind: "platform_admin"}),
    do: if(Firewall.admin_allowed?(conn.remote_ip), do: :ok, else: {:error, :address})

  defp address_allowed(_conn, _person), do: :ok

  # Counted as a failed sign-in, like a setup link that does not work.
  defp invalid(conn) do
    case LoginProtection.failed(conn) do
      {:halt, conn} ->
        conn

      {:cont, conn} ->
        render_enter(
          conn,
          gettext("This pass was used or has expired. Open the cell on the directory again.")
        )
    end
  end

  defp refusal(:unavailable),
    do: gettext("The directory does not answer. Try again in a few minutes.")

  defp refusal(:address),
    do: gettext("Platform admins cannot sign in to this cell from your address.")

  defp refusal(:no_reseller),
    do: gettext("Your reseller is not in this cell yet. Ask the platform.")

  defp refusal(:suspended), do: gettext("This reseller is suspended. Ask the platform.")

  defp refusal(:own_account),
    do: gettext("This account belongs to this cell itself. Sign in here with its password.")

  defp render_enter(conn, error),
    do: render(conn, :enter, error: error, page_title: gettext("Open cell"))

  # Only in a cell of a directory, and on its own address: not a company's or reseller's.
  defp cell_only(conn, _) do
    if Directory.Reservations.member?() and is_nil(Core.address_owner(conn.host)),
      do: conn,
      else: raise(Phoenix.Router.NoRouteError, conn: conn, router: QPBX.Web.Router)
  end
end
