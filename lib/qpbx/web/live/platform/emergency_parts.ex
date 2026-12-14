defmodule QPBX.Web.Platform.EmergencyParts do
  @moduledoc "The emergency warnings box (#60), on the platform dashboard and the numbering page."
  use QPBX.Web, :html
  alias QPBX.Web.EmergencyWarnings

  attr :warnings, :list, required: true, doc: "`QPBX.Web.EmergencyWarnings.list/2`"
  attr :link, :boolean, default: false, doc: "a link to the numbering page's emergency routes"

  def warnings(assigns) do
    ~H"""
    <div
      :if={@warnings != []}
      id="emergency-warnings"
      role="alert"
      class="alert alert-error items-start"
    >
      <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
      <div class="space-y-1 text-sm">
        <p class="font-semibold">{gettext("Emergency calls may not go out")}</p>
        <p :for={w <- @warnings} class="emergency-warning">{EmergencyWarnings.text(w)}</p>
        <.link :if={@link} navigate={~p"/platform/numbering"} class="link font-medium">
          {gettext("Emergency routes")}
        </.link>
      </div>
    </div>
    """
  end
end
