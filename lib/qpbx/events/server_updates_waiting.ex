defmodule QPBX.Events.ServerUpdatesWaiting do
  @moduledoc """
  Operating system updates or a restart wait on the platform's servers (`QPBX.Core.ServerUpdates`,
  #72): at once for a new security update or a needed restart (`urgent`), else once a week while
  anything waits. `servers`: `%{name, updates, security, restart}`, where `security` names the
  packages and `restart` is what a restart puts in use (nil: none needed). Version 1.
  """
  @enforce_keys [:urgent, :servers, :at]
  defstruct version: 1, urgent: false, servers: [], at: nil

  def topic, do: "server_updates"
end
