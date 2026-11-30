defmodule QPBX.Repo.Migrations.SipTraces do
  @moduledoc "SIP traces (4-10): captured messages, each call leg's SIP Call-ID and media facts."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:sip_messages, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :call_id, :string, null: false
      add :at, :utc_datetime_usec, null: false
      # "ip:port" each; transport "udp", "tcp" or "sctp" (TLS shows as tcp).
      add :src, :string, null: false
      add :dst, :string, null: false
      add :proto, :string, null: false
      # A request's method, or a response's status (and the CSeq method it answers).
      add :method, :string
      add :status, :integer
      add :cseq_method, :string
      # The message, secrets removed (QPBX.Telephony.Trace.Sip.redact/1).
      add :payload, :binary, null: false
    end

    create index(:sip_messages, [:tenant_id, :call_id])
    create index(:sip_messages, [:at])
    RLS.enable("sip_messages")

    alter table(:cdrs) do
      add :sip_call_id, :string
      # FreeSWITCH's media counters and addresses for the leg (QPBX.Telephony.Cdrs).
      add :facts, :map
    end

    create index(:cdrs, [:sip_call_id])

    alter table(:plans) do
      # nil: 7 days.
      add :sip_trace_days, :integer
    end
  end
end
