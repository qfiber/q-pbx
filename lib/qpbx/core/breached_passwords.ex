defmodule QPBX.Core.BreachedPasswords do
  @moduledoc """
  New passwords checked against known breached ones (ASVS 6.2.4, 6.2.12) through Have I Been
  Pwned's Pwned Passwords range API: only the first 5 hex characters of the password's SHA-1
  leave the server (k-anonymity, with padding on), and the answer lists every suffix with that
  prefix. A failure or a slow answer (3 s) lets the password through and is logged, so an outage
  never stops people from setting one. `config :qpbx, QPBX.Core.BreachedPasswords, enabled:
  false` turns it off (the tests do); `req_options` are added to the request.
  """
  require Logger

  @url "https://api.pwnedpasswords.com/range/"

  @doc "Whether the password is in a known breach (false when the service could not answer)."
  @spec breached?(String.t()) :: boolean()
  # sobelow_skip ["Crypto.WeakHash"]
  # SHA-1 is the range API's key (only its first 5 characters are sent), not how passwords are
  # stored (Argon2).
  def breached?(password) when is_binary(password) do
    config = Application.get_env(:qpbx, __MODULE__, [])

    if Keyword.get(config, :enabled, true) do
      <<prefix::binary-5, suffix::binary>> = Base.encode16(:crypto.hash(:sha, password))
      lookup(prefix, suffix, config[:req_options] || [])
    else
      false
    end
  end

  defp lookup(prefix, suffix, req_options) do
    case Req.get(
           [
             url: @url <> prefix,
             headers: [{"add-padding", "true"}],
             receive_timeout: 3_000,
             connect_options: [
               timeout: 3_000,
               transport_opts: [supported_groups: QPBX.Core.TLS.groups()]
             ],
             retry: false,
             decode_body: false
           ] ++ req_options
         ) do
      {:ok, %{status: 200, body: body}} ->
        found?(body, suffix)

      other ->
        Logger.warning("breached passwords: no answer (#{inspect(other)}); password let through")
        false
    end
  end

  # Lines "SUFFIX:COUNT"; padding lines have a count of 0.
  defp found?(body, suffix) do
    body
    |> String.split(["\r\n", "\n"], trim: true)
    |> Enum.any?(fn line ->
      case String.split(line, ":") do
        [^suffix, count] -> String.trim(count) not in ["", "0"]
        _ -> false
      end
    end)
  end
end
