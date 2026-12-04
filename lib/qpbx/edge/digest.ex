defmodule QPBX.Edge.Digest do
  @moduledoc false
  # The answer to a phone's digest challenge (RFC 2617, MD5) for a request Q-PBX sends it: a
  # Grandstream challenges NOTIFY check-sync with its own account's login.

  @doc """
  The `Authorization` (401) or `Proxy-Authorization` (407) header line answering the challenge
  in `reply_headers`, or nil (no challenge, or not MD5).
  """
  def answer(code, reply_headers, method, uri, username, password) do
    {name, answer_name} =
      if code == 407,
        do: {"proxy-authenticate", "Proxy-Authorization"},
        else: {"www-authenticate", "Authorization"}

    with "Digest " <> params <- header(reply_headers, name),
         c = Map.new(Regex.scan(~r/(\w+)=(?:"([^"]*)"|([^\s,]+))/, params), &param/1),
         true <- c["algorithm"] in [nil, "MD5"] and is_binary(c["nonce"]) do
      ha1 = md5("#{username}:#{c["realm"]}:#{password}")
      ha2 = md5("#{method}:#{uri}")
      auth? = "auth" in String.split(c["qop"] || "", ~r/\s*,\s*/)
      cnonce = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

      response =
        if auth?,
          do: md5("#{ha1}:#{c["nonce"]}:00000001:#{cnonce}:auth:#{ha2}"),
          else: md5("#{ha1}:#{c["nonce"]}:#{ha2}")

      fields =
        [
          ~s(username="#{username}"),
          ~s(realm="#{c["realm"]}"),
          ~s(nonce="#{c["nonce"]}"),
          ~s(uri="#{uri}"),
          ~s(response="#{response}"),
          "algorithm=MD5"
        ] ++
          if(auth?, do: [~s(qop=auth), "nc=00000001", ~s(cnonce="#{cnonce}")], else: []) ++
          if(c["opaque"], do: [~s(opaque="#{c["opaque"]}")], else: [])

      "#{answer_name}: Digest " <> Enum.join(fields, ", ") <> "\r\n"
    else
      _ -> nil
    end
  end

  defp header(headers, name) do
    Enum.find_value(String.split(headers, "\r\n"), fn line ->
      with [n, v] <- String.split(line, ":", parts: 2),
           true <- String.downcase(String.trim(n)) == name,
           do: String.trim(v),
           else: (_ -> nil)
    end)
  end

  defp param([_, k, quoted, bare]),
    do: {String.downcase(k), if(quoted == "", do: bare, else: quoted)}

  defp param([_, k, quoted]), do: {String.downcase(k), quoted}

  # sobelow_skip ["Crypto.WeakHash"]
  # SIP digest (RFC 2617) is MD5: the only algorithm the phones offer.
  defp md5(s), do: :crypto.hash(:md5, s) |> Base.encode16(case: :lower)
end
