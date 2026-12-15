defmodule QPBX.Core.VoiceAgent do
  @moduledoc """
  An AI voice agent (`QPBX.Core.VoiceAgents`, #68): an outside service that answers calls over
  SIP, at `sip_user` on `host` (a public address: `QPBX.Telephony` checks it when it is saved
  and before every call). TLS by default, its certificate checked for `host`; `srtp` requires
  encrypted audio. `username` and `password`: the login it asks for, if any. Not answered within
  `answer_seconds`, refused or out of reach: the call goes to the `fallback_*` destination
  (`QPBX.Core.Destination`; none: refused).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Destination, IP}

  @transports ~w(tls tcp udp)
  @fields ~w(name sip_user host port transport srtp username password answer_seconds
             fallback_type fallback_id fallback_number)a
  # FreeSWITCH's dial string cannot carry these (`Router.Helpers.fs_text/1` drops them).
  @unusable ~r/[$,\[\]{}'"\\|\x00-\x1f\x7f]|:_:/

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "voice_agents" do
    field :tenant_id, :binary_id
    field :name, :string
    field :sip_user, :string
    field :host, :string
    field :port, :integer
    field :transport, :string, default: "tls"
    field :srtp, :boolean, default: true
    field :username, :string
    field :password, QPBX.Core.Encrypted.Binary, redact: true
    field :answer_seconds, :integer, default: 15
    field :fallback_type, :string
    field :fallback_id, :binary_id
    field :fallback_number, :string
    timestamps(type: :utc_datetime)
  end

  def transports, do: @transports

  @doc "Its port: the one set, else the transport's usual one."
  @spec port(%__MODULE__{}) :: :inet.port_number()
  def port(%{port: nil, transport: "tls"}), do: 5061
  def port(%{port: nil}), do: 5060
  def port(%{port: port}), do: port

  @doc "An empty password keeps the saved one; `nil` on purpose removes it, and so does no username."
  def changeset(agent, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    attrs = if attrs["password"] == "", do: Map.delete(attrs, "password"), else: attrs

    agent
    |> cast(attrs, @fields, empty_values: [""])
    |> update_change(:host, &(&1 && &1 |> String.trim() |> String.downcase()))
    |> validate_required([:name, :sip_user, :host, :transport, :srtp, :answer_seconds])
    |> validate_length(:name, max: 80)
    |> validate_format(:sip_user, ~r/\A[A-Za-z0-9_.+~*-]{1,128}\z/)
    |> validate_number(:port, greater_than: 0, less_than: 65_536)
    |> validate_inclusion(:transport, @transports)
    |> validate_number(:answer_seconds, greater_than: 2, less_than: 61)
    |> validate_host()
    |> validate_login()
    |> Destination.validate(agent.tenant_id,
      type: :fallback_type,
      id: :fallback_id,
      number: :fallback_number
    )
    |> unique_constraint(:name, name: :voice_agents_tenant_id_name_index)
  end

  # The calls' audio is IPv4; a certificate is checked for a name, so TLS needs one.
  defp validate_host(cs) do
    host = get_field(cs, :host) || ""

    cond do
      Regex.match?(
        ~r/\A(?=.{1,253}\z)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z/,
        host
      ) ->
        cs

      not IP.address?(host) or String.contains?(host, ":") ->
        add_error(cs, :host, "a host name or an IPv4 address")

      get_field(cs, :transport) == "tls" ->
        add_error(cs, :host, "must be a host name with TLS")

      true ->
        cs
    end
  end

  defp validate_login(cs) do
    cs = if get_field(cs, :username), do: cs, else: put_change(cs, :password, nil)

    Enum.reduce([:username, :password], cs, fn field, cs ->
      cs |> validate_length(field, max: 200) |> validate_change(field, &usable/2)
    end)
  end

  defp usable(field, value) do
    if Regex.match?(@unusable, value),
      do: [{field, {"cannot contain %{characters}", characters: ~S($ , [ ] { } ' " \ |)}}],
      else: []
  end
end
