defmodule QPBX.Events.SubscribeTest do
  use ExUnit.Case, async: true
  alias QPBX.Events
  alias QPBX.Events.{FaxReceived, FaxSent}

  test "two event types on one topic deliver each message once" do
    :ok = Events.subscribe(FaxReceived)
    :ok = Events.subscribe(FaxSent)
    id = Ecto.UUID.generate()

    Events.publish(%FaxSent{tenant_id: id, fax_id: id, status: "sent", at: DateTime.utc_now()})

    assert_receive {:event, %FaxSent{fax_id: ^id}}
    refute_receive {:event, %FaxSent{fax_id: ^id}}, 50
  end
end
