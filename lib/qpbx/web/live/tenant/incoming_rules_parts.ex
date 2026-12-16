defmodule QPBX.Web.Tenant.IncomingRulesParts do
  @moduledoc """
  Pieces of the "who can call in" page (`QPBX.Web.Tenant.IncomingRulesLive`): the "try a
  caller" box and its sentence, the rule form and the cards listing rules by number.
  """
  use QPBX.Web, :html
  alias QPBX.Core.{DialPattern, Numbers}
  alias QPBX.Web.DestinationFields

  ## Try a caller

  attr :dids, :list, required: true
  attr :try_did, :string, required: true
  attr :try_caller, :string, default: nil
  attr :verdict, :map, default: nil
  attr :number_rule, :any, required: true

  def try_box(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3">
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-beaker" class="size-5 text-secondary" /> {gettext("Try a caller")}
      </h2>
      <form id="try-form" phx-change="try" phx-submit="try" class="grid sm:grid-cols-2 gap-3">
        <label class="text-sm">
          <span class="block mb-1 text-muted">{gettext("Calling the number")}</span>
          <select name="try[did]" class="select w-full">
            <option value="" selected={@try_did == ""}>
              {gettext("Any (the organization's rules)")}
            </option>
            <option :for={d <- @dids} value={d.id} selected={@try_did == d.id} dir="ltr">
              {Numbers.display(d.number, @number_rule)}
            </option>
          </select>
        </label>
        <label class="text-sm">
          <span class="block mb-1 text-muted">{gettext("The caller's number (empty: private)")}</span>
          <input
            type="tel"
            name="try[caller]"
            value={@try_caller}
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
        <p>{sentence(@verdict, @number_rule)}</p>
      </div>
    </section>
    """
  end

  defp verdict_tone(r) when r in [:blocked, :invalid], do: "bg-error/10 text-error"
  defp verdict_tone(:sent), do: "bg-warm-pale text-warm-ink"
  defp verdict_tone(_), do: "bg-ok-pale text-success"

  defp verdict_icon(r) when r in [:blocked, :invalid], do: "hero-no-symbol"
  defp verdict_icon(:sent), do: "hero-arrow-uturn-right"
  defp verdict_icon(_), do: "hero-check-circle"

  @doc "The plain-language answer of `QPBX.Telephony.explain_inbound/3`."
  def sentence(%{result: :invalid}, _r), do: gettext("That is not a phone number.")

  def sentence(%{result: :allowed, rule: nil} = v, r),
    do: gettext("%{caller}: let in (no rule matches).", caller: who(v.caller, r))

  def sentence(%{result: :allowed} = v, r),
    do:
      gettext("%{caller}: let in by %{rule}.", caller: who(v.caller, r), rule: rule_name(v.rule))

  def sentence(%{result: :blocked} = v, r),
    do:
      gettext("%{caller}: blocked by %{rule}.", caller: who(v.caller, r), rule: rule_name(v.rule))

  def sentence(%{result: :sent} = v, r),
    do:
      gettext("%{caller}: sent to %{where} by %{rule}.",
        caller: who(v.caller, r),
        where: kind_label(v.rule.destination.type),
        rule: rule_name(v.rule)
      )

  defp who(:private, _), do: gettext("A private caller")
  # Isolated, so a number keeps its order inside an Arabic sentence.
  defp who(e164, rule), do: "\u2068" <> Numbers.display(e164, rule) <> "\u2069"

  defp rule_name(rule), do: "“" <> (rule.name || rule.pattern || match_label(rule.match)) <> "”"

  defp match_label("private"), do: gettext("Private callers")
  defp match_label("everyone"), do: gettext("Everyone else")
  defp match_label(_), do: gettext("These numbers")

  defp action_label("allow"), do: gettext("Let in")
  defp action_label("block"), do: gettext("Blocked")
  defp action_label(_), do: gettext("Sent to")

  defp kind_label(type),
    do: Enum.find_value(DestinationFields.kinds(), type, fn {label, t} -> t == type && label end)

  ## Adding a rule

  attr :form, :any, required: true
  attr :dids, :list, required: true
  attr :number_rule, :any, required: true
  attr :preview, :any, default: nil
  attr :extensions, :list, required: true
  attr :ring_groups, :list, required: true
  attr :time_conditions, :list, required: true
  attr :ivrs, :list, required: true
  attr :fax_boxes, :list, required: true
  attr :conferences, :list, required: true
  attr :announcements, :list, required: true
  attr :voice_agents, :list, required: true
  attr :queues, :list, required: true

  def rule_form(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3">
      <h2 class="font-semibold flex items-center gap-2">
        <.icon name="hero-plus-circle" class="size-5 text-secondary" /> {gettext("Add a rule")}
      </h2>
      <.form for={@form} id="rule-form" phx-change="validate" phx-submit="add">
        <div class="grid sm:grid-cols-2 gap-x-4">
          <.input
            field={@form[:did_id]}
            type="select"
            label={gettext("Calls to")}
            options={[
              {gettext("Any number (the whole organization)"), ""}
              | Enum.map(@dids, &{Numbers.display(&1.number, @number_rule), &1.id})
            ]}
          />
          <.input
            field={@form[:match]}
            type="select"
            label={gettext("From")}
            options={[
              {gettext("These numbers"), "number"},
              {gettext("Private callers (no caller ID)"), "private"},
              {gettext("Everyone else"), "everyone"}
            ]}
          />
        </div>
        <div :if={to_string(@form[:match].value) == "number"}>
          <.input
            field={@form[:pattern]}
            label={gettext("Numbers")}
            placeholder="07700900123"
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
          <p class="text-xs text-muted mb-3">
            {gettext(
              "Written as in the dial rules: X any digit, a dot at the end anything after; for example %{example} is every mobile.",
              example: "\u206605XXXXXXXX\u2069"
            )}
          </p>
        </div>
        <.input
          field={@form[:action]}
          type="select"
          label={gettext("The call is")}
          options={[
            {gettext("Blocked"), "block"},
            {gettext("Let in"), "allow"},
            {gettext("Sent elsewhere"), "send"}
          ]}
        />
        <DestinationFields.fields
          :if={to_string(@form[:action].value) == "send"}
          form={@form}
          label={gettext("Sent to")}
          extensions={@extensions}
          ring_groups={@ring_groups}
          time_conditions={@time_conditions}
          ivrs={@ivrs}
          fax_boxes={@fax_boxes}
          conferences={@conferences}
          announcements={@announcements}
          voice_agents={@voice_agents}
          queues={@queues}
        />
        <.input
          field={@form[:name]}
          label={gettext("Name (optional)")}
          placeholder={gettext("e.g. Spam caller")}
        />
        <.button variant="primary">{gettext("Add the rule")}</.button>
        <div class="flex flex-wrap items-center gap-2 mt-4 pt-3 border-t border-hairline">
          <span class="text-sm text-muted me-1">
            {gettext("Quick start, for the calls chosen above:")}
          </span>
          <button
            type="button"
            phx-click="quick"
            phx-value-key="only_listed"
            id="quick-only-listed"
            class="btn btn-sm btn-ghost border border-hairline"
          >
            {gettext("Let in only the callers listed")}
          </button>
          <button
            type="button"
            phx-click="quick"
            phx-value-key="no_private"
            id="quick-no-private"
            class="btn btn-sm btn-ghost border border-hairline"
          >
            {gettext("Block private callers")}
          </button>
        </div>
      </.form>
    </section>
    """
  end

  ## The rules

  attr :did, :any, default: nil
  attr :rules, :list, required: true
  attr :number_rule, :any, required: true

  def rules_card(assigns) do
    ~H"""
    <section
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 space-y-3"
      id={if @did, do: "rules-#{@did.id}", else: "rules-company"}
    >
      <div class="flex items-center gap-2">
        <.icon
          name={if @did, do: "hero-phone-arrow-down-left", else: "hero-building-office"}
          class="size-5 text-secondary"
        />
        <h3 class="font-semibold">
          {if @did,
            do:
              gettext("Calls to %{number}",
                number: "\u2068" <> Numbers.display(@did.number, @number_rule) <> "\u2069"
              ),
            else: gettext("Every number (the organization)")}
        </h3>
      </div>
      <p :if={@rules == []} class="text-sm text-muted">
        {gettext("No rules: every caller is let in.")}
      </p>
      <ul class="divide-y divide-base-200">
        <li
          :for={r <- Enum.sort_by(@rules, &order(&1, @number_rule))}
          class="flex items-center gap-3 py-2"
          id={"rule-#{r.id}"}
        >
          <.chip tone={chip_tone(r.action)}>{action_label(r.action)}</.chip>
          <div class="min-w-0 flex-1">
            <p
              class={["text-sm", r.match == "number" && "font-mono"]}
              dir={if r.match == "number", do: "ltr", else: "auto"}
            >
              {r.pattern || match_label(r.match)}
            </p>
            <p class="text-xs text-muted" dir="auto">
              {r.name}{if r.name && r.action == "send", do: " · "}{if r.action == "send",
                do: kind_label(r.destination_type)}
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

  defp chip_tone("block"), do: :danger
  defp chip_tone("allow"), do: :ok
  defp chip_tone(_), do: :warm

  # As decided: patterns (most exact first), then private callers, then everyone else.
  defp order(%{match: "number", pattern: p}, number_rule) do
    case DialPattern.compile(p, number_rule) do
      {:ok, c} -> {0, DialPattern.specificity(c) |> Tuple.to_list() |> Enum.map(&(-&1)), p}
      _ -> {0, [], p}
    end
  end

  defp order(%{match: "private"}, _), do: {1, [], ""}
  defp order(_, _), do: {2, [], ""}
end
