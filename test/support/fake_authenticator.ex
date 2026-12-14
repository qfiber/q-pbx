defmodule QPBX.FakeAuthenticator do
  @moduledoc """
  A passkey in software for tests: answers `QPBX.Core.Passkeys`' options as a browser and an
  authenticator would (an ES256 key, "none" attestation), returning the params the portal posts.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  defstruct [:id, :key, count: 0]

  @doc "A new authenticator with its own credential id and key."
  def new,
    do: %__MODULE__{
      id: :crypto.strong_rand_bytes(16),
      key: :crypto.generate_key(:ecdh, :prime256v1)
    }

  @doc "The params for `navigator.credentials.create` answered from `options`."
  def create(%__MODULE__{} = a, options, origin \\ "http://localhost:4000") do
    {pub, _} = a.key
    <<4, x::binary-32, y::binary-32>> = pub
    cose = %{1 => 2, 3 => -7, -1 => 1, -2 => bytes(x), -3 => bytes(y)}

    attested =
      <<0::128, byte_size(a.id)::16>> <> a.id <> CBOR.encode(cose)

    auth_data = auth_data(options.rp.id, 0x41, a.count) <> attested

    att =
      CBOR.encode(%{"fmt" => "none", "attStmt" => %{}, "authData" => bytes(auth_data)})

    %{
      "attestation" => b64(att),
      "client_data" => b64(client_data("webauthn.create", options.challenge, origin)),
      "name" => "Test key"
    }
  end

  @doc """
  The params for `navigator.credentials.get` answered from `options`; `count` is the
  authenticator's signature count after this signature. Options: `:origin`, `:key` (sign with
  another authenticator's key).
  """
  def get(%__MODULE__{} = a, options, count, opts \\ []) do
    origin = Keyword.get(opts, :origin, "http://localhost:4000")
    {_, priv} = Keyword.get(opts, :key, a.key)
    auth_data = auth_data(options.rpId, 0x01, count)
    client = client_data("webauthn.get", options.challenge, origin)
    signed = auth_data <> :crypto.hash(:sha256, client)

    %{
      "credential_id" => b64(a.id),
      "authenticator_data" => b64(auth_data),
      "signature" => b64(:crypto.sign(:ecdsa, :sha256, signed, [priv, :prime256v1])),
      "client_data" => b64(client)
    }
  end

  defp auth_data(rp_id, flags, count), do: :crypto.hash(:sha256, rp_id) <> <<flags, count::32>>

  defp client_data(type, challenge, origin),
    do: Jason.encode!(%{type: type, challenge: challenge, origin: origin})

  defp bytes(b), do: %CBOR.Tag{tag: :bytes, value: b}
  defp b64(b), do: Base.url_encode64(b, padding: false)
end
