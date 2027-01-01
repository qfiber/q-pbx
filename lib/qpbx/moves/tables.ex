defmodule QPBX.Moves.Tables do
  @moduledoc """
  What of the database belongs to a company, for moving it to another cell: every table with a
  `tenant_id` is either copied or left out with a reason (a test fails for one that is in neither
  list, or whose secrets or files are not named).
  """

  @type table :: %{
          name: String.t(),
          secrets: [String.t()],
          files: [String.t()],
          trunk: boolean(),
          numbered: [String.t()]
        }

  # In the order they are written: a row's foreign keys lead to rows before it. `secrets`: columns
  # encrypted with the cell's master key; `files`: columns with a key of `QPBX.Storage`; `trunk`:
  # `trunk_id` may be one of the cell's own trunks, which has another id in the next cell;
  # `numbered`: columns whose number or id each cell gives out itself.
  @copied [
    {"tenants", files: ~w(logo_light logo_dark)},
    {"call_settings", []},
    {"number_rules", []},
    {"tenant_mail_settings", secrets: ~w(smtp_password)},
    {"tenant_sso_settings", secrets: ~w(client_secret)},
    {"push_settings", secrets: ~w(push_token)},
    {"recording_policies", []},
    {"reach_settings", []},
    {"reach_opt_outs", []},
    {"crm_connections", secrets: ~w(token)},
    {"feature_codes", []},
    {"parking_lots", []},
    {"holidays", []},
    {"locations", []},
    {"contacts", []},
    {"prompts", files: ~w(file_key)},
    {"announcements", []},
    {"voice_agents", secrets: ~w(password)},
    {"time_conditions", []},
    {"ivrs", []},
    {"ring_groups", []},
    {"paging_groups", []},
    {"conferences", []},
    {"queues", []},
    {"fax_boxes", []},
    {"extensions", []},
    {"users", secrets: ~w(totp_secret)},
    {"user_roles", []},
    {"passkeys", []},
    {"api_keys", []},
    {"api_idempotency", []},
    {"agent_changes", []},
    {"sip_credentials", secrets: ~w(password)},
    {"devices", secrets: ~w(push_token prov_secret)},
    {"mailboxes", []},
    {"greetings", files: ~w(file_key)},
    {"voicemails", files: ~w(file_key)},
    {"wakeup_calls", []},
    {"emergency_callbacks", []},
    {"agent_sessions", []},
    {"dial_groups", []},
    {"dial_rules", []},
    {"trunks", secrets: ~w(password), numbered: ~w(edge_id)},
    {"trunk_addresses", []},
    {"outbound_routes", []},
    {"route_trunks", trunk: true},
    {"dids", trunk: true},
    {"inbound_rules", []},
    {"fraud_blocks", []},
    {"firewall_entries", []},
    {"webhook_endpoints", secrets: ~w(secret)},
    {"webhook_deliveries", []},
    {"alert_channels", secrets: ~w(secret)},
    {"alerts", []},
    {"notification_preferences", []},
    {"notifications", []},
    {"cdrs", files: ~w(recording_key)},
    {"call_paths", []},
    {"call_usage", []},
    {"usage_daily", []},
    {"recordings", files: ~w(file_key)},
    {"queue_calls", []},
    {"reach_calls", []},
    {"crm_calls", []},
    {"faxes", files: ~w(storage_key original_key)},
    {"fax_mail_seen", []},
    {"sip_messages", []},
    {"provisioning_logs", []},
    {"audit_logs", numbered: ~w(id)}
  ]

  @left_out %{
    "user_sessions" => "people sign in again in the new cell",
    "billing_days" => "the directory has the days a cell counted",
    "billing_discounts" => "goes with the company's bill (M-5)",
    "billing_cell_discounts" => "the directory's",
    "billing_statements" => "the directory's; those of a cell stay with who made them"
  }

  @plain %{secrets: [], files: [], trunk: false, numbered: []}
  @tables for {name, opts} <- @copied,
              do: @plain |> Map.put(:name, name) |> Map.merge(Map.new(opts))
  @by_name Map.new(@tables, &{&1.name, &1})

  @doc "The tables that are copied, in the order they are written."
  @spec copied() :: [table()]
  def copied, do: @tables

  @doc "One of them by name."
  @spec fetch(String.t()) :: {:ok, table()} | :error
  def fetch(name), do: Map.fetch(@by_name, name)

  @doc "The tables that are not, each with the reason."
  @spec left_out() :: %{String.t() => String.t()}
  def left_out, do: @left_out
end
