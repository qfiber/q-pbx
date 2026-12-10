defmodule QPBX.Events.FaxMailForged do
  @moduledoc """
  An email asked for a fax in the name of a sender a fax box allows, but nothing proved it was
  theirs (SPF, DKIM): refused. `sender` is the address it claimed, `ip` the server that brought
  it. Version 1.
  """
  @enforce_keys [:tenant_id, :sender, :at]
  defstruct version: 1, tenant_id: nil, sender: nil, ip: nil, at: nil

  def topic, do: "fax_mail_forged"
end
