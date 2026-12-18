defmodule QPBX.Core.BackupSettingsTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.BackupSettings

  @cert """
  -----BEGIN CERTIFICATE-----
  MIIBszCCAVmgAwIBAgIUQ2VydGlmaWNhdGVGb3JUZXN0aW5nMAoGCCqGSM49BAMC
  MBQxEjAQBgNVBAMMCXRlc3QtY2EwHhcNMjYwMTAxMDAwMDAwWhcNMzYwMTAxMDAw
  -----END CERTIFICATE-----
  """

  defp ca_error(pem) do
    attrs = %{
      type: "s3",
      s3_endpoint: "s3.example.test",
      s3_port: 443,
      s3_bucket: "backups",
      s3_region: "auto",
      s3_access_key: "key",
      s3_secret_key: "secret",
      s3_uri_style: "host",
      s3_ca_pem: pem,
      password: String.duplicate("p", 20),
      lock_days: 0
    }

    BackupSettings.changeset(%BackupSettings{id: true}, attrs).errors[:s3_ca_pem]
  end

  test "a store's certificate authority: certificates only (it reaches the playbook's variables)" do
    assert ca_error(@cert) == nil
    assert ca_error(@cert <> @cert) == nil
    assert ca_error(String.replace(@cert, "-----END", "{{ lookup('pipe', 'id') }}\n-----END"))
    assert ca_error("{{ x }}\n" <> @cert)
  end
end
