defmodule QPBX.Web.Platform.FirstStepsParts do
  @moduledoc "What a new server needs before a phone can register, on the platform dashboard until the first extension exists (#101)."
  use QPBX.Web, :html

  attr :plans, :integer, required: true
  attr :tenants, :integer, required: true

  def guide(assigns) do
    assigns = assign(assigns, steps: steps(assigns.plans > 0, assigns.tenants > 0))

    ~H"""
    <section
      id="first-steps"
      aria-labelledby="first-steps-title"
      class="rounded-[12px] border border-hairline bg-base-100 p-5 shadow-card"
    >
      <h2 id="first-steps-title" class="font-semibold">
        {gettext("First steps: your first extension")}
      </h2>
      <ol class="mt-4 space-y-4">
        <li :for={{step, n} <- Enum.with_index(@steps, 1)} id={"first-step-#{n}"} class="flex gap-3">
          <span class={[
            "size-7 shrink-0 rounded-full grid place-items-center text-sm font-semibold",
            if(step.done, do: "bg-success text-success-content", else: "bg-base-200")
          ]}>
            <.icon :if={step.done} name="hero-check" class="size-4" />
            <span :if={step.done} class="sr-only">{gettext("Done")}</span>
            <span :if={!step.done}>{n}</span>
          </span>
          <div class="min-w-0 text-sm">
            <p class="font-medium">{step.title}</p>
            <p class="text-muted">{step.text}</p>
            <.link :if={step.link} navigate={step.link} class="link font-medium">{step.action}</.link>
          </div>
        </li>
      </ol>
      <p class="mt-4 border-t border-hairline pt-4 text-sm text-muted">
        {gettext(
          "Extensions can call each other without a carrier. For calls to and from outside, add your carrier under Trunks and its phone numbers under Numbers."
        )}
      </p>
    </section>
    """
  end

  defp steps(plan?, tenant?) do
    [
      %{
        done: plan?,
        title: gettext("Create a plan"),
        text: gettext("What an organization may do: extensions, calls at once, destinations."),
        link: !plan? && ~p"/platform/plans/new",
        action: gettext("New plan")
      },
      %{
        done: tenant?,
        title: gettext("Create an organization"),
        text:
          gettext(
            "The company that uses the phones, even when it is your own. Its first admin gets a setup link by email."
          ),
        link: plan? && !tenant? && ~p"/platform/tenants/new",
        action: gettext("New organization")
      },
      %{
        done: false,
        title: gettext("Add an extension in the organization's own portal"),
        text:
          gettext(
            "Extensions are not made here. The organization's admin opens the setup link, signs in, adds an extension and a device on it, and gets the login for the phone."
          ),
        link: tenant? && ~p"/platform/tenants",
        action: gettext("Organizations and their setup links")
      }
    ]
  end
end
