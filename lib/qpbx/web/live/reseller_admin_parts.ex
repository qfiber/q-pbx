defmodule QPBX.Web.ResellerAdminParts do
  @moduledoc """
  A reseller's admins, listed, invited and removed: on its platform page and on its own. In a cell one of its own
  can be removed, whoever's the reseller is; the directory's are removed there.
  """
  use QPBX.Web, :html
  alias QPBX.Core

  @doc "Invites an admin by email: `{:ok, message}` or `{:error, changeset}`."
  def invite(reseller, params, actor) do
    with {:ok, admin} <- Core.create_reseller_admin(reseller, params, actor) do
      send_setup_link(admin, actor)
      {:ok, gettext("%{email} invited: a setup link is on its way.", email: admin.email)}
    end
  end

  defp send_setup_link(admin, actor) do
    {:ok, token} = Core.issue_setup_link(admin, actor)
    QPBX.Web.send_setup_link(admin, token)
  end

  @doc "Emails a setup link to each of its admins who has no password yet: how many."
  def send_setup_links(reseller, actor) do
    admins = for %{hashed_password: nil} = a <- Core.list_reseller_admins(reseller), do: a
    for a <- admins, do: send_setup_link(a, actor)
    length(admins)
  end

  attr :admins, :list, required: true

  attr :directory?, :boolean, required: true

  @doc """
  Those who have not set up their account on a directory, or whose password went to one this installation has left, with a
  button that emails them their links.
  """
  def without_password(assigns) do
    ~H"""
    <div
      :if={Enum.any?(@admins, &(is_nil(&1.hashed_password) and (@directory? or &1.handed_up)))}
      id="without-password"
    >
      <p :if={@directory?} class="text-sm text-muted">
        {gettext(
          "Some have not set up their account here yet. Until they do, those from before this directory go on signing in at their cell; then they sign in here only."
        )}
      </p>
      <p :if={!@directory?} class="text-sm text-muted">
        {gettext(
          "Some have no password here: they signed in at the directory that this installation has left. First remove whoever should not come back."
        )}
      </p>
      <.button
        type="button"
        phx-click="send_setup_links"
        id="send-setup-links"
        class="btn btn-sm mt-2"
      >
        {gettext("Send them their setup links")}
      </.button>
    </div>
    """
  end

  @doc "Removes one of this reseller's admins; anyone else's id, or the actor's own, does nothing."
  def remove(reseller_id, id, actor) do
    with %{reseller_id: ^reseller_id} = admin when id != actor.id <- Core.get_reseller_admin(id),
         do: Core.delete_reseller_admin(admin, actor)
  end

  attr :admins, :list, required: true
  attr :form, :any, required: true
  attr :me, :string, default: nil, doc: "the signed-in admin's id: no Remove beside it"
  attr :read_only, :boolean, default: false, doc: "no invitation: the reseller is a directory's"

  def admins(assigns) do
    ~H"""
    <.table id="reseller-admins" rows={@admins}>
      <:col :let={a} label={gettext("Name")}>
        {a.name} <.cell_own :if={@read_only && !a.handed_up} row={a} managed_by="directory" />
      </:col>
      <:col :let={a} label={gettext("Email")}><span dir="ltr">{a.email}</span></:col>
      <:action :let={a}>
        <.button
          :if={a.id != @me && !a.from_directory}
          type="button"
          phx-click="remove_admin"
          phx-value-id={a.id}
          id={"remove-admin-#{a.id}"}
          class="btn btn-ghost btn-sm text-error"
          data-confirm={gettext("Remove this admin?")}
        >
          {gettext("Remove")}
        </.button>
      </:action>
    </.table>
    <.form :if={!@read_only} for={@form} id="admin-form" phx-submit="invite_admin">
      <div class="grid sm:grid-cols-[1fr_1fr_auto] gap-x-4 items-end">
        <.input field={@form[:name]} label={gettext("Name")} required />
        <.input
          field={@form[:email]}
          type="email"
          label={gettext("Email")}
          dir="ltr"
          required
        />
        <.button variant="primary" class="mb-2">{gettext("Invite")}</.button>
      </div>
    </.form>
    """
  end
end
