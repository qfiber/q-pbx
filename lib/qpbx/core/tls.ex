defmodule QPBX.Core.TLS do
  @moduledoc """
  TLS for connections the app opens (mail, syslog, webhooks, outside services): the peer's
  certificate checked against the system's authorities and its name, and the key exchange
  post-quantum first. `groups/0` offers the hybrid X25519MLKEM768 first and the classic groups
  after it, so a server without ML-KEM still connects (X25519, no extra round trip). OTP's own
  default offers X25519 first and never reaches ML-KEM. The server side (nginx, Kamailio) uses
  the same order (`qpbx_tls_groups` in Ansible). Only the groups this system's crypto has are
  offered: built against an OpenSSL without ML-KEM, it is the classic ones (naming one it lacks
  would break the connection instead of falling back).
  """

  @groups [:x25519mlkem768, :x25519, :secp256r1, :secp384r1]

  @doc """
  The system's certificate authorities and, with `ca_file` (a PEM file the installation set,
  never a path from a request), its own.
  """
  @spec cacerts(String.t() | nil) :: [binary()]
  def cacerts(ca_file \\ nil), do: :public_key.cacerts_get() ++ extra_cacerts(ca_file)

  defp extra_cacerts(nil), do: []
  defp extra_cacerts(""), do: []

  # sobelow_skip ["Traversal.FileModule"]
  defp extra_cacerts(path) do
    case File.read(path) do
      {:ok, pem} -> certificates(pem)
      {:error, _} -> []
    end
  end

  @doc "The certificates in a PEM text (nil: none), to add to `cacerts/1`."
  @spec certificates(String.t() | nil) :: [binary()]
  def certificates(pem),
    do: for({:Certificate, der, _} <- :public_key.pem_decode(pem || ""), do: der)

  @doc "The key exchange groups for a TLS client, post-quantum first (`supported_groups`)."
  @spec groups() :: [atom()]
  def groups do
    available = :ssl.groups()
    Enum.filter(@groups, &(&1 in available))
  end

  @doc """
  `:ssl` options for a client to `host`: verified against the system's authorities, by its name
  (OTP's defaults check the peer but have no authorities), post-quantum first.
  """
  @spec client_opts(String.t(), String.t() | nil) :: keyword()
  def client_opts(host, ca_file \\ nil) when is_binary(host) do
    [
      verify: :verify_peer,
      cacerts: cacerts(ca_file),
      server_name_indication: String.to_charlist(host),
      depth: 10,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      supported_groups: groups()
    ]
  end
end
