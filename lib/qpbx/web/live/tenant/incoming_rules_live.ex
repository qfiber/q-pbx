defmodule QPBX.Web.Tenant.IncomingRulesLive do
  @moduledoc """
  Tenant admin: who can call in (`/app/incoming-rules`, `QPBX.Core.InboundRules`). Rules allow,
  block or send elsewhere callers matching a pattern written the way people dial, private
  callers or everyone else, for the whole company or one number. Quick buttons add "allow only
  the callers listed" and "block private callers". "Try a caller" says what would happen
  (`QPBX.Telephony.explain_inbound/3`, the same decision as a real call).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.{DialPattern, InboundRule}
  alias QPBX.Web.Tenant.IncomingRulesParts, as: Parts

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: gettext("Who can call in"),
       number_rule: Core.number_rule(scope),
       dids: scope |> Core.list_dids() |> Enum.filter(&is_nil(&1.alias_of_id)),
       extensions: Core.list_extensions(scope),
       ring_groups: Core.list_ring_groups(scope),
       time_conditions: Core.list_time_conditions(scope),
       ivrs: Core.list_ivrs(scope),
       fax_boxes: Core.list_fax_boxes(scope),
       try_did: "",
       # nil until something is tried (an empty caller is a private one).
       try_caller: nil,
       verdict: nil
     )
     |> load()
     |> new_form(%{"match" => "number", "action" => "block"})}
  end

  defp load(socket),
    do: assign(socket, rules: Core.list_inbound_rules(socket.assigns.current_scope))

  defp new_form(socket, params) do
    cs = Core.change_inbound_rule(%InboundRule{}, params, socket.assigns.number_rule)
    assign(socket, form: to_form(cs, as: :rule), preview: preview(params, socket))
  end

  defp preview(%{"match" => "number", "pattern" => text}, socket) when text not in [nil, ""] do
    case DialPattern.compile(text, socket.assigns.number_rule) do
      {:ok, p} -> {:ok, DialPattern.examples(p, socket.assigns.number_rule)}
      {:error, msg} -> {:error, translate_error(msg)}
    end
  end

  defp preview(_, _), do: nil

  @impl true
  def handle_event("validate", %{"rule" => params}, socket),
    do: {:noreply, new_form(socket, params)}

  def handle_event("add", %{"rule" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.create_inbound_rule(scope, params, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Rule added. It applies to the next call."))
         |> load()
         |> new_form(Map.take(params, ["did_id", "match", "action"]))
         |> recheck()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :insert), as: :rule))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, _} = Core.delete_inbound_rule(scope, Core.get_inbound_rule!(scope, id), actor)
    {:noreply, socket |> put_flash(:info, gettext("Rule removed.")) |> load() |> recheck()}
  end

  # Quick buttons, for the place chosen in the form.
  def handle_event("quick", %{"key" => key}, socket) do
    %{current_scope: scope, current_account: actor, form: form} = socket.assigns
    did_id = form[:did_id].value

    attrs =
      case key do
        "only_listed" ->
          %{
            did_id: did_id,
            match: "everyone",
            action: "block",
            name: gettext("Anyone not listed")
          }

        "no_private" ->
          %{did_id: did_id, match: "private", action: "block", name: gettext("Private callers")}
      end

    case Core.create_inbound_rule(scope, attrs, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Rule added. It applies to the next call."))
         |> load()
         |> recheck()}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, gettext("There is already a rule for those callers there."))}
    end
  end

  def handle_event("try", %{"try" => %{"did" => did, "caller" => caller}}, socket),
    do: {:noreply, socket |> assign(try_did: did, try_caller: caller) |> recheck()}

  defp recheck(%{assigns: %{try_caller: nil}} = socket), do: assign(socket, verdict: nil)

  defp recheck(%{assigns: a} = socket) do
    did_id = if a.try_did == "", do: nil, else: a.try_did
    assign(socket, verdict: QPBX.Telephony.explain_inbound(a.current_scope, did_id, a.try_caller))
  end

  # The company's rules first, then each number that has its own.
  defp sections(rules, dids) do
    of = fn id -> Enum.filter(rules, &(&1.did_id == id)) end
    [{nil, of.(nil)}] ++ for(d <- dids, (r = of.(d.id)) != [], do: {d, r})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Who can call in")}
        <:subtitle>
          {gettext(
            "Allow, block or send elsewhere the calls that come in from outside, by who is calling. Calls inside the company are never affected."
          )}
        </:subtitle>
      </.header>

      <div class="grid xl:grid-cols-2 gap-6 items-start">
        <div class="space-y-6">
          <Parts.try_box
            dids={@dids}
            try_did={@try_did}
            try_caller={@try_caller}
            verdict={@verdict}
            number_rule={@number_rule}
          />
          <Parts.rule_form
            form={@form}
            dids={@dids}
            number_rule={@number_rule}
            preview={@preview}
            extensions={@extensions}
            ring_groups={@ring_groups}
            time_conditions={@time_conditions}
            ivrs={@ivrs}
            fax_boxes={@fax_boxes}
          />
        </div>

        <div class="space-y-4" id="incoming-rules">
          <p class="text-sm text-muted">
            {gettext(
              "The most exact pattern wins, the number's own rule before the company's; then the rule for private callers; then the one for everyone else. No rule: the call is let in."
            )}
          </p>
          <Parts.rules_card
            :for={{did, rules} <- sections(@rules, @dids)}
            did={did}
            rules={rules}
            number_rule={@number_rule}
          />
        </div>
      </div>
    </Layouts.app>
    """
  end
end
