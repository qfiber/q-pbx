defmodule QPBX.Web.EndpointLogTest do
  use ExUnit.Case, async: true
  import Plug.Test
  alias QPBX.Web.Endpoint

  test "one-time links are not in the request log; other requests are" do
    for path <- ~w(/setup/tok /alerts/ack/tok /v1/voicemail-audio/tok),
        do: refute(Endpoint.log_level(conn(:get, path)), path)

    for path <- ~w(/login /alerts /v1/voicemails /setup),
        do: assert(Endpoint.log_level(conn(:get, path)) == :info, path)
  end
end
