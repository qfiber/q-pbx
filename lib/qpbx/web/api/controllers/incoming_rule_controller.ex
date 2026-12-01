defmodule QPBX.Web.Api.IncomingRuleController do
  @moduledoc """
  Who can call in (tenant keys, `QPBX.Core.InboundRules`): allow, block or send-elsewhere rules
  for calls from outside, and a check of what would happen to a caller.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.InboundRule
  alias QPBX.Web.Tenant.IncomingRulesParts

  @rule Schemas.of(InboundRule, "IncomingRule")
  @rule_input Schemas.input(InboundRule, "IncomingRuleInput", ~w(match action))
  @tag "Incoming call rules"

  def operation(:index),
    do:
      op(@tag, "List incoming call rules", "read", :tenant,
        params: Page.params(),
        response: {:list, @rule}
      )

  def operation(:create),
    do:
      op(
        @tag,
        "Add a rule for calls from outside: did_id (one number; empty: every number), match (number with a pattern as people dial it, private for no caller ID or withheld, everyone for anyone else), action (allow, block, or send with destination_type, destination_id or destination_number as for a number's destination). The most exact pattern wins, the number's own before the company's; then private; then everyone; no rule: let in",
        "write",
        :tenant,
        body: @rule_input,
        status: 201,
        response: @rule
      )

  def operation(:update),
    do:
      op(@tag, "Change an incoming call rule", "write", :tenant,
        body: @rule_input,
        response: @rule
      )

  def operation(:delete),
    do: op(@tag, "Remove an incoming call rule", "write", :tenant, response: nil)

  def operation(:check),
    do:
      op(
        @tag,
        "What the rules would do with a caller calling one of the numbers (or any)",
        "read",
        :tenant,
        body: %{
          "x-name": "IncomingCheckInput",
          type: "object",
          properties: %{
            caller: %{
              type: "string",
              description: "The caller's number as given; empty: a private caller"
            },
            number: %{
              type: "string",
              description: "One of the tenant's numbers; empty: the company's rules"
            }
          }
        },
        response: %{
          type: "object",
          properties: %{
            result: %{type: "string", enum: ~w(allowed blocked sent invalid)},
            caller: %{type: "string", description: "E.164, or private"},
            rule: %{type: ["object", "null"]},
            explanation: %{type: "string"}
          }
        }
      )

  def index(conn, params), do: paged(conn, Core.list_inbound_rules(scope(conn)), params)

  def create(conn, params) do
    with {:ok, r} <- Core.create_inbound_rule(scope(conn), params, actor(conn)),
         do: data(conn, r, 201)
  end

  def update(conn, %{"id" => id} = params) do
    r = Core.get_inbound_rule!(scope(conn), id)

    with {:ok, r} <-
           Core.update_inbound_rule(scope(conn), r, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, r)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_inbound_rule(
          scope(conn),
          Core.get_inbound_rule!(scope(conn), id),
          actor(conn)
        ),
        204
      )

  def check(conn, params) do
    s = scope(conn)

    case did_id(s, params["number"]) do
      {:ok, did_id} ->
        v = QPBX.Telephony.explain_inbound(s, did_id, params["caller"])
        data(conn, render_check(v, Core.number_rule(s)))

      :error ->
        reply(conn, {:error, {:bad_request, "number: not one of this tenant's numbers"}})
    end
  end

  defp did_id(_s, n) when n in [nil, ""], do: {:ok, nil}

  defp did_id(s, number) do
    with {:ok, e164} <- Core.to_e164(s, to_string(number)),
         %{} = d <- Enum.find(Core.list_dids(s), &(&1.number == e164)) do
      {:ok, d.id}
    else
      _ -> :error
    end
  end

  defp render_check(v, number_rule) do
    %{
      result: v.result,
      caller: v[:caller] && to_string(v.caller),
      rule:
        v[:rule] &&
          Map.take(v.rule, [:id, :name, :did_id, :match, :pattern, :action, :destination]),
      explanation:
        IncomingRulesParts.sentence(v, number_rule) |> String.replace(~r/[\x{2068}\x{2069}]/u, "")
    }
    |> Map.reject(fn {_, val} -> is_nil(val) end)
  end

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
