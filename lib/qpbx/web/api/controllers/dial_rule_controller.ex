defmodule QPBX.Web.Api.DialRuleController do
  @moduledoc """
  Who can call what (tenant keys, `QPBX.Core.DialRules`): allow and block rules, permission
  groups, and a check of what would happen to a number.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.{DialGroup, DialRule}
  alias QPBX.Web.Tenant.DialRulesParts

  @rule Schemas.of(DialRule, "DialRule")
  @rule_input Schemas.input(DialRule, "DialRuleInput", ~w(pattern action))
  @group Schemas.of(DialGroup, "DialGroup")
  @group_input Schemas.input(DialGroup, "DialGroupInput", ~w(name))
  @tag "Dial rules"

  def operation(:index),
    do:
      op(@tag, "List dial rules", "read", :tenant,
        params: Page.params(),
        response: {:list, @rule}
      )

  def operation(:create),
    do:
      op(
        @tag,
        "Add a rule: a pattern as people dial it (052XXXXXXX; X any digit, N 2-9, Z 1-9, [2-4], a final . for anything after), allow or block, for everyone (target_type tenant), a group or an extension",
        "write",
        :tenant,
        body: @rule_input,
        status: 201,
        response: @rule
      )

  def operation(:update),
    do: op(@tag, "Change a dial rule", "write", :tenant, body: @rule_input, response: @rule)

  def operation(:delete), do: op(@tag, "Remove a dial rule", "write", :tenant, response: nil)

  def operation(:groups),
    do:
      op(@tag, "List permission groups", "read", :tenant,
        params: Page.params(),
        response: {:list, @group}
      )

  def operation(:create_group),
    do:
      op(
        @tag,
        "Add a permission group (an extension is in one group: adding it moves it)",
        "write",
        :tenant,
        body: @group_input,
        status: 201,
        response: @group
      )

  def operation(:update_group),
    do:
      op(
        @tag,
        "Rename a group or set its extensions (the list given replaces it)",
        "write",
        :tenant,
        body: @group_input,
        response: @group
      )

  def operation(:delete_group),
    do: op(@tag, "Remove a permission group and its rules", "write", :tenant, response: nil)

  def operation(:check),
    do:
      op(
        @tag,
        "What would happen if an extension (or the company's routing) dialled a number",
        "read",
        :tenant,
        body: %{
          "x-name": "DialCheckInput",
          type: "object",
          required: ["number"],
          properties: %{
            number: %{type: "string", description: "As dialled, e.g. 0521234567 or +972521234567"},
            extension: %{
              type: "string",
              description: "Extension number; empty: the company's routing"
            }
          }
        },
        response: %{
          type: "object",
          properties: %{
            result: %{
              type: "string",
              enum:
                ~w(allowed blocked class_refused no_route own_number internal emergency invalid)
            },
            number: %{type: "string"},
            rule: %{type: ["object", "null"]},
            level: %{type: ["string", "null"], enum: ["extension", "group", "tenant", nil]},
            route: %{type: "string"},
            trunks: %{type: "array", items: %{type: "string"}},
            explanation: %{type: "string"}
          }
        }
      )

  def index(conn, params), do: paged(conn, Core.list_dial_rules(scope(conn)), params)

  def create(conn, params) do
    with {:ok, r} <- Core.create_dial_rule(scope(conn), params, actor(conn)),
         do: data(conn, r, 201)
  end

  def update(conn, %{"id" => id} = params) do
    r = Core.get_dial_rule!(scope(conn), id)

    with {:ok, r} <- Core.update_dial_rule(scope(conn), r, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, r)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_dial_rule(scope(conn), Core.get_dial_rule!(scope(conn), id), actor(conn)),
        204
      )

  def groups(conn, params), do: paged(conn, Core.list_dial_groups(scope(conn)), params)

  def create_group(conn, params) do
    with {:ok, g} <- Core.create_dial_group(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update_group(conn, %{"id" => id} = params) do
    g = Core.get_dial_group!(scope(conn), id)

    with {:ok, g} <-
           Core.update_dial_group(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete_group(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_dial_group(scope(conn), Core.get_dial_group!(scope(conn), id), actor(conn)),
        204
      )

  def check(conn, %{"number" => number} = params) when is_binary(number) do
    s = scope(conn)

    case extension_id(s, params["extension"]) do
      {:ok, ext_id} ->
        v = QPBX.Telephony.explain_dial(s, ext_id, number)
        data(conn, render_check(v, Core.number_rule(s)))

      :error ->
        reply(conn, {:error, {:bad_request, "extension: no such extension"}})
    end
  end

  def check(conn, _), do: reply(conn, {:error, {:bad_request, "number: required"}})

  defp extension_id(_s, e) when e in [nil, ""], do: {:ok, nil}

  defp extension_id(s, number) do
    case Enum.find(Core.list_extensions(s), &(&1.number == to_string(number))) do
      nil -> :error
      e -> {:ok, e.id}
    end
  end

  defp render_check(v, number_rule) do
    rule = v[:rule] && Map.take(v.rule, [:id, :name, :pattern, :action])

    %{
      result: v.result,
      number: v[:e164] || v[:number],
      rule: rule,
      level: v[:level],
      route: v[:route],
      trunks: v[:trunks],
      explanation:
        DialRulesParts.sentence(v, number_rule) |> String.replace(~r/[\x{2068}\x{2069}]/u, "")
    }
    |> Map.reject(fn {_, val} -> is_nil(val) end)
  end

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
