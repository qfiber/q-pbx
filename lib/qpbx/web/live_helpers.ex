defmodule QPBX.Web.LiveHelpers do
  @moduledoc "Steps several LiveViews share. A step a second page needs moves here."
  use Gettext, backend: QPBX.Web.Gettext
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]
  alias QPBX.Core

  @doc "Issues and emails `account` a setup link, flashes where it went and assigns `setup_link`."
  def setup_link_sent(socket, account, actor) do
    {:ok, token} = Core.issue_setup_link(account, actor)
    url = QPBX.Web.send_setup_link(account, token)

    socket
    |> put_flash(:info, gettext("A setup link was emailed to %{email}.", email: account.email))
    |> assign(:setup_link, %{email: account.email, url: url})
  end

  @doc "What an uploaded recording or greeting past the platform's limit says."
  def too_large,
    do: gettext("The file is larger than %{mb} MB.", mb: Core.platform_limits().audio_upload_mb)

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
end
