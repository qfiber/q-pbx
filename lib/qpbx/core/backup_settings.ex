defmodule QPBX.Core.BackupSettings do
  @moduledoc """
  Backups set up in the portal (one row): an S3-compatible store or an SFTP server, and the
  restic password. The root command `qpbx-backup-config portal` reads them through
  `QPBX.Release.backup_settings/0` and checks every value again before writing configuration.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :boolean, autogenerate: false}
  schema "backup_settings" do
    field :type, :string, default: "s3"
    field :s3_endpoint, :string
    field :s3_port, :integer, default: 443
    field :s3_bucket, :string
    field :s3_region, :string, default: "auto"
    field :s3_access_key, QPBX.Core.Encrypted.Binary, redact: true
    field :s3_secret_key, QPBX.Core.Encrypted.Binary, redact: true
    field :s3_uri_style, :string, default: "path"
    field :s3_ca_pem, :string
    field :sftp_host, :string
    field :sftp_port, :integer, default: 22
    field :sftp_user, :string, default: "qpbx-backup"
    field :password, QPBX.Core.Encrypted.Binary, redact: true
    field :lock_days, :integer, default: 0
    timestamps(type: :utc_datetime)
  end

  # The same rules as qpbx-backup-config: the values go into configuration files.
  @host ~r/^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$/
  @key ~r/^[A-Za-z0-9+\/=._-]+$/

  @doc "A random restic password, for the portal to show."
  @spec new_password() :: String.t()
  def new_password, do: 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, ~w(type s3_endpoint s3_port s3_bucket s3_region s3_access_key s3_secret_key
                      s3_uri_style s3_ca_pem sftp_host sftp_port sftp_user password lock_days)a,
      empty_values: [""]
    )
    |> validate_required([:type, :password])
    |> validate_inclusion(:type, ~w(s3 sftp))
    |> validate_length(:password, min: 16, max: 200)
    |> validate_format(:password, ~r/^[A-Za-z0-9+\/=._-]+$/)
    |> validate_number(:lock_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 21)
    |> by_type()
  end

  defp by_type(cs) do
    case get_field(cs, :type) do
      "s3" ->
        cs
        |> validate_required(
          ~w(s3_endpoint s3_port s3_bucket s3_region s3_access_key s3_secret_key s3_uri_style)a
        )
        |> validate_format(:s3_endpoint, @host, message: "a host name or an address")
        |> validate_format(:s3_bucket, ~r/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/)
        |> validate_format(:s3_region, ~r/^[a-z0-9-]{1,40}$/)
        |> validate_format(:s3_access_key, @key)
        |> validate_format(:s3_secret_key, @key)
        |> validate_inclusion(:s3_uri_style, ~w(host path))
        |> validate_number(:s3_port, greater_than: 0, less_than: 65_536)
        |> validate_change(:s3_ca_pem, &pem/2)

      _ ->
        cs
        |> validate_required(~w(sftp_host sftp_port sftp_user)a)
        |> validate_format(:sftp_host, @host)
        |> validate_format(:sftp_user, ~r/^[a-z_][a-z0-9_-]{0,31}$/)
        |> validate_number(:sftp_port, greater_than: 0, less_than: 65_536)
    end
  end

  # Certificates only, as qpbx-backup-config checks them again: base64 between the markers (the
  # text reaches the installer's answers and the playbook's variables).
  @pem ~r/\A\s*(-----BEGIN CERTIFICATE-----\r?\n([A-Za-z0-9+\/=]{1,76}\r?\n)+-----END CERTIFICATE-----\s*)+\z/
  defp pem(_, pem),
    do: if(pem =~ @pem, do: [], else: [s3_ca_pem: "a PEM certificate"])

  @doc "Where the backups go, in words (no keys)."
  @spec target(%__MODULE__{}) :: String.t()
  def target(%__MODULE__{type: "s3"} = s), do: "s3://#{s.s3_bucket} at #{s.s3_endpoint}"
  def target(%__MODULE__{} = s), do: "#{s.sftp_user}@#{s.sftp_host}:#{s.sftp_port}"

  @doc "The settings as qpbx-backup-config reads them."
  @spec to_config(%__MODULE__{}) :: map()
  def to_config(%__MODULE__{} = s) do
    %{
      type: s.type,
      password: s.password,
      lock_days: s.lock_days,
      s3: %{
        endpoint: s.s3_endpoint,
        port: s.s3_port,
        bucket: s.s3_bucket,
        region: s.s3_region,
        access_key: s.s3_access_key,
        secret_key: s.s3_secret_key,
        uri_style: s.s3_uri_style,
        ca_pem: s.s3_ca_pem || ""
      },
      sftp: %{host: s.sftp_host, port: s.sftp_port, user: s.sftp_user}
    }
  end
end
