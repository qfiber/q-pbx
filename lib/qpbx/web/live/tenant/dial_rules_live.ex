defmodule QPBX.Web.Tenant.DialRulesLive do
  @moduledoc """
  Tenant admin: who can call what (`/app/dial-rules`, `QPBX.Core.DialRules`). Rules allow or
  block numbers written the way people dial (`077XXXXXXXX`), for everyone, a permission group
  or one extension; a pattern shows what it matches as it is typed. Presets add common rules
  in one click. "Try a number" says what would happen (`QPBX.Telephony.explain_dial/3`, the
  same decision as a real call).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.{DialPattern, DialRule}
  alias QPBX.Web.Tenant.DialRuleExtras
  alias QPBX.Web.Tenant.DialRulesParts, as: Text

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: gettext("Who can call what"),
       number_rule: Core.number_rule(scope),
       emergency: Core.emergency_numbers(scope.tenant_id),
       extensions: Core.list_extensions(scope),
       time_conditions: Core.list_time_conditions(scope),
       pins: "",
       who: "tenant",
       try_who: "",
       try_number: "",
       verdict: nil,
       group_form: to_form(Core.change_dial_group(%Core.DialGroup{}), as: :group)
     )
     |> load()
     |> new_form(%{"action" => "allow"})}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    assign(socket, rules: Core.list_dial_rules(scope), groups: Core.list_dial_groups(scope))
  end

  defp new_form(socket, params) do
    cs = Core.change_dial_rule(%DialRule{}, with_pins(params), socket.assigns.number_rule)

    assign(socket,
      form: to_form(cs, as: :rule),
      preview: preview(params["pattern"], socket),
      pins: params["pins_text"] || ""
    )
  end

  # The PINs typed one per line (#88).
  defp with_pins(params), do: Map.put(params, "pins", DialRuleExtras.pins(params["pins_text"]))

  # What a pattern matches, as it is typed: {:ok, examples} or {:error, message}.
  defp preview(text, socket) when is_binary(text) and text != "" do
    case DialPattern.compile(text, socket.assigns.number_rule) do
      {:ok, p} -> {:ok, DialPattern.examples(p, socket.assigns.number_rule)}
      {:error, msg} -> {:error, translate_error(msg)}
    end
  end

  defp preview(_, _), do: nil

  ## Rules

  @impl true
  def handle_event("validate", %{"rule" => params}, socket) do
    {:noreply, socket |> assign(who: params["who"] || socket.assigns.who) |> new_form(params)}
  end

  def handle_event("add", %{"rule" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    attrs = params |> with_pins() |> Map.merge(target(params["who"]))

    case Core.create_dial_rule(scope, attrs, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Rule added. It applies to the next call."))
         |> load()
         |> new_form(%{"who" => params["who"], "action" => params["action"]})
         |> recheck()}

      {:error, cs} ->
        {:noreply,
         assign(socket,
           form: to_form(Map.put(cs, :action, :insert), as: :rule),
           pins: params["pins_text"] || ""
         )}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, _} = Core.delete_dial_rule(scope, Core.get_dial_rule!(scope, id), actor)
    {:noreply, socket |> put_flash(:info, gettext("Rule removed.")) |> load() |> recheck()}
  end

  def handle_event("preset", %{"key" => key}, socket) do
    %{current_scope: scope, current_account: actor, who: who} = socket.assigns
    %{"target_type" => type, "target_id" => id} = target(who)

    case Core.apply_dial_preset(scope, key, type, id, Text.preset_names(), actor) do
      {:ok, 0} ->
        {:noreply, put_flash(socket, :info, gettext("Those rules are already there."))}

      {:ok, n} ->
        {:noreply,
         socket
         |> put_flash(:info, ngettext("1 rule added.", "%{count} rules added.", n))
         |> load()
         |> recheck()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("That preset could not be added."))}
    end
  end

  ## Try a number

  def handle_event("try", %{"try" => %{"who" => who, "number" => number}}, socket) do
    {:noreply, socket |> assign(try_who: who, try_number: number) |> recheck()}
  end

  ## Groups

  def handle_event("add_group", %{"group" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.create_dial_group(scope, params, actor) do
      {:ok, g} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Group %{name} added. Add its extensions and its rules.", name: g.name)
         )
         |> assign(group_form: to_form(Core.change_dial_group(%Core.DialGroup{}), as: :group))
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, group_form: to_form(Map.put(cs, :action, :insert), as: :group))}
    end
  end

  def handle_event("member", %{"group" => gid} = params, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    group = Core.get_dial_group!(scope, gid)

    ids =
      case params do
        %{"add" => id} when id != "" -> group.extension_ids ++ [id]
        %{"remove" => id} -> group.extension_ids -- [id]
        _ -> group.extension_ids
      end

    case Core.update_dial_group(scope, group, %{extension_ids: ids}, actor) do
      {:ok, _} ->
        {:noreply, socket |> load() |> recheck()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("That extension could not be added."))}
    end
  end

  def handle_event("delete_group", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, g} = Core.delete_dial_group(scope, Core.get_dial_group!(scope, id), actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("Group %{name} removed with its rules.", name: g.name))
     |> load()
     |> recheck()}
  end

  # "tenant", "group:<id>" or "extension:<id>" (one select for who a rule is for).
  defp target("group:" <> id), do: %{"target_type" => "group", "target_id" => id}
  defp target("extension:" <> id), do: %{"target_type" => "extension", "target_id" => id}
  defp target(_), do: %{"target_type" => "tenant", "target_id" => nil}

  defp recheck(%{assigns: %{try_number: n}} = socket) when n in [nil, ""],
    do: assign(socket, verdict: nil)

  defp recheck(%{assigns: a} = socket) do
    ext_id = blank_to_nil(a.try_who)
    assign(socket, verdict: QPBX.Telephony.explain_dial(a.current_scope, ext_id, a.try_number))
  end

  defp who_options(extensions, groups) do
    [{gettext("Everyone"), "tenant"}] ++
      if(groups == [],
        do: [],
        else: [{gettext("Permission groups"), for(g <- groups, do: {g.name, "group:" <> g.id})}]
      ) ++
      [
        {gettext("Extensions"),
         for(e <- extensions, do: {"#{e.number} #{e.name}", "extension:" <> e.id})}
      ]
  end

  # The rules by who they are for: everyone first, then groups, then extensions with rules.
  defp sections(rules, groups, extensions) do
    of = fn type, id -> Enum.filter(rules, &(&1.target_type == type and &1.target_id == id)) end

    [{:tenant, nil, of.("tenant", nil)}] ++
      for(g <- groups, do: {:group, g, of.("group", g.id)}) ++
      for(e <- extensions, (r = of.("extension", e.id)) != [], do: {:extension, e, r})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Who can call what")}
        <:subtitle>
          {gettext(
            "Allow or block numbers, written the way you dial them. Only allowed numbers can be called; emergency numbers always can."
          )}
        </:subtitle>
      </.header>

      <div class="grid xl:grid-cols-2 gap-6 items-start">
        <div class="space-y-6">
          <Text.try_box
            who_options={who_options(@extensions, @groups)}
            try_who={@try_who}
            try_number={@try_number}
            verdict={@verdict}
            rule={@number_rule}
          />
          <Text.rule_form
            form={@form}
            who_options={who_options(@extensions, @groups)}
            who={@who}
            preview={@preview}
            presets={Core.dial_presets(@number_rule)}
            time_conditions={@time_conditions}
            pins={@pins}
          />
          <Text.group_form form={@group_form} />
        </div>

        <div class="space-y-4" id="dial-rules">
          <p class="text-sm text-muted">
            {gettext(
              "The most specific rule wins: an extension's own rules first, then its group's, then everyone's; among those, the most exact pattern. A number no rule allows is blocked."
            )}
          </p>
          <p
            :if={not Enum.any?(@rules, &(&1.action == "allow"))}
            id="nothing-allowed"
            class="rounded-[12px] border border-warning/40 bg-warning/10 p-4 text-sm"
          >
            {gettext(
              "No rule allows an outside number yet, so only emergency numbers and numbers inside the organization can be called. Add a rule or a preset."
            )}
          </p>
          <Text.emergency_card numbers={@emergency} rule={@number_rule} />
          <Text.rules_card
            :for={{kind, who, rules} <- sections(@rules, @groups, @extensions)}
            kind={kind}
            who={who}
            rules={rules}
            extensions={@extensions}
            number_rule={@number_rule}
            time_conditions={@time_conditions}
          />
        </div>
      </div>
    </Layouts.app>
    """
  end
end
