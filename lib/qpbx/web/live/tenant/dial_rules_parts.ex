defmodule QPBX.Web.Tenant.DialRulesParts do
  @moduledoc """
  Pieces of the "who can call what" page (`QPBX.Web.Tenant.DialRulesLive`): the "try a number"
  box and its sentence, the rule form with the pattern legend and live examples, the group form
  and the cards that list rules by who they are for.
  """
  use QPBX.Web, :html
  alias QPBX.Core.{DialPattern, Numbers}

  @doc "Preset rule names in the user's language (`QPBX.Core.DialRules.presets/1`)."
  def preset_names do
    for c <- QPBX.Core.list_destination_classes(),
        into: %{abroad: gettext("Calls abroad"), outside: gettext("All outside numbers")},
        do: {{:class, c.key}, class_label(c)}
  end

  defp preset_label("all_outside"), do: gettext("Allow all outside numbers")
  defp preset_label("no_abroad"), do: gettext("Block calls abroad")
  defp preset_label("no_outside"), do: gettext("Block all outside numbers")

  defp preset_label("only_" <> class) do
    name = class_label(class, QPBX.Core.list_destination_classes())
    gettext("Only this kind: %{kind}", kind: name)
  end

  ## Emergency numbers

  attr :numbers, :list, required: true
  attr :rule, :any, required: true

  @doc "The platform's emergency numbers for the organization's country: shown, not changed here."
  def emergency_card(assigns) do
    ~H"""
    <section
      id="emergency-numbers"
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-2"
    >
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-shield-exclamation" class="size-5 text-error" />
        {gettext("Emergency numbers")}
      </h2>
      <p class="text-sm text-muted">
        {gettext(
          "Set by the platform for your country. Always allowed, whatever the rules say, and no extension or group can have one of them."
        )}
      </p>
      <p :if={@numbers == []} class="text-sm text-warning">
        {gettext("The platform has not set any for your country yet.")}
      </p>
      <div :if={@numbers != []} class="flex flex-wrap gap-2">
        <span :for={n <- @numbers} class="badge badge-error badge-outline font-mono" dir="ltr">
          {n}
        </span>
      </div>
    </section>
    """
  end

  ## Try a number

  attr :who_options, :list, required: true
  attr :try_who, :string, required: true
  attr :try_number, :string, required: true
  attr :verdict, :map, default: nil
  attr :rule, :any, required: true

  def try_box(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3">
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-beaker" class="size-5 text-secondary" /> {gettext("Try a number")}
      </h2>
      <form id="try-form" phx-change="try" phx-submit="try" class="grid sm:grid-cols-2 gap-3">
        <label class="text-sm">
          <span class="block mb-1 text-muted">{gettext("Who is calling")}</span>
          <select name="try[who]" class="select w-full">
            <option value="" selected={@try_who == ""}>
              {gettext("The organization (a menu, a ring group)")}
            </option>
            <option
              :for={{label, value} <- extensions_only(@who_options)}
              value={String.replace_prefix(value, "extension:", "")}
              selected={@try_who == String.replace_prefix(value, "extension:", "")}
            >
              {label}
            </option>
          </select>
        </label>
        <label class="text-sm">
          <span class="block mb-1 text-muted">{gettext("Number dialled")}</span>
          <input
            type="tel"
            name="try[number]"
            value={@try_number}
            placeholder="07700900123"
            dir="ltr"
            class="input w-full font-mono"
            phx-debounce="300"
            autocomplete="off"
          />
        </label>
      </form>
      <div
        :if={@verdict}
        id="verdict"
        class={["rounded-[10px] p-3 text-sm flex gap-2 items-start", verdict_tone(@verdict.result)]}
      >
        <.icon name={verdict_icon(@verdict.result)} class="size-5 shrink-0" />
        <p>{sentence(@verdict, @rule)}</p>
      </div>
    </section>
    """
  end

  defp extensions_only(options) do
    Enum.flat_map(options, fn
      {_, list} when is_list(list) ->
        Enum.filter(list, fn {_, v} -> String.starts_with?(v, "extension:") end)

      _ ->
        []
    end)
  end

  defp verdict_tone(r) when r in [:blocked, :class_refused, :invalid],
    do: "bg-error/10 text-error"

  defp verdict_tone(:no_route), do: "bg-warm-pale text-warm-ink"
  defp verdict_tone(_), do: "bg-ok-pale text-success"

  defp verdict_icon(r) when r in [:blocked, :class_refused, :invalid], do: "hero-no-symbol"
  defp verdict_icon(:no_route), do: "hero-exclamation-triangle"
  defp verdict_icon(_), do: "hero-check-circle"

  @doc "The plain-language answer of `QPBX.Telephony.explain_dial/3`."
  def sentence(%{result: :emergency, number: n}, _r),
    do: gettext("%{number} is an emergency number: always allowed.", number: n)

  def sentence(%{result: :internal, number: n}, _r),
    do:
      gettext(
        "%{number} is inside the organization (an extension, a ring group or a feature code): dial rules do not apply.",
        number: n
      )

  def sentence(%{result: :invalid}, _r),
    do: gettext("That is not a number that can be dialled from here.")

  def sentence(%{result: :needs_prefix, prefix: p}, _r),
    do: gettext("Outside numbers are dialled after %{prefix} here.", prefix: p)

  def sentence(%{result: :own_number, e164: e}, r),
    do:
      gettext("%{number} is one of the organization's own numbers: the call stays inside.",
        number: shown(e, r)
      )

  def sentence(%{result: :blocked, rule: nil} = v, r),
    do: gettext("%{number}: blocked, as no rule allows it.", number: shown(v.e164, r))

  def sentence(%{result: :blocked} = v, r),
    do: gettext("%{number}: blocked by %{rule}.", number: shown(v.e164, r), rule: rule_text(v))

  def sentence(%{result: :class_refused} = v, r),
    do:
      gettext("%{number}: not allowed by the plan (%{class} numbers).",
        number: shown(v.e164, r),
        class: class_label(v.class, QPBX.Core.list_destination_classes())
      )

  def sentence(%{result: :no_route} = v, r),
    do:
      gettext(
        "%{number}: allowed (%{why}), but no outbound route carries it. Add one under Outbound routes.",
        number: shown(v.e164, r),
        why: why(v)
      )

  def sentence(%{result: :allowed} = v, r),
    do:
      gettext("%{number}: allowed (%{why}). It goes out on the route %{route} through %{trunks}.",
        number: shown(v.e164, r),
        why: why(v),
        route: v.route,
        trunks: Enum.join(v.trunks, ", ")
      )

  defp why(%{rule: nil}), do: gettext("no rule matches it")
  defp why(%{pin: true} = v), do: gettext("by %{rule}, once a PIN is typed", rule: rule_text(v))
  defp why(v), do: gettext("by %{rule}", rule: rule_text(v))

  defp rule_text(%{rule: rule, level: level}) do
    name = "“" <> (rule.name || rule.pattern) <> "”"

    case level do
      :extension -> gettext("this extension's rule %{name}", name: name)
      :group -> gettext("the group's rule %{name}", name: name)
      _ -> gettext("the rule for everyone %{name}", name: name)
    end
  end

  # Isolated, so a number keeps its order inside an Arabic sentence.
  defp shown(e164, rule), do: "\u2068" <> Numbers.display(e164, rule) <> "\u2069"

  ## Adding a rule

  attr :form, :any, required: true
  attr :who_options, :list, required: true
  attr :who, :string, required: true
  attr :preview, :any, default: nil
  attr :presets, :list, required: true
  attr :time_conditions, :list, default: []
  attr :pins, :string, default: ""

  def rule_form(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3">
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-plus-circle" class="size-5 text-secondary" /> {gettext("Add a rule")}
      </h2>
      <.form for={@form} id="rule-form" phx-change="validate" phx-submit="add">
        <div class="grid sm:grid-cols-2 gap-x-4">
          <.input
            type="select"
            name="rule[who]"
            id="rule_who"
            value={@who}
            label={gettext("For")}
            options={@who_options}
          />
          <div class="fieldset mb-2">
            <span class="label mb-1">{gettext("These numbers are")}</span>
            <div class="join w-full" role="radiogroup">
              <label
                :for={
                  {value, label} <- [{"block", gettext("Blocked")}, {"allow", gettext("Allowed")}]
                }
                class={[
                  "join-item btn btn-sm flex-1",
                  to_string(@form[:action].value) == value &&
                    ((value == "block" && "btn-error") || "btn-success")
                ]}
              >
                <input
                  type="radio"
                  name="rule[action]"
                  value={value}
                  checked={to_string(@form[:action].value) == value}
                  class="sr-only"
                />
                {label}
              </label>
            </div>
            <p
              :for={msg <- Enum.map(Keyword.get_values(@form.errors, :action), &translate_error/1)}
              class="text-error text-sm mt-1"
            >
              {msg}
            </p>
          </div>
        </div>
        <.input
          field={@form[:pattern]}
          label={gettext("Numbers")}
          placeholder="077XXXXXXXX"
          dir="ltr"
          class="input w-full font-mono"
          autocomplete="off"
          phx-debounce="200"
        />
        <p
          :if={match?({:ok, _}, @preview)}
          class="text-sm text-success -mt-1 mb-2"
          id="pattern-examples"
        >
          {gettext("Matches numbers like %{examples}.",
            examples: Enum.map_join(elem(@preview, 1), ", ", &("\u2068" <> &1 <> "\u2069"))
          )}
        </p>
        <p
          :if={match?({:error, _}, @preview) and @form[:pattern].errors == []}
          class="text-sm text-warm-ink -mt-1 mb-2"
        >
          {elem(@preview, 1)}
        </p>
        <ul class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted mb-1" id="pattern-legend">
          <li :for={{code, meaning} <- legend()}>
            <code dir="ltr" class="font-mono text-base-content bg-base-200 rounded px-1">{code}</code>
            {meaning}
          </li>
        </ul>
        <p class="text-xs text-muted mb-3">
          {gettext("For example %{mobiles} is every mobile number, %{abroad} every number abroad.",
            mobiles: "\u206605XXXXXXXX\u2069",
            abroad: "\u206600.\u2069"
          )}
        </p>
        <.input
          field={@form[:name]}
          label={gettext("Name (optional)")}
          placeholder={gettext("e.g. Mobiles")}
        />
        <QPBX.Web.Tenant.DialRuleExtras.fields
          form={@form}
          time_conditions={@time_conditions}
          pins={@pins}
        />
        <.button variant="primary">{gettext("Add the rule")}</.button>
        <div class="flex flex-wrap items-center gap-2 mt-4 pt-3 border-t border-hairline">
          <span class="text-sm text-muted me-1">{gettext("Quick start:")}</span>
          <button
            :for={p <- @presets}
            type="button"
            phx-click="preset"
            phx-value-key={p.key}
            id={"preset-#{p.key}"}
            class="btn btn-sm btn-ghost border border-hairline"
          >
            {preset_label(p.key)}
          </button>
        </div>
      </.form>
    </section>
    """
  end

  defp legend,
    do: [
      {"X", gettext("any digit")},
      {"N", gettext("2 to 9")},
      {"Z", gettext("1 to 9")},
      {"[2-4]", gettext("one of those digits")},
      {".", gettext("at the end: anything after")}
    ]

  attr :form, :any, required: true

  def group_form(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-2">
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-user-group" class="size-5 text-secondary" /> {gettext("Permission groups")}
      </h2>
      <p class="text-sm text-muted">
        {gettext(
          "Give several extensions the same rules, for example Reception: local numbers and mobiles only."
        )}
      </p>
      <.form for={@form} id="group-form" phx-submit="add_group" class="flex flex-wrap items-end gap-3">
        <div class="flex-1 min-w-48">
          <.input
            field={@form[:name]}
            label={gettext("New group")}
            placeholder={gettext("e.g. Reception")}
          />
        </div>
        <.button class="mb-2">{gettext("Add the group")}</.button>
      </.form>
    </section>
    """
  end

  ## The rules

  attr :kind, :atom, required: true
  attr :who, :any, default: nil
  attr :rules, :list, required: true
  attr :extensions, :list, required: true
  attr :number_rule, :any, required: true
  attr :time_conditions, :list, default: []

  def rules_card(assigns) do
    ~H"""
    <section
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3"
      id={card_id(@kind, @who)}
    >
      <div class="flex flex-wrap items-center gap-2">
        <.icon name={card_icon(@kind)} class="size-5 text-secondary" />
        <h3 class="font-semibold" dir="auto">{card_title(@kind, @who)}</h3>
        <button
          :if={@kind == :group}
          type="button"
          phx-click="delete_group"
          phx-value-id={@who.id}
          data-confirm={gettext("Remove this group and its rules?")}
          class="btn btn-ghost btn-xs ms-auto text-error"
        >
          {gettext("Remove the group")}
        </button>
      </div>

      <div :if={@kind == :group} class="flex flex-wrap items-center gap-1.5">
        <span :for={e <- members(@who, @extensions)} class="badge badge-ghost gap-1" dir="auto">
          {e.number} {e.name}
          <button
            type="button"
            phx-click="member"
            phx-value-group={@who.id}
            phx-value-remove={e.id}
            title={gettext("Take out of the group")}
          >
            <.icon name="hero-x-mark" class="size-3" />
          </button>
        </span>
        <form phx-change="member" id={"members-#{@who.id}"}>
          <input type="hidden" name="group" value={@who.id} />
          <select name="add" class="select select-xs">
            <option value="">{gettext("Add an extension…")}</option>
            <option :for={e <- Enum.reject(@extensions, &(&1.id in @who.extension_ids))} value={e.id}>
              {e.number} {e.name}
            </option>
          </select>
        </form>
      </div>

      <p :if={@rules == []} class="text-sm text-muted">
        {if @kind == :tenant,
          do: gettext("No rules: every number is allowed (within the plan)."),
          else: gettext("No rules of its own yet: add them above, for this group.")}
      </p>
      <ul class="divide-y divide-base-200">
        <li
          :for={r <- Enum.sort_by(@rules, &sort_key(&1, @number_rule))}
          class="flex items-center gap-3 py-2"
          id={"rule-#{r.id}"}
        >
          <.chip tone={if r.action == "block", do: :danger, else: :ok}>
            {if r.action == "block", do: gettext("Blocked"), else: gettext("Allowed")}
          </.chip>
          <div class="min-w-0 flex-1">
            <p class="font-mono text-sm" dir="ltr">{r.pattern}</p>
            <p class="text-xs text-muted" dir="auto">
              {r.name}{if r.name, do: " · "}{examples(r, @number_rule)}
              <QPBX.Web.Tenant.DialRuleExtras.notes rule={r} time_conditions={@time_conditions} />
            </p>
          </div>
          <button
            type="button"
            phx-click="delete"
            phx-value-id={r.id}
            class="btn btn-ghost btn-xs"
            title={gettext("Remove the rule")}
          >
            <.icon name="hero-trash" class="size-4" />
            <span class="sr-only">{gettext("Remove the rule")}</span>
          </button>
        </li>
      </ul>
    </section>
    """
  end

  defp members(group, extensions), do: Enum.filter(extensions, &(&1.id in group.extension_ids))

  defp card_id(:tenant, _), do: "rules-everyone"
  defp card_id(kind, who), do: "rules-#{kind}-#{who.id}"

  defp card_icon(:tenant), do: "hero-building-office"
  defp card_icon(:group), do: "hero-user-group"
  defp card_icon(:extension), do: "hero-phone"

  defp card_title(:tenant, _), do: gettext("Everyone")
  defp card_title(:group, g), do: gettext("Group: %{name}", name: g.name)

  defp card_title(:extension, e),
    do: gettext("Extension %{number} %{name}", number: e.number, name: e.name)

  # The most exact first, as they are decided.
  defp sort_key(r, number_rule) do
    case DialPattern.compile(r.pattern, number_rule) do
      {:ok, p} ->
        {DialPattern.specificity(p), r.pattern} |> then(fn {{a, b, c}, s} -> {-a, -b, -c, s} end)

      _ ->
        {0, 0, 0, r.pattern}
    end
  end

  defp examples(r, number_rule) do
    case DialPattern.compile(r.pattern, number_rule) do
      {:ok, p} ->
        gettext("e.g. %{examples}",
          examples: Enum.join(DialPattern.examples(p, number_rule), ", ")
        )

      _ ->
        ""
    end
  end
end
