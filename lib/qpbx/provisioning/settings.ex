defmodule QPBX.Provisioning.Settings do
  @moduledoc """
  What every brand's configuration says, built once per fetch from a device found by
  `QPBX.Core.provisioning_device/1` (#81); a brand module only writes it in its format.

  The account is the device's extension over TLS (5061) with SRTP, registering every 2 minutes:
  a phone on TLS does not notice its connection is gone when Kamailio restarts, and is back at its
  next refresh. `proxies` is a cell's two edges (`QPBX_PHONE_EDGES`, site A's first) or nil on a
  single server. `keys` is nil when Q-PBX does not manage them (the phone keeps its own), else
  every position from 1 to `QPBX.Core.DeviceKey.max_position/0`: `{:blf, extension, label}`,
  `:line` (key 1 when unset) or `:none`.
  """

  alias QPBX.Core.DeviceKey

  @type key :: {:blf, String.t(), String.t()} | :line | :none
  @type t :: %{
          name: String.t(),
          username: String.t(),
          password: String.t(),
          domain: String.t(),
          port: pos_integer(),
          register_seconds: pos_integer(),
          proxies: {String.t(), String.t()} | nil,
          voicemail: String.t(),
          pickup: String.t(),
          keys: [key()] | nil,
          timezone: String.t() | nil,
          fetch_user: String.t(),
          fetch_password: String.t() | nil,
          prov_url: String.t(),
          phonebook_url: String.t()
        }

  @doc "The settings for a device; `base_url` is the portal's (`https://<portal>`)."
  @spec build(map(), String.t()) :: t()
  def build(d, base_url) do
    # Its company is in another cell now: that one's portal, which knows its own edges.
    gone_to = d.tenant.moved_address
    prov_url = (gone_to || base_url) <> "/prov"

    %{
      name: d.extension.name || d.extension.number,
      username: d.username,
      password: d.password,
      domain: d.tenant.sip_domain,
      port: 5061,
      register_seconds: 120,
      proxies: if(gone_to, do: nil, else: proxies()),
      voicemail: d.voicemail_code || "*97",
      pickup: d[:pickup_code] || "**",
      keys: keys(d.device),
      timezone: QPBX.Provisioning.PosixTz.rule(d.tenant.timezone),
      fetch_user: "phone",
      fetch_password: d.device.prov_secret,
      prov_url: prov_url,
      phonebook_url: prov_url <> "/pb/" <> d.device.mac
    }
  end

  @doc "A value for a phone's XML file: markup escaped, a line break as a space."
  def xml_escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace(~s("), "&quot;")
      |> String.replace("\n", " ")

  @doc """
  How many keys of a model Q-PBX manages: the count of the first entry of `table` (`{names,
  count}`) whose name the model's text contains, at most `QPBX.Core.DeviceKey.max_position/0`;
  that most for a model the table does not know.
  """
  @spec key_count(String.t() | nil, [{[String.t()], non_neg_integer()}]) :: non_neg_integer()
  def key_count(model, table) do
    max = DeviceKey.max_position()
    model = String.upcase(model || "")

    case Enum.find(table, fn {names, _} -> String.contains?(model, names) end) do
      {_, n} -> min(n, max)
      nil -> max
    end
  end

  @doc "A cell's edges, site A's first; nil on a single server."
  @spec proxies() :: {String.t(), String.t()} | nil
  def proxies do
    case Application.get_env(:qpbx, QPBX.Provisioning, [])[:edges] || [] do
      [first, second | _] -> {first, second}
      _ -> nil
    end
  end

  defp keys(%{keys_managed: false}), do: nil

  defp keys(device) do
    by_position = Map.new(device.keys, &{&1.position, &1})

    for n <- 1..DeviceKey.max_position() do
      case by_position[n] do
        %{extension: ext, label: label} -> {:blf, ext, label || ""}
        nil when n == 1 -> :line
        nil -> :none
      end
    end
  end
end
