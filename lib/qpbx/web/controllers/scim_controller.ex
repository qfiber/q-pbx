defmodule QPBX.Web.ScimController do
  @moduledoc """
  SCIM 2.0 (RFC 7644) for a company's directory (#92, `docs/SSO.md`): `/scim/v2/Users` with the
  token made on the Single sign-on page. Groups are not kept (always an empty list): roles come
  from the groups in the sign-in. Limited to the platform's API requests a minute per company.
  """
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Web.Api.RateLimit
  alias QPBX.Web.Scim

  plug :authenticate

  @list "urn:ietf:params:scim:api:messages:2.0:ListResponse"
  @error "urn:ietf:params:scim:api:messages:2.0:Error"
  @max_page 200

  defp authenticate(conn, _) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, settings} <- Core.authenticate_scim(String.trim(token)) do
      limited(conn, settings)
    else
      {:error, :suspended} ->
        conn |> error(403, "This organization is suspended.") |> halt()

      {:error, :moving} ->
        conn
        |> error(
          503,
          "This organization is moving to another server; try again in a few minutes."
        )
        |> halt()

      _ ->
        conn |> error(401, "A valid token is required.") |> halt()
    end
  end

  defp limited(conn, settings) do
    case RateLimit.hit(
           {:scim, settings.tenant_id},
           Core.platform_limits().api_requests_per_minute
         ) do
      {:ok, _} ->
        assign(conn, :settings, settings)

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", to_string(seconds))
        |> error(429, "Too many requests; retry later.")
        |> halt()
    end
  end

  def index(conn, params) do
    start = max(number(params["startIndex"], 1), 1)
    count = params["count"] |> number(100) |> max(0) |> min(@max_page)

    case Scim.filter(params["filter"]) do
      {:ok, filter} ->
        {total, users} = Core.scim_users(conn.assigns.settings, filter, start - 1, count)
        list(conn, Enum.map(users, &Scim.render/1), total, start)

      :error ->
        error(conn, 400, "Only filters such as userName eq \"x\" work.", "invalidFilter")
    end
  end

  def show(conn, %{"id" => id}), do: with_user(conn, id, &json(conn, 200, Scim.render(&1)))

  def create(conn, params) do
    case Scim.attrs(params) do
      %{user_name: _, email: _} = attrs ->
        reply(conn, Core.create_scim_user(conn.assigns.settings, attrs), 201)

      _ ->
        error(conn, 400, "userName and an email address are required.", "invalidValue")
    end
  end

  def replace(conn, %{"id" => id} = params), do: change(conn, id, Scim.attrs(params))

  def update(conn, %{"id" => id} = params) do
    case Scim.patch(params) do
      {:ok, attrs} -> change(conn, id, attrs)
      :error -> error(conn, 400, "The operations could not be read.", "invalidSyntax")
    end
  end

  defp change(conn, id, attrs) do
    with_user(
      conn,
      id,
      &reply(conn, Core.update_scim_user(conn.assigns.settings, &1, attrs), 200)
    )
  end

  def delete(conn, %{"id" => id}) do
    with_user(conn, id, fn user ->
      case Core.delete_scim_user(conn.assigns.settings, user) do
        {:ok, _} -> send_resp(conn, 204, "")
        error -> reply(conn, error, 200)
      end
    end)
  end

  def groups(conn, _), do: list(conn, [], 0, 1)

  def config(conn, _) do
    no = %{supported: false}

    json(conn, 200, %{
      schemas: ["urn:ietf:params:scim:schemas:core:2.0:ServiceProviderConfig"],
      patch: %{supported: true},
      bulk: Map.merge(no, %{maxOperations: 0, maxPayloadSize: 0}),
      filter: %{supported: true, maxResults: @max_page},
      changePassword: no,
      sort: no,
      etag: no,
      authenticationSchemes: [
        %{
          type: "oauthbearertoken",
          name: "Bearer token",
          description: "Made on the Single sign-on page"
        }
      ]
    })
  end

  def resource_types(conn, _) do
    user = %{
      schemas: ["urn:ietf:params:scim:schemas:core:2.0:ResourceType"],
      id: "User",
      name: "User",
      endpoint: "/Users",
      schema: Scim.user_schema()
    }

    list(conn, [user], 1, 1)
  end

  def schemas(conn, _) do
    attributes =
      for {name, type} <- [
            userName: "string",
            externalId: "string",
            displayName: "string",
            name: "complex",
            emails: "complex",
            active: "boolean"
          ],
          do: %{name: name, type: type, multiValued: name == :emails, required: name == :userName}

    user = %{
      schemas: ["urn:ietf:params:scim:schemas:core:2.0:Schema"],
      id: Scim.user_schema(),
      name: "User",
      attributes: attributes
    }

    list(conn, [user], 1, 1)
  end

  def unknown(conn, _), do: error(conn, 404, "Not found.")

  defp with_user(conn, id, fun) do
    case Core.scim_user(conn.assigns.settings, id) do
      {:ok, user} -> fun.(user)
      _ -> error(conn, 404, "No such user.")
    end
  end

  defp reply(conn, {:ok, user}, status), do: json(conn, status, Scim.render(user))

  defp reply(conn, {:error, :taken}, _),
    do: error(conn, 409, "The user name or email address is in use.", "uniqueness")

  defp reply(conn, {:error, :email_domain}, _),
    do:
      error(
        conn,
        400,
        "The email address is not in the domains set for single sign-on.",
        "invalidValue"
      )

  defp reply(conn, {:error, :last_admin}, _),
    do: error(conn, 400, "The organization needs at least one admin.", "mutability")

  defp reply(conn, {:error, :user_limit}, _),
    do: error(conn, 403, "The organization's plan allows no more users.")

  defp reply(conn, {:error, :directory_unavailable}, _),
    do: error(conn, 503, "Nothing can be added at the moment; try again in a few minutes.")

  defp reply(conn, {:error, :not_found}, _), do: error(conn, 404, "No such user.")
  defp reply(conn, {:error, _}, _), do: error(conn, 400, "A value is not valid.", "invalidValue")

  defp list(conn, resources, total, start) do
    json(conn, 200, %{
      schemas: [@list],
      totalResults: total,
      startIndex: start,
      itemsPerPage: length(resources),
      Resources: resources
    })
  end

  defp error(conn, status, detail, type \\ nil) do
    body = %{schemas: [@error], status: to_string(status), detail: detail}
    json(conn, status, if(type, do: Map.put(body, :scimType, type), else: body))
  end

  defp json(conn, status, body) do
    conn
    |> put_resp_content_type("application/scim+json")
    |> send_resp(status, Jason.encode!(body))
  end

  defp number(text, default) do
    case is_binary(text) && Integer.parse(text) do
      {n, _} -> n
      _ -> default
    end
  end
end
