defmodule QPBX.Directory.X509 do
  @moduledoc """
  The few certificates the directory needs, with OTP's `public_key`: P-256 keys, a certificate
  request, the authority's own certificate and the ones it signs. Everything goes in and out as DER.
  """
  @type der :: binary()

  @ec {1, 2, 840, 10_045, 2, 1}
  @p256 {1, 2, 840, 10_045, 3, 1, 7}
  @ecdsa_sha256 {1, 2, 840, 10_045, 4, 3, 2}
  @client_auth {1, 3, 6, 1, 5, 5, 7, 3, 2}
  # A hundred years, as the cell's own certificates: removing a cell ends its certificate.
  @days 36_500
  @authority "Q-PBX directory"
  # Ours are about 1 KB.
  @max_escaped_pem 8_192

  @doc "A new private key."
  @spec new_key() :: der()
  def new_key,
    do: :public_key.der_encode(:ECPrivateKey, :public_key.generate_key({:namedCurve, @p256}))

  @doc "The public key (its point) of a private one."
  @spec public(der()) :: binary()
  def public(key), do: key |> decode_key() |> elem(4)

  @doc "A certificate request for a key. The directory names the certificate, not the request."
  @spec request(der()) :: der()
  def request(key) do
    curve = {:asn1_OPENTYPE, :public_key.der_encode(:EcpkParameters, {:namedCurve, @p256})}
    algorithm = {:CertificationRequestInfo_subjectPKInfo_algorithm, @ec, curve}
    public = {:CertificationRequestInfo_subjectPKInfo, algorithm, public(key)}
    info = {:CertificationRequestInfo, :v1, name("Q-PBX cell"), public, []}
    signature = :public_key.sign(encode_info(info), :sha256, decode_key(key))
    signed_with = {:CertificationRequest_signatureAlgorithm, @ecdsa_sha256, :asn1_NOVALUE}

    :public_key.der_encode(
      :CertificationRequest,
      {:CertificationRequest, info, signed_with, signature}
    )
  end

  @doc "The public key in a request (P-256 only) signed with its private key."
  @spec requested_key(term()) :: {:ok, binary()} | {:error, :invalid_request}
  def requested_key(request) do
    {:CertificationRequest, info, {_, @ecdsa_sha256, _}, signature} =
      :public_key.der_decode(:CertificationRequest, request)

    {:CertificationRequestInfo, _, _, {_, {_, @ec, {:asn1_OPENTYPE, curve}}, public}, _} = info
    {:namedCurve, @p256} = :public_key.der_decode(:EcpkParameters, curve)

    true =
      :public_key.verify(
        encode_info(info),
        :sha256,
        signature,
        {{:ECPoint, public}, {:namedCurve, @p256}}
      )

    {:ok, public}
  rescue
    # OTP raises on anything it cannot read.
    _ -> {:error, :invalid_request}
  end

  @doc "The authority's certificate, signed with its own key."
  @spec authority(der()) :: der()
  def authority(key) do
    sign(@authority, public(key), key, [
      {:Extension, {2, 5, 29, 19}, true, {:BasicConstraints, true, 0}},
      {:Extension, {2, 5, 29, 15}, true, [:keyCertSign, :cRLSign]}
    ])
  end

  @doc "A client certificate (a cell's, or the directory front's), signed with the authority's key."
  @spec issue(String.t(), binary(), der()) :: der()
  def issue(name, public, authority_key) do
    sign(name, public, authority_key, [
      {:Extension, {2, 5, 29, 19}, true, {:BasicConstraints, false, :asn1_NOVALUE}},
      {:Extension, {2, 5, 29, 15}, true, [:digitalSignature]},
      {:Extension, {2, 5, 29, 37}, false, [@client_auth]}
    ])
  end

  @doc "Whether `certificate` is valid and signed by `authority`."
  @spec signed?(der(), der()) :: boolean()
  def signed?(certificate, authority), do: signed_key(certificate, authority) != nil

  @doc "Whether `certificate` has exactly this subject."
  @spec named?(der(), String.t()) :: boolean()
  def named?(certificate, name) do
    {:Certificate, tbs, _, _} = :public_key.pkix_decode_cert(certificate, :plain)
    elem(tbs, 6) == name(name)
  rescue
    _ -> false
  end

  @doc "Whether `certificate` is for `key` and signed by `authority`."
  @spec issued?(der(), der(), der()) :: boolean()
  def issued?(certificate, authority, key),
    do: signed_key(certificate, authority) == public(key)

  defp signed_key(certificate, authority) do
    {:ok, {{_, {:ECPoint, point}, _}, _}} =
      :public_key.pkix_path_validation(authority, [certificate], [])

    point
  rescue
    _ -> nil
  end

  @doc "The one certificate in a URL-escaped PEM text (nginx's `$ssl_client_escaped_cert`)."
  @spec from_escaped_pem(String.t()) :: {:ok, der()} | :error
  def from_escaped_pem(text) when byte_size(text) <= @max_escaped_pem do
    [{:Certificate, der, :not_encrypted}] = text |> URI.decode() |> :public_key.pem_decode()
    {:ok, der}
  rescue
    _ -> :error
  end

  def from_escaped_pem(_), do: :error

  @doc "The SHA-256 of the whole certificate, by which the directory knows it."
  @spec fingerprint(der()) :: String.t()
  def fingerprint(certificate),
    do: :sha256 |> :crypto.hash(certificate) |> Base.encode16(case: :lower)

  defp sign(subject, public, key, extensions) do
    today = Date.utc_today()

    :public_key.pkix_sign(
      {
        :OTPTBSCertificate,
        :v3,
        :binary.decode_unsigned(:crypto.strong_rand_bytes(16)),
        {:SignatureAlgorithm, @ecdsa_sha256, :asn1_NOVALUE},
        name(@authority),
        # From the day before: the other side's clock may be behind.
        {:Validity, time(Date.add(today, -1)), time(Date.add(today, @days))},
        name(subject),
        {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, @ec, {:namedCurve, @p256}},
         {:ECPoint, public}},
        :asn1_NOVALUE,
        :asn1_NOVALUE,
        key_ids(public, public(key)) ++ extensions
      },
      decode_key(key)
    )
  end

  # RFC 5280 asks for both, by a hash of the key (RFC 7093).
  defp key_ids(public, issuer) do
    [
      {:Extension, {2, 5, 29, 14}, false, key_id(public)},
      {:Extension, {2, 5, 29, 35}, false,
       {:AuthorityKeyIdentifier, key_id(issuer), :asn1_NOVALUE, :asn1_NOVALUE}}
    ]
  end

  defp key_id(public), do: :sha256 |> :crypto.hash(public) |> binary_part(0, 20)

  defp name(text),
    do: {:rdnSequence, [[{:AttributeTypeAndValue, {2, 5, 4, 3}, {:utf8String, text}}]]}

  # X.509 writes years up to 2049 with two digits.
  defp time(date) do
    <<_century::binary-2, short::binary>> = long = Date.to_iso8601(date, :basic) <> "000000Z"

    if date.year < 2050,
      do: {:utcTime, to_charlist(short)},
      else: {:generalTime, to_charlist(long)}
  end

  defp decode_key(key), do: :public_key.der_decode(:ECPrivateKey, key)
  defp encode_info(info), do: :public_key.der_encode(:CertificationRequestInfo, info)
end
