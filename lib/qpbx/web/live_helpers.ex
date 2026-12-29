defmodule QPBX.Web.LiveHelpers do
  @moduledoc "Steps several LiveViews share. A step a second page needs moves here."
  use Gettext, backend: QPBX.Web.Gettext
  import Phoenix.Component, only: [assign: 3]

  import Phoenix.LiveView,
    only: [attach_hook: 4, put_flash: 3, connected?: 1, get_connect_info: 2]

  alias QPBX.{Core, Directory}

  @doc "Issues and emails `account` a setup link, flashes where it went and assigns `setup_link`."
  def setup_link_sent(socket, account, actor) do
    {:ok, token} = Core.issue_setup_link(account, actor)
    url = QPBX.Web.send_setup_link(account, token)

    socket
    |> put_flash(:info, gettext("A setup link was emailed to %{email}.", email: account.email))
    |> assign(:setup_link, %{email: account.email, url: url})
  end

  @doc """
  For a page of what a cell's directory decides (`QPBX.Core.SharedSettings`): assigns `managed_by`, its
  address or nil, and `directory_refusal` (`UI.directory_note/1` says so), and refuses the `events` that would change it.
  `theirs?`: whether the directory decides what the page (its socket) shows, when that is not always so.
  """
  def managed(socket, events, theirs? \\ fn _socket -> true end) do
    socket
    |> assign(:managed_by, Directory.managed_by())
    |> assign(:directory_refusal, Directory.refusal())
    |> attach_hook(:managed, :handle_event, fn event, _params, socket ->
      # Asked again: the cell may have joined since the page was opened.
      if (event in events and Directory.managed_by()) && theirs?.(socket),
        do:
          {:halt,
           socket
           |> assign(:managed_by, Directory.managed_by())
           |> assign(:directory_refusal, nil)
           |> set_by_directory()},
        else: {:cont, socket}
    end)
  end

  @doc "Whether the page's `reseller` (one without an id: a new one) is only the directory's to change, for `managed/3`."
  def directorys_reseller?(socket),
    do: Core.SharedSettings.changeable(socket.assigns.reseller) != :ok

  @doc "Says that a change was refused as the directory's."
  def set_by_directory(socket),
    do:
      put_flash(
        socket,
        :error,
        gettext("Not saved: this is set for all cells on their directory.")
      )

  @doc "What an uploaded recording or greeting past the platform's limit says."
  def too_large,
    do: gettext("The file is larger than %{mb} MB.", mb: Core.platform_limits().audio_upload_mb)

  @doc "Says how an import (`QPBX.Migration`) ended."
  def imported(socket, %{stopped: false}),
    do: put_flash(socket, :info, gettext("Imported. Check the notes below."))

  def imported(socket, %{stopped: true}) do
    put_flash(
      socket,
      :error,
      gettext(
        "The import stopped: the central directory does not take new names now. What was imported until then is below. Import the same file again later to add the rest."
      )
    )
  end

  @doc "A form field left empty means none: `\"\"` becomes `nil`, anything else is kept."
  def blank_to_nil(""), do: nil
  def blank_to_nil(value), do: value

  @doc """
  The SIP user names registered now (`online`) after a registration event: a page keeps its
  first answer from Kamailio and follows `QPBX.Events.ExtensionRegistration` from there.
  """
  def online_after(online, %{type: "registered", device: device}),
    do: Enum.uniq([device | online])

  def online_after(online, %{device: device}), do: List.delete(online, device)

  @doc """
  Assigns `sign_in_ip`: the client's address, where wrong passwords and codes given on the page
  count as failed sign-ins (nil: an address the platform exempts from the sign-in limits).
  """
  def assign_sign_in_ip(socket) do
    ip =
      if connected?(socket) do
        %{address: peer} = get_connect_info(socket, :peer_data)
        ip = QPBX.Web.RealIP.client_ip(peer, get_connect_info(socket, :x_headers) || [])
        if QPBX.Firewall.allowlisted?(ip, "login"), do: nil, else: ip
      end

    assign(socket, :sign_in_ip, ip)
  end

  @doc "The password and current code a form sent, for `QPBX.Core.confirm_identity/2`."
  def proof(socket, params),
    do: %{
      password: params["current_password"] || "",
      code: params["current_code"] || "",
      ip: socket.assigns.sign_in_ip
    }

  @doc "Where a refused `QPBX.Core.confirm_identity/2` shows: `{field, {message, []}}`."
  def check_error(:password), do: {:current_password, {gettext("is not correct"), []}}
  def check_error(:current_code), do: {:current_code, {gettext("is not valid"), []}}

  def check_error(:directory_account),
    do:
      {:current_password,
       {gettext("is on the directory: this needs an account of this cell"), []}}

  def check_error(:blocked),
    do: {:current_password, {gettext("too many wrong attempts; try again later"), []}}
end
