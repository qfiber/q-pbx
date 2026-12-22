# Ecto.Multi and Gettext's generated plural code hold MapSets, which OTP 28's Dialyzer reports
# as opaque mismatches (a known false positive). Ignore only that warning class, only in these files.
[
  {"lib/qpbx/core/accounts.ex", :call_without_opaque},
  {"lib/qpbx/core/core.ex", :call_without_opaque},
  {"lib/qpbx/core/own_account.ex", :call_without_opaque},
  {"lib/qpbx/core/passkeys.ex", :call_without_opaque},
  {"lib/qpbx/core/resellers.ex", :call_without_opaque},
  {"lib/qpbx/core/reseller_brands.ex", :call_without_opaque},
  {"lib/qpbx/core/suspension.ex", :call_without_opaque},
  {"lib/qpbx/web/gettext.ex", :call_without_opaque},
  {"lib/qpbx/integrations/webhooks.ex", :call_without_opaque}
]
