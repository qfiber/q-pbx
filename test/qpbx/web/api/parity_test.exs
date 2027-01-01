defmodule QPBX.Web.Api.ParityTest do
  @moduledoc """
  Anything a person can do in the portal, code can do through the API (spec). Every
  `handle_event` of every portal page must be mapped here to an existing `/v1` route, or be
  listed as form-only or personal. A new portal action without an API route fails this test.
  """
  use ExUnit.Case, async: true

  # Page events that only change the form on screen, or read again what is shown (`check`:
  # the health checks run now; their results are at /health/details for code; `show_token`:
  # the monitoring token, which code already holds).
  @ui_only ~w(validate validate_ pick_country edit_kind new_kind validate_kind validate_special validate_class validate_emergency validate_device validate_greeting
              validate_channel validate_email validate_captcha validate_push validate_update validate_syslog dismiss hide_secret edit edit_push cancel
              open refresh filter check pick compose validate_send show_token)

  # A signed-in person's own sessions: an API key is not a person. And who may sign in.
  @personal %{
    "account/account_live" =>
      ~w(revoke revoke_others save_profile save_password start_totp confirm_totp disable_totp
         new_codes ask add_passkey remove_passkey),
    # A person's own bell and settings: an API key is not a person.
    "account/notifications_live" => ~w(read read_all save_settings),
    # An agent's change waits for a person: a key never approves one.
    "tenant/agent_changes_live" => ~w(approve reject set_always),
    # A person accepts the terms; finishing the welcome steps only stops the page opening.
    "platform/welcome_live" => ~w(accept finish),
    # Finishing the reseller's wizard only stops its home opening there; the DNS check reads.
    "reseller/welcome_live" => ~w(finish check_dns test_email),
    # Who may sign in or hold a key is a signed-in person's choice: a key that could make a key
    # or an admin, or clear someone's 2FA, would hand its holder an account past 2FA.
    "account/api_keys_live" => ~w(save),
    "platform/admins_live" => ~w(add reset_2fa),
    "platform/tenant_live" => ~w(add_admin reset_2fa),
    # Whose server becomes a cell, and mail to a reseller's admins after a move: once, by hand.
    "platform/cells_live" => ~w(invite),
    # A company's move between cells: once, watched by the person who changes its DNS records.
    "cells/moves_live" => ~w(start),
    "cells/move_live" => ~w(typed switch remove_copy),
    "platform/resellers_live" => ~w(send_setup_links),
    "tenant/users_live" => ~w(reset_2fa),
    "tenant/sso_live" => ~w(save remove new_token revoke_token)
  }

  # The call-flow editor changes a number, a time condition, an IVR, an announcement, an
  # AI voice agent, a ring group or a queue, depending on the branch.
  @flow [
    "PUT /v1/numbers/:id/destination",
    "PATCH /v1/time-conditions/:id",
    "PATCH /v1/ivrs/:id",
    "PATCH /v1/announcements/:id",
    "PATCH /v1/voice-agents/:id",
    "PATCH /v1/ring-groups/:id",
    "PATCH /v1/queues/:id"
  ]

  @parity %{
    "platform/calls_live" => %{"hangup" => "POST /v1/calls/:id/hangup"},
    "tenant/live_calls_live" => %{
      "listen" => "POST /v1/calls/listen",
      "hangup" => "POST /v1/calls/:id/hangup",
      "transfer" => "POST /v1/calls/:id/transfer"
    },
    "platform/tenant_number_format_live" => %{
      "save" => "PUT /v1/tenants/:tenant_id/number-format",
      "reset" => "DELETE /v1/tenants/:tenant_id/number-format"
    },
    "platform/health_live" => %{
      "check_updates" => "POST /v1/server-updates/check",
      "drain" => "PATCH /v1/media-servers/:host"
    },
    "platform/backups_live" => %{"run" => "POST /v1/backups/:kind/run"},
    "platform/backup_setup" => %{"turn_on" => "POST /v1/backups/setup"},
    "tenant/reach_live" => %{
      "test" => "POST /v1/reach/calls",
      "cancel_call" => "POST /v1/reach/calls/:id/cancel"
    },
    "tenant/reach_settings_live" => %{"save" => "PATCH /v1/reach/settings"},
    "tenant/reach_opt_outs_live" => %{
      "add" => "POST /v1/reach/opt-outs",
      "delete" => "DELETE /v1/reach/opt-outs/:id"
    },
    "tenant/contacts_live" => %{
      "save" => ["POST /v1/contacts", "PATCH /v1/contacts/:id"],
      "delete" => "DELETE /v1/contacts/:id"
    },
    "tenant/locations_live" => %{
      "save" => ["POST /v1/locations", "PATCH /v1/locations/:id"],
      "delete" => "DELETE /v1/locations/:id"
    },
    "tenant/announcements_live" => %{
      "save" => ["POST /v1/announcements", "PATCH /v1/announcements/:id"],
      "delete" => "DELETE /v1/announcements/:id"
    },
    "tenant/voice_agents_live" => %{
      "save" => ["POST /v1/voice-agents", "PATCH /v1/voice-agents/:id"],
      "delete" => "DELETE /v1/voice-agents/:id"
    },
    "tenant/fax_boxes_live" => %{
      "save" => ["POST /v1/fax-boxes", "PATCH /v1/fax-boxes/:id"],
      "delete" => "DELETE /v1/fax-boxes/:id"
    },
    "tenant/faxes_live" => %{"delete" => "DELETE /v1/faxes/:id", "send" => "POST /v1/faxes"},
    "platform/tenant_import_live" => %{
      "check" => "POST /v1/tenants/:id/freepbx-import",
      "import" => "POST /v1/tenants/:id/freepbx-import"
    },
    "tenant/mobile_push_live" => %{
      "save" => "PATCH /v1/push-settings",
      "remove_token" => "PATCH /v1/push-settings",
      "check" => "POST /v1/push-settings/check",
      "switch" => "PATCH /v1/extensions/:id"
    },
    "tenant/crm_live" => %{
      "save" => "PUT /v1/crm/hubspot",
      "test" => "POST /v1/crm/hubspot/test",
      "remove" => "DELETE /v1/crm/hubspot"
    },
    "tenant/domain_live" => %{"save" => "PUT /v1/domain", "check_dns" => "GET /v1/domain"},
    "tenant/brand_live" => %{
      "save" => "PATCH /v1/brand",
      "upload_logo" => "PUT /v1/brand/logos/:theme",
      "remove_logos" => "DELETE /v1/brand/logos/:theme"
    },
    "tenant/mail_settings_live" => %{
      "save" => "PATCH /v1/mail-settings",
      "remove" => "PATCH /v1/mail-settings",
      "test" => "POST /v1/mail-settings/test"
    },
    "tenant/incoming_rules_live" => %{
      "add" => "POST /v1/incoming-rules",
      "delete" => "DELETE /v1/incoming-rules/:id",
      # A quick button adds a rule.
      "quick" => "POST /v1/incoming-rules",
      "try" => "POST /v1/incoming-rules/check"
    },
    "tenant/dial_rules_live" => %{
      "add" => "POST /v1/dial-rules",
      "delete" => "DELETE /v1/dial-rules/:id",
      # A preset adds rules.
      "preset" => "POST /v1/dial-rules",
      "try" => "POST /v1/dial-rules/check",
      "add_group" => "POST /v1/dial-groups",
      "member" => "PATCH /v1/dial-groups/:id",
      "delete_group" => "DELETE /v1/dial-groups/:id"
    },
    "tenant/call_flow_live" => %{
      "search" => "GET /v1/extensions",
      "assign" => @flow,
      "place" => @flow,
      "clear" => @flow
    },
    "tenant/feature_codes_live" => %{"save" => "PUT /v1/feature-codes"},
    "tenant/call_settings_live" => %{"save" => "PATCH /v1/call-settings"},
    "tenant/parking_live" => %{"save" => "PATCH /v1/parking"},
    "tenant/wakeups_live" => %{"save" => "POST /v1/wakeups", "cancel" => "DELETE /v1/wakeups/:id"},
    "tenant/recordings_live" => %{
      "delete" => "DELETE /v1/recordings/:id",
      "rule" => "PUT /v1/recording-rules",
      "retention" => "PUT /v1/recording-retention"
    },
    "tenant/ivrs_live" => %{
      "save" => "POST /v1/ivrs",
      "delete" => "DELETE /v1/ivrs/:id"
    },
    "tenant/time_conditions_live" => %{
      "save" => "POST /v1/time-conditions",
      "override" => "POST /v1/time-conditions/:id/override",
      "delete" => "DELETE /v1/time-conditions/:id"
    },
    "tenant/holidays_live" => %{
      "add" => "POST /v1/holidays",
      "delete" => "DELETE /v1/holidays/:id"
    },
    "tenant/conference_now" => %{"act" => "POST /v1/conferences/:id/actions"},
    "tenant/conferences_live" => %{
      "save" => "POST /v1/conferences",
      "delete" => "DELETE /v1/conferences/:id"
    },
    "tenant/queues_live" => %{
      "save" => "POST /v1/queues",
      "delete" => "DELETE /v1/queues/:id"
    },
    "tenant/paging_groups_live" => %{
      "save" => "POST /v1/paging-groups",
      "delete" => "DELETE /v1/paging-groups/:id"
    },
    "tenant/agent_status" => %{
      "set" => "PATCH /v1/agents/:id",
      "listen" => "POST /v1/calls/listen"
    },
    "tenant/ring_groups_live" => %{
      "save" => "POST /v1/ring-groups",
      "delete" => "DELETE /v1/ring-groups/:id"
    },
    "tenant/prompts_live" => %{
      "upload" => "POST /v1/prompts",
      "hold" => "PUT /v1/prompts/hold-music",
      "delete" => "DELETE /v1/prompts/:id"
    },
    "platform/emails_live" => %{
      "save" => "PUT /v1/email-templates/:kind/:locale",
      "reset" => "DELETE /v1/email-templates/:kind/:locale"
    },
    "platform/limits_live" => %{"save" => "PATCH /v1/platform-limits"},
    "platform/settings_forms" => %{
      "save_email" => "PATCH /v1/platform-settings",
      "save_captcha" => "PATCH /v1/platform-settings",
      "reset_email" => "PATCH /v1/platform-settings",
      "reset_captcha" => "PATCH /v1/platform-settings",
      "test_email" => "POST /v1/platform-settings/test-email",
      "save_push" => "PATCH /v1/platform-settings",
      "save_defaults" => "PATCH /v1/platform-settings",
      "save_update" => "PATCH /v1/platform-settings",
      "save_recording" => "PATCH /v1/platform-settings",
      "save_syslog" => "PATCH /v1/platform-settings",
      "test_syslog" => "POST /v1/platform-settings/test-syslog"
    },
    "account/api_keys_live" => %{
      "revoke" => "DELETE /v1/api-keys/:id"
    },
    "platform/admins_live" => %{
      "setup_link" => "POST /v1/platform-admins/:id/setup-link",
      "sign_out" => "POST /v1/platform-admins/:id/sign-out"
    },
    "platform/audit_live" => %{"filter" => "GET /v1/audit"},
    "account/alert_live" => %{
      "acknowledge" => "POST /v1/alerts/:id/acknowledge",
      "resolve" => "POST /v1/alerts/:id/resolve"
    },
    "account/notifications_live" => %{"acknowledge" => "POST /v1/alerts/:id/acknowledge"},
    "account/alerts_live" => %{
      "acknowledge" => "POST /v1/alerts/:id/acknowledge",
      "resolve" => "POST /v1/alerts/:id/resolve",
      "resend" => "POST /v1/notifications/:id/resend",
      "test" => "POST /v1/alerts/test",
      "add_channel" => "POST /v1/alert-channels",
      "toggle_channel" => "PATCH /v1/alert-channels/:id",
      "delete_channel" => "DELETE /v1/alert-channels/:id",
      "mandatory" => "PUT /v1/alert-rules"
    },
    "platform/dids_live" => %{
      "save" => "POST /v1/numbers",
      "assign" => "PATCH /v1/numbers/:id",
      "delete" => "DELETE /v1/numbers/:id"
    },
    "platform/firewall_live" => %{
      "save" => "POST /v1/firewall",
      "delete" => "DELETE /v1/firewall/:id"
    },
    "platform/fraud_live" => %{
      "save" => "PATCH /v1/fraud",
      "lift" => "DELETE /v1/fraud/blocks/:id"
    },
    "platform/welcome_live" => %{"save_rule" => "PUT /v1/number-format"},
    "platform/numbering_live" => %{
      "save_rule" => "PUT /v1/number-format",
      "save_kind" => ["POST /v1/destination-classes", "PATCH /v1/destination-classes/:id"],
      "delete_kind" => "DELETE /v1/destination-classes/:id",
      "add_class" => "POST /v1/number-classes",
      "delete_class" => "DELETE /v1/number-classes/:id",
      "save_special" => "PUT /v1/special-numbers",
      "delete_special" => "DELETE /v1/special-numbers/:id",
      "add_emergency" => "POST /v1/emergency-routes",
      "delete_emergency" => "DELETE /v1/emergency-routes/:id"
    },
    "platform/billing_live" => %{
      "save_currency" => "PATCH /v1/platform-settings",
      "save_prices" => "PUT /v1/billing/prices/:plan_id",
      "remove_prices" => "DELETE /v1/billing/prices/:plan_id",
      "drop_days" => "DELETE /v1/billing/removed-cells/:id",
      "save_discount" => [
        "PUT /v1/billing/discounts/tenants/:id",
        "PUT /v1/billing/discounts/resellers/:id"
      ]
    },
    "account/statements_live" => %{
      "draft" => "POST /v1/billing/statements/draft",
      "approve" => "POST /v1/billing/statements/:id/approve"
    },
    "platform/plans_live" => %{"save" => ["POST /v1/plans", "PATCH /v1/plans/:id"]},
    "platform/resellers_live" => %{
      "save" => ["POST /v1/resellers", "PATCH /v1/resellers/:id"],
      "delete" => "DELETE /v1/resellers/:id",
      "suspend" => "POST /v1/resellers/:id/suspend",
      "resume" => "POST /v1/resellers/:id/resume",
      "save_cells" => "PUT /v1/resellers/:id/cells",
      "invite_admin" => "POST /v1/resellers/:id/admins",
      "remove_admin" => "DELETE /v1/resellers/:id/admins/:admin_id"
    },
    "platform/protection_live" => %{
      "save" => "PATCH /v1/protection",
      "save_fax" => "PATCH /v1/fax-mail",
      "lift" => "DELETE /v1/protection/bans/:key"
    },
    "reseller/numbers_live" => %{"assign" => "PATCH /v1/numbers/:id"},
    "reseller/tenant_live" => %{
      "save" => "PATCH /v1/tenants/:id",
      "suspend" => "POST /v1/tenants/:id/suspend",
      "resume" => "POST /v1/tenants/:id/resume",
      "delete" => "DELETE /v1/tenants/:id"
    },
    "reseller/admins_live" => %{
      "invite_admin" => "POST /v1/resellers/:id/admins",
      "remove_admin" => "DELETE /v1/resellers/:id/admins/:admin_id"
    },
    "reseller/welcome_live" => %{
      "save" => "PATCH /v1/resellers/:id/brand",
      "use_platform" => ["PATCH /v1/resellers/:id/brand", "DELETE /v1/resellers/:id/logos/:theme"],
      "upload_logo" => "PUT /v1/resellers/:id/logos/:theme"
    },
    "platform/tenant_live" => %{
      "save" => "PATCH /v1/tenants/:id",
      "suspend" => "POST /v1/tenants/:id/suspend",
      "resume" => "POST /v1/tenants/:id/resume",
      "setup_link" => "POST /v1/tenants/:tenant_id/users/:id/setup-link",
      "sign_out" => "POST /v1/tenants/:tenant_id/users/:id/sign-out",
      "delete" => "DELETE /v1/tenants/:id"
    },
    "platform/tenants_live" => %{"save" => "POST /v1/tenants"},
    "platform/trunks_live" => %{
      "save" => ["POST /v1/trunks", "PATCH /v1/trunks/:id"],
      "delete" => "DELETE /v1/trunks/:id"
    },
    "tenant/calls_live" => %{"search" => "GET /v1/calls"},
    "tenant/extension_live" => %{
      "save" => "PATCH /v1/extensions/:id",
      "delete" => "DELETE /v1/extensions/:id"
    },
    "tenant/extension_devices" => %{
      "add_device" => "POST /v1/extensions/:extension_id/devices",
      "reset_device" => "POST /v1/devices/:id/reset-password",
      "provision_now" => "POST /v1/devices/:id/provision",
      "save_keys" => "PUT /v1/devices/:id/keys",
      "save_push" => "PUT /v1/devices/:id/push",
      "set_kind" => "PATCH /v1/devices/:id",
      "set_location" => "PATCH /v1/devices/:id",
      "remove_push" => "DELETE /v1/devices/:id/push",
      "delete_device" => "DELETE /v1/devices/:id"
    },
    "tenant/extensions_live" => %{"save" => "POST /v1/extensions"},
    "tenant/mailbox_live" => %{
      "save" => "PUT /v1/extensions/:extension_id/mailbox",
      "upload_greeting" => "PUT /v1/extensions/:extension_id/greetings/:kind",
      "delete_greeting" => "DELETE /v1/extensions/:extension_id/greetings/:kind"
    },
    "tenant/my_extension_live" => %{
      "save" => "PATCH /v1/extensions/:id",
      "heard" => "POST /v1/voicemails/:id/save",
      "delete_voicemail" => "DELETE /v1/voicemails/:id",
      "call" => "POST /v1/calls",
      "set_location" => "PATCH /v1/devices/:id"
    },
    "tenant/number_format_live" => %{
      "save" => "PUT /v1/number-format",
      "reset" => "DELETE /v1/number-format"
    },
    "tenant/numbers_live" => %{"save" => "PUT /v1/numbers/:id/destination"},
    "tenant/office_ips_live" => %{
      "save" => "POST /v1/office-ips",
      "delete" => "DELETE /v1/office-ips/:id"
    },
    "tenant/routes_live" => %{
      "save" => ["POST /v1/routes", "PATCH /v1/routes/:id"],
      "delete" => "DELETE /v1/routes/:id"
    },
    "tenant/users_live" => %{
      "invite" => "POST /v1/users",
      "set_extension" => "PATCH /v1/users/:id",
      "set_role" => "PATCH /v1/users/:id",
      "set_active" => "PATCH /v1/users/:id",
      "setup_link" => "POST /v1/users/:id/setup-link",
      "sign_out" => "POST /v1/users/:id/sign-out",
      "delete" => "DELETE /v1/users/:id"
    },
    "tenant/webhooks_live" => %{"save" => "POST /v1/webhooks"},
    "tenant/webhook_live" => %{
      "save" => "PATCH /v1/webhooks/:id",
      "toggle" => "PATCH /v1/webhooks/:id",
      "rotate" => "POST /v1/webhooks/:id/rotate-secret",
      "delete" => "DELETE /v1/webhooks/:id",
      "resend" => "POST /v1/webhook-deliveries/:id/resend"
    },
    "tenant/voicemail_live" => %{
      "save" => "POST /v1/voicemails/:id/save",
      "delete" => "DELETE /v1/voicemails/:id"
    }
  }

  # The portal's own downloads have API equivalents too.
  @downloads [
    "GET /v1/calls/export",
    "POST /v1/voicemails/:id/audio-link",
    "GET /v1/calls/:id/trace",
    "GET /v1/faxes/:id/document",
    # The phonebook's CSV: the same contacts.
    "GET /v1/contacts"
  ]

  defp routes do
    for r <- Phoenix.Router.routes(QPBX.Web.Router),
        into: MapSet.new(),
        do: "#{r.verb |> to_string() |> String.upcase()} #{r.path}"
  end

  test "every portal action has an API route" do
    root = Path.expand("../../../../lib/qpbx/web/live", __DIR__)
    routes = routes()

    actions =
      for file <- Path.wildcard(Path.join(root, "*/*.ex")),
          page = file |> Path.relative_to(root) |> Path.rootname(),
          [_, event] <- Regex.scan(~r/handle_event\("([a-z_]+)"/, File.read!(file)),
          event not in @ui_only,
          event not in Map.get(@personal, page, []),
          route <- List.wrap(get_in(@parity, [page, event]) || "unmapped"),
          uniq: true,
          do: {"#{page} #{event}", route}

    assert length(actions) > 50
    assert for({action, route} <- actions, route not in routes, do: "#{action}: #{route}") == []
  end

  test "the portal's downloads have API routes" do
    assert Enum.reject(@downloads, &(&1 in routes())) == []
  end
end
