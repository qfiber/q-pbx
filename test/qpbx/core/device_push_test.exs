defmodule QPBX.Core.DevicePushTest do
  @moduledoc "What counts as a UnifiedPush address (#28)."
  use ExUnit.Case, async: true
  alias QPBX.Core.DevicePush

  defp b(bytes), do: Base.url_encode64(bytes, padding: false)

  defp sub(endpoint, p256dh, auth),
    do: Jason.encode!(%{endpoint: endpoint, keys: %{p256dh: p256dh, auth: auth}})

  test "an https endpoint, an uncompressed P-256 key and a 16-byte auth secret" do
    key = b(<<4>> <> :crypto.strong_rand_bytes(64))
    auth = b(:crypto.strong_rand_bytes(16))

    assert {:ok, %{endpoint: "https://ntfy.sh/up1"}} =
             DevicePush.parse(" " <> sub("https://ntfy.sh/up1", key, auth) <> "\n")

    for bad <- [
          sub("http://ntfy.sh/up1", key, auth),
          sub("https://" <> String.duplicate("a", 2050), key, auth),
          sub("https://ntfy.sh/up1", b(<<2>> <> :crypto.strong_rand_bytes(32)), auth),
          sub("https://ntfy.sh/up1", key, b(:crypto.strong_rand_bytes(8))),
          sub("https://ntfy.sh/up1", key <> "!", auth),
          "https://ntfy.sh/up1",
          "{}"
        ],
        do: assert(DevicePush.parse(bad) == :error, bad)
  end
end
