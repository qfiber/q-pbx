defmodule QPBX.Core.Trunk do
  @moduledoc """
  A carrier connection. Platform trunks (no tenant) are shared carriers; tenant trunks bring
  the tenant's own carrier. Authenticated by source IP or by registration (username and an
  encrypted password, which Kamailio needs in clear to register).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{E164, IP, TrunkAddress}

  @auth_modes ~w(ip registration)
  @codecs ~w(PCMA PCMU G722 G729 opus)
  @fax_modes ~w(t38 t38_passthrough g711)
  # tenant_numbers: the trunk may present the tenant's numbers, even ones held at another
  # carrier; own_number: the carrier allows only its own number (default_caller_id).
  @caller_id_modes ~w(tenant_numbers own_number)
  # How emergency calls carry the caller's location (#61): none; with_call, a PIDF-LO by value
  # (NG911, NG112); by_number, the carrier keeps an address per number (E911, E112; #62).
  @emergency_locations ~w(none with_call by_number)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "trunks" do
    field :tenant_id, :binary_id
    # Set by the database; Kamailio's dispatcher set number for this trunk.
    field :edge_id, :integer, writable: :never, read_after_writes: true
    field :name, :string
    field :auth_mode, :string
    field :username, :string
    field :password, QPBX.Core.Encrypted.Binary, redact: true

    # Registration trunks: the login, nil: the username; the account's domain, nil: the first address.
    field :auth_username, :string
    field :domain, :string

    # Behind NAT: our address as this carrier reaches it (#128), nil: the public or the private one.
    field :own_address, :string
    # Registration trunks: the account in From, the caller ID in P-Asserted-Identity.
    field :from_account, :boolean, default: false
    # Calls to the carrier require SRTP; its keys travel in the SIP, so TLS only.
    field :srtp, :boolean, default: false
    field :codecs, {:array, :string}, default: ["PCMA", "PCMU"]
    field :fax_mode, :string, default: "t38"
    field :ecm, :boolean, default: true
    field :max_channels, :integer
    field :caller_id_mode, :string, default: "tenant_numbers"
    field :default_caller_id, :string
    field :enabled, :boolean, default: true
    field :emergency_location, :string, default: "none"
    has_many :addresses, TrunkAddress, on_replace: :delete, preload_order: [asc: :priority]
    timestamps(type: :utc_datetime)
  end

  def codecs, do: @codecs
  def auth_modes, do: @auth_modes

  def changeset(trunk, attrs) do
    trunk
    |> cast(
      attrs,
      ~w(name auth_mode username auth_username domain password codecs fax_mode ecm max_channels
                      caller_id_mode default_caller_id enabled emergency_location from_account srtp own_address)a
    )
    |> validate_required([:name, :auth_mode])
    |> validate_length(:auth_username, max: 255)
    # It goes into a quoted SIP header.
    |> validate_format(:auth_username, ~r/\A[^\s"\\[:cntrl:]]+\z/u)
    |> update_change(:domain, &(&1 && String.trim(&1)))
    |> validate_change(:domain, &TrunkAddress.validate_host/2)
    |> update_change(:own_address, &(&1 && String.trim(&1)))
    |> validate_change(:own_address, &validate_ipv4/2)
    |> validate_length(:name, max: 100)
    |> validate_inclusion(:auth_mode, @auth_modes)
    |> validate_subset(:codecs, @codecs)
    |> validate_length(:codecs, min: 1)
    |> validate_inclusion(:fax_mode, @fax_modes)
    |> validate_inclusion(:caller_id_mode, @caller_id_modes)
    |> validate_inclusion(:emergency_location, @emergency_locations)
    |> validate_number(:max_channels, greater_than: 0)
    |> E164.validate(:default_caller_id)
    |> require_when(:auth_mode, "registration", [:username, :password])
    |> require_when(:caller_id_mode, "own_number", [:default_caller_id])
    |> cast_assoc(:addresses,
      with: &TrunkAddress.changeset(&1, &2, trunk.tenant_id),
      required: true,
      sort_param: :addresses_sort,
      drop_param: :addresses_drop
    )
    |> validate_one_family()
    |> validate_srtp()
    |> validate_own_address()
  end

  @doc "The SIP domain of a registration trunk's account, an IPv6 address without brackets."
  @spec domain(map()) :: String.t()
  def domain(%{addresses: [_ | _] = addresses} = trunk),
    do: Map.get(trunk, :domain) || Enum.min_by(addresses, &Map.get(&1, :priority, 1)).host

  @doc """
  An IPv6 carrier: its addresses are IPv6 addresses (a trunk is one family, so failing over
  between its addresses never changes the family a call's media was offered in). Called over
  FreeSWITCH's IPv6 profile; host names are taken as IPv4.
  """
  def ipv6?(%{addresses: [_ | _] = addresses}),
    do: Enum.all?(addresses, &(family(&1.host) == :v6))

  def ipv6?(_), do: false

  # As Kamailio compares it: no other way to write it.
  defp validate_ipv4(field, text) do
    with {:ok, {_, _, _, _} = ip} <- IP.parse(text), ^text <- IP.to_string(ip) do
      []
    else
      _ -> [{field, "an IPv4 address"}]
    end
  end

  defp validate_own_address(cs) do
    if get_field(cs, :own_address) && ipv6?(%{addresses: get_field(cs, :addresses)}),
      do: add_error(cs, :own_address, "not for an IPv6 carrier"),
      else: cs
  end

  defp validate_srtp(cs) do
    if get_field(cs, :srtp) and Enum.any?(get_field(cs, :addresses), &(&1.transport != "tls")),
      do: add_error(cs, :srtp, "needs TLS on every address"),
      else: cs
  end

  defp validate_one_family(cs) do
    hosts =
      for %{action: a} = acs <- get_change(cs, :addresses, []),
          a != :replace,
          host = get_field(acs, :host),
          is_binary(host),
          do: family(host)

    if :v6 in hosts and Enum.any?(hosts, &(&1 != :v6)),
      do:
        add_error(cs, :addresses, "IPv6 and IPv4 addresses (or host names) cannot share a trunk"),
      else: cs
  end

  defp family(host) do
    case IP.parse(host) do
      {:ok, {_, _, _, _, _, _, _, _}} -> :v6
      _ -> :v4
    end
  end

  defp require_when(cs, field, value, required),
    do: if(get_field(cs, field) == value, do: validate_required(cs, required), else: cs)
end
