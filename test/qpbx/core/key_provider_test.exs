defmodule QPBX.Core.KeyProviderTest do
  use ExUnit.Case, async: false
  alias QPBX.Core.KeyProvider

  @key :crypto.strong_rand_bytes(32)

  setup do
    old = Application.get_env(:qpbx, KeyProvider)
    on_exit(fn -> Application.put_env(:qpbx, KeyProvider, old) end)
    System.put_env("AWS_ACCESS_KEY_ID", "AKIDTEST")
    System.put_env("AWS_SECRET_ACCESS_KEY", "secret")
    :ok
  end

  test "local source decodes a 32-byte base64 key and refuses anything else" do
    Application.put_env(:qpbx, KeyProvider, source: :local, key: Base.encode64(@key))
    assert KeyProvider.master_key() == @key
    Application.put_env(:qpbx, KeyProvider, source: :local, key: Base.encode64("short"))
    assert_raise RuntimeError, ~r/32 bytes/, &KeyProvider.master_key/0
  end

  test "AWS KMS: unwraps the stored blob with a signed Decrypt bound to Q-PBX" do
    dir = System.tmp_dir!() |> Path.join("kms-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    blob_file = Path.join(dir, "master-key.kms")
    File.write!(blob_file, "QkxPQg==\n")

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "x-amz-target") == ["TrentService.Decrypt"]
      assert [auth] = Plug.Conn.get_req_header(conn, "authorization")

      assert auth =~ "AWS4-HMAC-SHA256 Credential=AKIDTEST/" and
               auth =~ "/eu-central-1/kms/aws4_request"

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      assert body["CiphertextBlob"] == "QkxPQg=="
      assert body["EncryptionContext"] == %{"app" => "q-pbx", "purpose" => "cloak-master-key"}
      Req.Test.json(conn, %{"Plaintext" => Base.encode64(@key)})
    end)

    Application.put_env(:qpbx, KeyProvider,
      source: :aws_kms,
      region: "eu-central-1",
      key_id: "alias/qpbx",
      blob_file: blob_file,
      req_options: [plug: {Req.Test, __MODULE__}, retry: false]
    )

    assert KeyProvider.master_key() == @key
  end

  test "AWS KMS without keys in the environment signs with the instance role's (IMDSv2)" do
    System.delete_env("AWS_ACCESS_KEY_ID")
    System.delete_env("AWS_SECRET_ACCESS_KEY")

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"PUT", "/latest/api/token"} ->
          assert Plug.Conn.get_req_header(conn, "x-aws-ec2-metadata-token-ttl-seconds") == ["300"]
          Plug.Conn.send_resp(conn, 200, "TOKEN")

        {"GET", "/latest/meta-data/iam/security-credentials/"} ->
          assert Plug.Conn.get_req_header(conn, "x-aws-ec2-metadata-token") == ["TOKEN"]
          Plug.Conn.send_resp(conn, 200, "qpbx-role\n")

        {"GET", "/latest/meta-data/iam/security-credentials/qpbx-role"} ->
          Plug.Conn.send_resp(
            conn,
            200,
            ~s({"AccessKeyId":"ASIAROLE","SecretAccessKey":"s","Token":"session"})
          )

        {"POST", "/"} ->
          [auth] = Plug.Conn.get_req_header(conn, "authorization")
          assert auth =~ "Credential=ASIAROLE/"
          assert Plug.Conn.get_req_header(conn, "x-amz-security-token") == ["session"]
          Req.Test.json(conn, %{"CiphertextBlob" => "V1JBUFBFRA=="})
      end
    end)

    assert {:ok, "V1JBUFBFRA=="} =
             KeyProvider.wrap(@key,
               source: :aws_kms,
               region: "eu-central-1",
               key_id: "alias/qpbx",
               imds: "http://imds.test",
               req_options: [plug: {Req.Test, __MODULE__}, retry: false]
             )
  end

  test "a key service's address must be https: the plain key would cross it when wrapped" do
    env = %{
      "QPBX_KEY_PROVIDER" => "aws_kms",
      "QPBX_KMS_REGION" => "eu-central-1",
      "QPBX_KMS_KEY_ID" => "alias/qpbx"
    }

    assert KeyProvider.from_env(Map.put(env, "QPBX_KMS_ENDPOINT", "https://kms.test"))[:endpoint]

    assert_raise RuntimeError, ~r/https/, fn ->
      KeyProvider.from_env(Map.put(env, "QPBX_KMS_ENDPOINT", "http://kms.test"))
    end
  end

  test "AWS KMS: a refusal stops start-up with a clear error" do
    dir = System.tmp_dir!() |> Path.join("kms-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "b"), "QkxPQg==")

    Req.Test.stub(
      __MODULE__,
      &Plug.Conn.send_resp(&1, 400, ~s({"__type":"AccessDeniedException"}))
    )

    Application.put_env(:qpbx, KeyProvider,
      source: :aws_kms,
      region: "eu-central-1",
      key_id: "k",
      blob_file: Path.join(dir, "b"),
      req_options: [plug: {Req.Test, __MODULE__}, retry: false]
    )

    assert_raise RuntimeError, ~r/could not unwrap/, &KeyProvider.master_key/0
  end

  test "wrap sends Encrypt with the key and the same context" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "x-amz-target") == ["TrentService.Encrypt"]
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      assert Base.decode64!(body["Plaintext"]) == @key
      assert body["EncryptionContext"]["purpose"] == "cloak-master-key"
      Req.Test.json(conn, %{"CiphertextBlob" => "V1JBUFBFRA=="})
    end)

    assert {:ok, "V1JBUFBFRA=="} =
             KeyProvider.wrap(@key,
               source: :aws_kms,
               region: "eu-central-1",
               key_id: "k",
               req_options: [plug: {Req.Test, __MODULE__}]
             )
  end

  defp plug, do: [plug: {Req.Test, __MODULE__}, retry: false]

  defp body(conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    {conn, if(body == "", do: %{}, else: decode(conn, body))}
  end

  defp decode(conn, body) do
    if Plug.Conn.get_req_header(conn, "content-type") |> List.first() |> String.contains?("form"),
      do: URI.decode_query(body),
      else: Jason.decode!(body)
  end

  test "Google Cloud KMS: a token from a JWT the service account signs, then encrypt and decrypt with the context" do
    rsa = :public_key.generate_key({:rsa, 2048, 65_537})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, rsa)])
    {:RSAPrivateKey, _, n, e, _, _, _, _, _, _, _} = rsa
    pub = {:RSAPublicKey, n, e}
    file = Path.join(System.tmp_dir!(), "gcp-#{System.unique_integer([:positive])}.json")

    File.write!(
      file,
      Jason.encode!(%{
        "client_email" => "qpbx@p.iam.gserviceaccount.com",
        "private_key" => pem,
        "token_uri" => "https://oauth2.test/token"
      })
    )

    key_name = "projects/p/locations/global/keyRings/r/cryptoKeys/k"
    aad = Base.encode64(Jason.encode!(KeyProvider.context()))

    Req.Test.stub(__MODULE__, fn conn ->
      {conn, b} = body(conn)

      case conn.request_path do
        "/token" ->
          [h, c, sig] = String.split(b["assertion"], ".")

          assert :public_key.verify(
                   h <> "." <> c,
                   :sha256,
                   Base.url_decode64!(sig, padding: false),
                   pub
                 )

          claims = Jason.decode!(Base.url_decode64!(c, padding: false))
          assert claims["iss"] == "qpbx@p.iam.gserviceaccount.com"
          assert claims["scope"] == "https://www.googleapis.com/auth/cloudkms"
          Req.Test.json(conn, %{"access_token" => "tok"})

        "/v1/" <> rest ->
          assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer tok"]
          assert b["additionalAuthenticatedData"] == aad

          case String.split(rest, ":") do
            [^key_name, "encrypt"] ->
              Req.Test.json(conn, %{
                "ciphertext" => Base.encode64("W" <> Base.decode64!(b["plaintext"]))
              })

            [^key_name, "decrypt"] ->
              Req.Test.json(conn, %{
                "plaintext" => Base.encode64(binary_part(Base.decode64!(b["ciphertext"]), 1, 32))
              })
          end
      end
    end)

    opts = [source: :gcp_kms, key: key_name, credentials_file: file, req_options: plug()]
    assert {:ok, blob} = KeyProvider.wrap(@key, opts)
    assert {:ok, @key} = KeyProvider.unwrap(blob, opts)
  end

  test "Azure Key Vault: a client-credentials token, then wrapkey; the blob names the version that unwraps it" do
    Req.Test.stub(__MODULE__, fn conn ->
      {conn, b} = body(conn)

      case conn.request_path do
        "/tenant-1/oauth2/v2.0/token" ->
          assert b["client_id"] == "app" and b["client_secret"] == "s3cret"
          assert b["scope"] == "https://vault.azure.net/.default"
          Req.Test.json(conn, %{"access_token" => "tok"})

        "/keys/qpbx/wrapkey" ->
          assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer tok"]
          assert b["alg"] == "RSA-OAEP-256"

          Req.Test.json(conn, %{
            "kid" => "https://v.vault.azure.net/keys/qpbx/v7",
            "value" => "WRAPPED" <> b["value"]
          })

        "/keys/qpbx/v7/unwrapkey" ->
          "WRAPPED" <> v = b["value"]
          Req.Test.json(conn, %{"value" => v})
      end
    end)

    opts = [
      source: :azure_key_vault,
      key_url: "https://v.vault.azure.net/keys/qpbx",
      tenant_id: "tenant-1",
      client_id: "app",
      client_secret: "s3cret",
      login_url: "https://login.test/",
      req_options: plug()
    ]

    assert {:ok, "https://v.vault.azure.net/keys/qpbx/v7 " <> _ = blob} =
             KeyProvider.wrap(@key, opts)

    assert {:ok, @key} = KeyProvider.unwrap(blob, opts)

    assert {:error, :blob_for_another_key} =
             KeyProvider.unwrap("https://evil.test/keys/x " <> "v", opts)
  end

  test "Vault or OpenBao: AppRole login, then Transit encrypt and decrypt with its token" do
    Req.Test.stub(__MODULE__, fn conn ->
      {conn, b} = body(conn)

      case conn.request_path do
        "/v1/auth/approle/login" ->
          assert b == %{"role_id" => "role", "secret_id" => "sid"}
          Req.Test.json(conn, %{"auth" => %{"client_token" => "hvs.t"}})

        "/v1/transit/encrypt/qpbx" ->
          assert Plug.Conn.get_req_header(conn, "x-vault-token") == ["hvs.t"]
          Req.Test.json(conn, %{"data" => %{"ciphertext" => "vault:v1:" <> b["plaintext"]}})

        "/v1/transit/decrypt/qpbx" ->
          "vault:v1:" <> p = b["ciphertext"]
          Req.Test.json(conn, %{"data" => %{"plaintext" => p}})
      end
    end)

    opts = [
      source: :vault,
      address: "https://vault.test:8200/",
      key: "qpbx",
      role_id: "role",
      secret_id: "sid",
      req_options: plug()
    ]

    assert {:ok, "vault:v1:" <> _ = blob} = KeyProvider.wrap(@key, opts)
    assert {:ok, @key} = KeyProvider.unwrap(blob, opts)
  end

  test "settings from the environment: each provider's own, a missing one named" do
    assert [source: :local, key: "k"] = KeyProvider.from_env(%{"QPBX_CLOAK_KEY" => "k"})

    assert KeyProvider.from_env(%{
             "QPBX_KEY_PROVIDER" => "vault",
             "QPBX_VAULT_ADDR" => "https://v",
             "QPBX_VAULT_KEY" => "k",
             "QPBX_VAULT_ROLE_ID" => "r",
             "QPBX_VAULT_SECRET_ID" => "s"
           })[:mount] == "transit"

    assert_raise RuntimeError, ~r/QPBX_AZURE_TENANT_ID/, fn ->
      KeyProvider.from_env(%{
        "QPBX_KEY_PROVIDER" => "azure_key_vault",
        "QPBX_AZURE_KEY_URL" => "u"
      })
    end

    assert_raise RuntimeError, ~r/unknown/, fn ->
      KeyProvider.from_env(%{"QPBX_KEY_PROVIDER" => "x"})
    end
  end
end
