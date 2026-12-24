defmodule QPBX.Web.Scim do
  @moduledoc """
  A user as SCIM 2.0 JSON (RFC 7643) and back. What a directory sends, a whole user or a list of
  PATCH operations, in the shapes Entra ID, Okta and others use, becomes the attributes of
  `QPBX.Core.create_scim_user/2`; attributes Q-PBX does not keep are ignored.
  """
  alias QPBX.Core.User

  @user "urn:ietf:params:scim:schemas:core:2.0:User"
  @fields %{
    "username" => :user_name,
    "externalid" => :external_id,
    "id" => :id,
    "emails" => :email,
    "emails.value" => :email
  }

  def user_schema, do: @user

  def render(%User{} = u) do
    %{
      schemas: [@user],
      id: u.id,
      externalId: u.scim_external_id,
      userName: u.scim_username || u.email,
      displayName: u.name,
      name: %{formatted: u.name},
      emails: [%{value: u.email, type: "work", primary: true}],
      active: is_nil(u.disabled_at),
      meta: %{
        resourceType: "User",
        created: u.inserted_at,
        lastModified: u.updated_at,
        location: QPBX.Web.Endpoint.url() <> "/scim/v2/Users/" <> u.id
      }
    }
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  @doc "`attribute eq \"value\"`, the one filter directories use: `{:ok, {field, value}}`, `{:ok, nil}` or `:error`."
  def filter(nil), do: {:ok, nil}

  def filter(text) when is_binary(text) do
    with [_, name, value] <- Regex.run(~r/^\s*([\w.:]+)\s+eq\s+"([^"]*)"\s*$/i, text),
         field when field != nil <- @fields[key(name)] do
      {:ok, {field, value}}
    else
      _ -> :error
    end
  end

  def filter(_), do: :error

  @doc "The attributes of a whole user (POST, PUT). A user name that is an address serves as the email."
  def attrs(%{} = body) do
    attrs = body |> flat() |> to_attrs()

    if is_nil(attrs[:email]) and String.contains?(attrs[:user_name] || "", "@"),
      do: Map.put(attrs, :email, attrs.user_name),
      else: attrs
  end

  @doc "The attributes a PATCH changes: `{:ok, attrs}` or `:error`."
  def patch(%{"Operations" => ops}) when is_list(ops) do
    if Enum.all?(ops, &operation?/1),
      do:
        {:ok, ops |> Enum.map(&operation/1) |> Enum.reduce(%{}, &Map.merge(&2, &1)) |> to_attrs()},
      else: :error
  end

  def patch(_), do: :error

  defp operation?(%{"op" => op} = o) when is_binary(op) do
    path = o["path"]

    (is_binary(path) or (is_nil(path) and is_map(o["value"]))) and
      String.downcase(op) in ~w(add replace remove)
  end

  defp operation?(_), do: false

  defp operation(%{"op" => op, "path" => path} = o) when is_binary(path) do
    if String.downcase(op) == "remove",
      do: if(key(path) == "externalid", do: %{"externalid" => nil}, else: %{}),
      else: flat(%{path => o["value"]})
  end

  defp operation(%{"value" => value}), do: flat(value)

  # {"name": {"givenName": x}} and "name.givenName": x alike, names in any case.
  defp flat(map) do
    for {k, v} <- map, pair <- pair(key(k), v), into: %{}, do: pair
  end

  defp pair("name", %{} = name), do: for({k, v} <- name, do: {"name." <> key(k), v})
  defp pair("emails", list) when is_list(list), do: [{"emails", primary(list)}]
  # emails[type eq "work"].value; another type's address is not the one people sign in with.
  defp pair("emails[" <> rest, v),
    do: if(rest =~ ~r/"work"|primary/, do: [{"emails", v}], else: [])

  defp pair(k, v), do: [{k, v}]

  defp primary(list) do
    list = Enum.filter(list, &is_map/1)

    chosen =
      Enum.find(list, &(&1["primary"] in [true, "true", "True"])) ||
        Enum.find(list, &(&1["type"] == "work")) || List.first(list) || %{}

    chosen["value"]
  end

  defp key(k),
    do: k |> String.downcase() |> String.replace_prefix(String.downcase(@user) <> ":", "")

  defp to_attrs(flat) do
    %{
      user_name: text(flat["username"]),
      email: text(flat["emails"]),
      name: name(flat),
      active: active(flat["active"])
    }
    |> Map.reject(fn {_, v} -> is_nil(v) end)
    |> then(
      &if(is_map_key(flat, "externalid"),
        do: Map.put(&1, :external_id, text(flat["externalid"])),
        else: &1
      )
    )
  end

  defp name(flat) do
    both = for k <- ["name.givenname", "name.familyname"], v = text(flat[k]), do: v

    name =
      text(flat["displayname"]) || text(flat["name.formatted"]) ||
        if(length(both) == 2, do: Enum.join(both, " "))

    name && String.slice(name, 0, 200)
  end

  defp text(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  defp text(_), do: nil

  # Entra ID sends "False" in words.
  defp active(v) when is_boolean(v), do: v
  defp active(v) when is_binary(v), do: %{"true" => true, "false" => false}[String.downcase(v)]
  defp active(_), do: nil
end
