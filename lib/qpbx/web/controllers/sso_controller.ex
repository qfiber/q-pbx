defmodule QPBX.Web.SsoController do
  @moduledoc """
  Single sign-on of a company's users (#92): `/sso/<slug>` sends the browser to the company's
  provider, which sends it back to `/sso/callback`. Both run on the company's portal address
  (`Core.portal_url/1`), the one registered at the provider. The provider does the second factor.
  """
  use QPBX.Web, :controller
  alias QPBX.{Core, Integrations}
  alias QPBX.Web.{Auth, LiveHelpers, LoginProtection}

  plug LoginProtection

  @max_age 600
  @cookie "sso_org"

  def start(conn, %{"org" => slug}) do
    case Core.sso_of(slug) do
      {tenant, settings} -> start(conn, tenant, settings)
      nil -> failed(conn, gettext("This organization does not use single sign-on."))
    end
  end

  defp start(conn, %{slug: slug} = tenant, settings) do
    portal = Core.portal_url(tenant)

    if URI.parse(portal).host == conn.host do
      flow = Integrations.oidc_flow()
      kept = Map.merge(flow, %{org: slug, at: System.os_time(:second)})
      url = Integrations.oidc_authorize_url(settings, callback_url(tenant), flow)
      conn |> put_session(:sso, kept) |> redirect(external: url)
    else
      redirect(conn, external: portal <> ~p"/sso/#{slug}")
    end
  end

  def callback(conn, params) do
    flow = get_session(conn, :sso)
    conn = delete_session(conn, :sso)

    with %{org: slug} <- fresh(flow, params["state"]),
         {tenant, settings} <- Core.sso_of(slug) do
      finish(conn, tenant, result(params, tenant, settings, flow))
    else
      nil -> failed(conn, gettext("This sign-in took too long. Please try again."))
    end
  end

  @doc "The address to register at the provider."
  def callback_url(tenant), do: Core.portal_url(tenant) <> ~p"/sso/callback"

  @doc "The company to offer single sign-on for on this login page (its slug), or nil."
  def org(conn) do
    slug =
      case Core.address_owner(conn.host) do
        %Core.Tenant{slug: slug} -> slug
        _ -> fetch_cookies(conn).cookies[@cookie]
      end

    if Core.sso_of(slug), do: slug
  end

  defp result(%{"code" => code}, tenant, settings, flow) when is_binary(code) do
    with {:ok, claims} <- Integrations.oidc_claims(settings, code, callback_url(tenant), flow),
         do: Core.sso_sign_in(settings, claims)
  end

  defp result(%{"error" => code}, _, _, _) when is_binary(code),
    do: {:error, {:provider, String.slice(code, 0, 100)}}

  defp result(_, _, _, _), do: {:error, :bad_answer}

  # The browser remembers its company: the shared login page then offers its button.
  defp finish(conn, tenant, {:ok, user}) do
    conn
    |> put_resp_cookie(@cookie, tenant.slug,
      max_age: 365 * 86_400,
      http_only: true,
      same_site: "Lax",
      secure: Application.get_env(:qpbx, :secure_cookies, false)
    )
    |> Auth.after_sso(user)
  end

  defp finish(conn, tenant, {:error, reason}),
    do: conn |> Auth.sso_failed(tenant, reason) |> failed(message(reason))

  defp fresh(%{state: state, at: at} = flow, given) when is_binary(given) do
    if Plug.Crypto.secure_compare(state, given) and System.os_time(:second) - at <= @max_age,
      do: flow
  end

  defp fresh(_, _), do: nil

  defp failed(conn, message),
    do: conn |> put_flash(:error, message) |> redirect(to: ~p"/login")

  defp message(:suspended), do: gettext("This organization is suspended. Ask your provider.")
  defp message(:moving), do: LiveHelpers.moving()

  defp message(reason) when reason in [:email_missing, :email_unverified, :email_domain],
    do: gettext("Your organization's portal does not accept this email address.")

  defp message(:no_group),
    do: gettext("Your account is not in a group that may use this portal.")

  defp message(:disabled), do: gettext("Your account is disabled. Ask your administrator.")

  defp message(:no_account),
    do: gettext("You have no account here yet. Ask your administrator.")

  defp message(:other_account),
    do: gettext("This email address belongs to another account. Ask your administrator.")

  defp message(:user_limit),
    do: gettext("Your organization has no room for more users. Ask your administrator.")

  defp message(:directory_unavailable),
    do: gettext("Your account cannot be made at the moment. Try again in a few minutes.")

  defp message({:provider, "access_denied"}),
    do: gettext("The sign-in was cancelled or refused by your organization.")

  defp message(_),
    do: gettext("Single sign-on did not work. Try again, or ask your administrator.")
end
