defmodule QPBX.Web.Reseller.AdminsLive do
  @moduledoc "Reseller admin: the reseller's admins (`/reseller/admins`), invited and removed."
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.ResellerAdminParts

  @impl true
  def mount(_params, _session, socket) do
    reseller = Core.get_reseller!(socket.assigns.current_scope.reseller_id)

    {:ok,
     socket
     |> assign(page_title: gettext("Admins"), reseller: reseller)
     |> managed(~w(invite_admin remove_admin), &directorys_reseller?/1)
     |> then(&assign(&1, :read_only, directorys_reseller?(&1)))
     |> load()}
  end

  defp load(socket),
    do:
      assign(socket,
        admins: Core.list_reseller_admins(socket.assigns.reseller),
        form: to_form(Core.change_reseller_admin(), as: :admin)
      )

  @impl true
  def handle_event("invite_admin", %{"admin" => p}, socket) do
    case ResellerAdminParts.invite(socket.assigns.reseller, p, socket.assigns.current_account) do
      {:ok, message} ->
        {:noreply, socket |> put_flash(:info, message) |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate), as: :admin))}
    end
  end

  def handle_event("remove_admin", %{"id" => id}, socket) do
    ResellerAdminParts.remove(socket.assigns.reseller.id, id, socket.assigns.current_account)
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Admins")}
        <:subtitle>{gettext("They manage your organizations and your brand.")}</:subtitle>
      </.header>
      <.directory_note address={@read_only && @managed_by} area="/reseller" />
      <ResellerAdminParts.admins
        admins={@admins}
        form={@form}
        me={@current_account.id}
        read_only={@read_only}
      />
    </Layouts.app>
    """
  end
end
