defmodule QPBX.Provisioning.Grandstream do
  @moduledoc """
  A Grandstream phone's configuration (`cfg<mac>.xml`, the P-value XML format:
  `<gs_provision version="1"><mac>…</mac><config version="1"><P…>…</P…></config>`). The phone
  applies it without a reboot. Values are XML-escaped.

  shortcut: only the config server is set (P237, so the phone keeps fetching from here); the
  account, NAT, time and key settings come with the GRP26xx template (task 5-2), from a
  configuration exported from a real GRP2612G.
  """

  @doc "The XML for a device found by `QPBX.Core.provisioning_device/1`."
  @spec config(map(), String.t()) :: String.t()
  def config(d, base_url) do
    settings = [{"P237", prov_path(base_url)}]

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<gs_provision version="1">\n),
      "  <mac>",
      d.device.mac,
      "</mac>\n  <config version=\"1\">\n",
      for({p, v} <- settings, do: ["    <", p, ">", escape(v), "</", p, ">\n"]),
      "  </config>\n</gs_provision>\n"
    ]
    |> IO.iodata_to_binary()
  end

  # Grandstream takes the path without the scheme ("portal.example.com/prov").
  defp prov_path(base_url), do: String.replace(base_url, ~r{\Ahttps?://}, "") <> "/prov"

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
end
