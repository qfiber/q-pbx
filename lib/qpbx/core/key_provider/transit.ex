defmodule QPBX.Core.KeyProvider.Transit do
  @moduledoc """
  HashiCorp Vault or OpenBao, Transit engine `encrypt` and `decrypt`, logged in with AppRole.
  Options: `address` (`https://vault.example.com:8200`), `mount` (`transit`), `key`, `role_id`,
  `secret_id`, optional `ca_file` (its certificate authority). An HSM behind Vault holds the key
  the same way.
  """
  alias QPBX.Core.KeyProvider

  def wrap(key, opts) do
    with {:ok, %{"data" => %{"ciphertext" => c}}} <-
           call(opts, "encrypt", %{"plaintext" => Base.encode64(key)}),
         do: {:ok, c}
  end

  def unwrap(blob, opts) do
    with {:ok, %{"data" => %{"plaintext" => p}}} <-
           call(opts, "decrypt", %{"ciphertext" => blob}),
         do: {:ok, Base.decode64!(p)}
  end

  defp call(opts, action, body) do
    url = "#{base(opts)}/v1/#{opts[:mount] || "transit"}/#{action}/#{opts[:key]}"

    with {:ok, token} <- login(opts) do
      KeyProvider.request(
        [method: :post, url: url, headers: [{"x-vault-token", token}], json: body] ++
          KeyProvider.tls(url, opts[:ca_file]),
        opts
      )
    end
  end

  defp login(opts) do
    url = base(opts) <> "/v1/auth/approle/login"
    body = %{"role_id" => opts[:role_id], "secret_id" => opts[:secret_id]}

    case KeyProvider.request(
           [method: :post, url: url, json: body] ++ KeyProvider.tls(url, opts[:ca_file]),
           opts
         ) do
      {:ok, %{"auth" => %{"client_token" => t}}} -> {:ok, t}
      {:ok, other} -> {:error, {:login, other}}
      error -> error
    end
  end

  defp base(opts), do: String.trim_trailing(opts[:address], "/")
end
