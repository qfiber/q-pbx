defmodule QPBX.Events.ReachCallChanged do
  @moduledoc """
  A Reach call was asked for, or anything about it changed (`QPBX.Reach`, #45), for the portal's
  live pages; the steps a company's software hears about are `QPBX.Events.ReachEvent`. Version 1.
  """
  @enforce_keys [:tenant_id, :reach_call_id]
  defstruct version: 1, tenant_id: nil, reach_call_id: nil

  def topic, do: "reach_calls"
end
