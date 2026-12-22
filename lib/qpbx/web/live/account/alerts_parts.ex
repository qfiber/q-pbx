defmodule QPBX.Web.Account.AlertsParts do
  @moduledoc """
  Pieces of the alerts page (`QPBX.Web.Account.AlertsLive`): an alert's delivery log ("who
  was told") and the shared recipients and alert webhooks section (list, signing secret, add
  form). Their events (`resend`, `toggle_channel`, `delete_channel`, `validate_channel`,
  `add_channel`, `dismiss`) go to the LiveView.
  """
  use QPBX.Web, :html

  import QPBX.Web.Account.NotificationsLive, only: [category_label: 1, severity_label: 1]

  alias QPBX.Notify.Catalogue

  ## Who was told

  attr :deliveries, :list, required: true

  def deliveries(assigns) do
    ~H"""
    <div id="deliveries" class="space-y-3">
      <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <h3 class="font-semibold">{gettext("Who was told")}</h3>
        <span class="text-sm text-muted" id="told-summary">{told_summary(@deliveries)}</span>
      </div>
      <.live_component
        module={PagedTable}
        id="delivery-log"
        rows={recipients(@deliveries)}
        search={& &1.name}
        placeholder={gettext("Search people and addresses")}
        empty={gettext("Nobody was told yet.")}
      >
        <:col :let={r} label={gettext("Who")}>
          <span class="font-medium break-all" dir="ltr">{r.name}</span>
        </:col>
        <:col :let={r} label={gettext("How")}>
          <div class="space-y-1">
            <div :for={d <- r.items} class="flex flex-wrap items-center gap-2 text-sm">
              <.chip tone={:plain}>{channel_label(d.channel)}</.chip>
              <.chip tone={delivery_tone(d.status)}>{status_label(d.status)}</.chip>
              <span :if={d.event != "raised"} class="text-xs text-muted">
                {event_label(d.event)}
              </span>
              <span :if={d.reason} class="text-xs text-muted">({d.reason})</span>
              <span
                :if={error = last_error(d)}
                class="text-xs text-muted"
                title={last_detail(d)}
              >
                {error}
              </span>
              <.link
                :if={d.channel in ~w(email webhook) and d.status != "sent"}
                phx-click="resend"
                phx-value-id={d.id}
                id={"resend-#{d.id}"}
                class="btn btn-ghost btn-xs"
              >
                <.icon name="hero-arrow-path" class="size-4" /> {gettext("Send again")}
              </.link>
            </div>
          </div>
        </:col>
      </.live_component>
    </div>
    """
  end

  ## Shared recipients and alert webhooks

  attr :secret, :string, default: nil
  attr :channels, :list, required: true
  attr :form, Phoenix.HTML.Form, required: true

  def channels(assigns) do
    ~H"""
    <.section
      title={gettext("Shared recipients and alert webhooks")}
      icon="hero-megaphone"
      hint={
        gettext(
          "Addresses that get alerts besides the people (for example it@ or billing@), and HTTPS endpoints that receive them signed, like webhooks."
        )
      }
    >
      <div class="space-y-4">
        <div
          :if={@secret}
          id="channel-secret"
          class="rounded-[12px] border border-warning/50 bg-warm-pale p-4 space-y-2"
        >
          <p class="text-sm font-medium text-warm-ink">
            {gettext("Copy this signing secret now. It is not shown again.")}
          </p>
          <code
            dir="ltr"
            class="block break-all select-all font-mono rounded-[8px] bg-base-100 border border-hairline p-2 text-sm"
            id="channel-secret-value"
          >
            {@secret}
          </code>
          <.button phx-click="dismiss" variant="ghost">{gettext("Done")}</.button>
        </div>

        <.live_component
          module={PagedTable}
          id="alert-channels"
          rows={@channels}
          row_id={&"c-#{&1.id}"}
          empty={gettext("No shared recipients or alert webhooks yet.")}
        >
          <:col :let={c} label={gettext("Kind")}>
            <.chip tone={:plain}>
              {if c.kind == "email", do: gettext("Email"), else: gettext("Webhook")}
            </.chip>
          </:col>
          <:col :let={c} label={gettext("Address")}>
            <span dir="ltr" class="break-all">{c.address}</span>
          </:col>
          <:col :let={c} label={gettext("Categories")}>
            <div class="flex flex-wrap gap-1">
              <.chip :for={cat <- c.categories}>{category_label(cat)}</.chip>
            </div>
          </:col>
          <:col :let={c} label={gettext("From severity")}>{severity_label(c.min_severity)}</:col>
          <:col :let={c} label={gettext("Status")}>
            <.chip tone={if c.enabled, do: :ok, else: :plain}>
              {if c.enabled, do: gettext("On"), else: gettext("Off")}
            </.chip>
          </:col>
          <:action :let={c}>
            <.link
              phx-click="toggle_channel"
              phx-value-id={c.id}
              id={"toggle-#{c.id}"}
              class="btn btn-ghost btn-xs"
            >
              {if c.enabled, do: gettext("Turn off"), else: gettext("Turn on")}
            </.link>
          </:action>
          <:action :let={c}>
            <.link
              phx-click="delete_channel"
              phx-value-id={c.id}
              id={"delete-#{c.id}"}
              class="btn btn-ghost btn-xs text-error"
              data-confirm={gettext("Remove %{address}?", address: c.address)}
            >
              <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
            </.link>
          </:action>
        </.live_component>

        <.form
          for={@form}
          as={:channel}
          id="channel-form"
          phx-change="validate_channel"
          phx-submit="add_channel"
        >
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input
              field={@form[:kind]}
              type="select"
              label={gettext("Kind")}
              options={[{gettext("Email"), "email"}, {gettext("Webhook"), "webhook"}]}
            />
            <.input
              field={@form[:address]}
              label={gettext("Email address or HTTPS URL")}
              dir="ltr"
              required
            />
          </div>
          <fieldset class="fieldset mb-2">
            <legend class="fieldset-legend">{gettext("Categories")}</legend>
            <input type="hidden" name="channel[categories][]" value="" />
            <label :for={c <- Catalogue.categories()} class="label">
              <input
                type="checkbox"
                class="checkbox checkbox-sm"
                name="channel[categories][]"
                value={c}
                id={"cat-#{c}"}
                checked={c in (@form[:categories].value || [])}
              />
              {category_label(c)}
            </label>
            <p
              :for={msg <- Enum.map(@form[:categories].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
          </fieldset>
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input
              field={@form[:min_severity]}
              type="select"
              label={gettext("From severity")}
              options={Enum.map(Catalogue.severities(), &{severity_label(&1), &1})}
            />
            <.input
              field={@form[:format]}
              type="select"
              label={gettext("Webhook format")}
              options={[
                {gettext("Generic JSON"), "generic"},
                {gettext("Alertmanager"), "alertmanager"}
              ]}
            />
          </div>
          <.form_actions>
            <.button variant="primary" id="add-channel">{gettext("Add")}</.button>
          </.form_actions>
        </.form>
      </div>
    </.section>
    """
  end

  defp status_label("sent"), do: gettext("Sent")
  defp status_label("pending"), do: gettext("Waiting")
  defp status_label("failed"), do: gettext("Retrying")
  defp status_label("dead"), do: gettext("Given up")
  defp status_label("bounced"), do: gettext("Bounced")
  defp status_label("skipped"), do: gettext("Held back")
  defp status_label(s), do: s

  # One row per person or address: their portal entry, email or webhook, each event.
  defp recipients(deliveries) do
    deliveries
    |> Enum.group_by(&(&1.account_id || &1.alert_channel_id || &1.address))
    |> Enum.map(fn {key, ns} ->
      %{
        id: key,
        name: Enum.find_value(ns, & &1.address) || account_label(hd(ns).account_type),
        items: Enum.sort_by(ns, &{&1.channel, &1.inserted_at})
      }
    end)
    |> Enum.sort_by(& &1.name)
  end

  defp told_summary(deliveries) do
    people = deliveries |> recipients() |> length()
    by = Enum.frequencies_by(deliveries, & &1.status)

    [
      ngettext("1 recipient", "%{count} recipients", people),
      by["sent"] && gettext("%{n} sent", n: by["sent"]),
      by["failed"] && gettext("%{n} retrying", n: by["failed"]),
      by["dead"] && gettext("%{n} given up", n: by["dead"]),
      by["bounced"] && gettext("%{n} bounced", n: by["bounced"])
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp last_error(%{status: s, attempts: attempts}) when s in ~w(failed dead bounced),
    do: attempts |> List.last() |> then(&(&1 && (&1["error"] || &1["status"])))

  defp last_error(_), do: nil

  defp last_detail(d), do: d.attempts |> List.last() |> then(&(&1 && &1["detail"]))

  defp channel_label("portal"), do: gettext("Portal")
  defp channel_label("email"), do: gettext("Email")
  defp channel_label("webhook"), do: gettext("Webhook")
  defp channel_label(c), do: c

  defp account_label("platform_admin"), do: gettext("Platform admin")
  defp account_label("reseller_admin"), do: gettext("Reseller admin")
  defp account_label("user"), do: gettext("User")
  defp account_label(other), do: to_string(other)

  defp delivery_tone("sent"), do: :ok
  defp delivery_tone("failed"), do: :warm
  defp delivery_tone("skipped"), do: :plain
  defp delivery_tone("pending"), do: :plain
  defp delivery_tone(_), do: :danger
end
