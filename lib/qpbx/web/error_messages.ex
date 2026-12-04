defmodule QPBX.Web.ErrorMessages do
  @moduledoc """
  Validation messages written in other areas (for example `QPBX.Core` changesets). Listed here
  only so `mix gettext.extract` picks them up for translation; `translate_error/1` looks them
  up in the "errors" domain at runtime. `QPBX.Web.ErrorMessagesTest` fails when a message in the
  code is missing here. Messages that vary are written with bindings (`%{max}`), never built
  with string interpolation, so they can be translated.
  """
  use Gettext, backend: QPBX.Web.Gettext

  def messages do
    [
      dgettext_noop("errors", "is used by the platform; choose another"),
      dgettext_noop("errors", "unknown feature %{name}"),
      dgettext_noop("errors", "IPv6 and IPv4 addresses (or host names) cannot share a trunk"),
      dgettext_noop("errors", "%{name} must be true or false"),
      dgettext_noop("errors", "unknown limit %{name}"),
      dgettext_noop("errors", "%{name} must be a non-negative integer or null"),
      dgettext_noop("errors", "a host name or an address"),
      dgettext_noop("errors", "digits, X for any digit, * and #; 2 to 20 each"),
      dgettext_noop("errors", "1 to %{number} days"),
      dgettext_noop("errors", "1 to 3 digits, e.g. 972"),
      dgettext_noop("errors", "12 hex digits"),
      dgettext_noop("errors", "2 to 6 digits"),
      dgettext_noop("errors", "4 to 10 digits"),
      dgettext_noop("errors", "already used on this extension (or its login is taken)"),
      dgettext_noop("errors", "an address is already used by another IP trunk"),
      dgettext_noop("errors", "an extension or an E.164 number"),
      dgettext_noop("errors", "can't be blank"),
      dgettext_noop("errors", "cannot be the extension itself"),
      dgettext_noop("errors", "cannot go beyond the scopes of the key making it"),
      dgettext_noop("errors", "choose the fax box its faxes go to"),
      dgettext_noop("errors", "choose where the calls go"),
      dgettext_noop("errors", "must be an https address without a query or a login"),
      dgettext_noop("errors", "there is already a rule for these callers here"),
      dgettext_noop("errors", "is not one of this organization's fax boxes"),
      dgettext_noop("errors", "cannot change after the organization is created"),
      dgettext_noop("errors", "choose one recording"),
      dgettext_noop("errors", "choose who it is for"),
      dgettext_noop("errors", "clashes with %{code}"),
      dgettext_noop("errors", "digits without the national prefix, e.g. 2"),
      dgettext_noop("errors", "digits, optionally after +"),
      dgettext_noop("errors", "does not match"),
      dgettext_noop("errors", "each key can be used once"),
      dgettext_noop("errors", "enter a pattern"),
      dgettext_noop("errors", "has a host name that does not resolve"),
      dgettext_noop("errors", "has a user that is not this organization's"),
      dgettext_noop("errors", "has an extension that is not this organization's"),
      dgettext_noop("errors", "must be valid email addresses"),
      dgettext_noop("errors", "has an unknown category or channel"),
      dgettext_noop("errors", "is already in use"),
      dgettext_noop("errors", "is not a known time zone"),
      dgettext_noop("errors", "is not a valid IP address or prefix"),
      dgettext_noop("errors", "is not a valid URL"),
      dgettext_noop("errors", "is not correct"),
      dgettext_noop("errors", "is not this organization's"),
      dgettext_noop("errors", "is one of the slots"),
      dgettext_noop("errors", "is too wide for an organization entry (at most /%{min})"),
      dgettext_noop("errors", "letters, digits, dot, dash or underscore"),
      dgettext_noop("errors", "lowercase letters and digits, up to 16"),
      dgettext_noop("errors", "must be * or # then digits or *, 2 to 6 characters"),
      dgettext_noop(
        "errors",
        "lowercase letters, digits and dashes, not starting or ending with a dash"
      ),
      dgettext_noop("errors", "must be 2 to 6 digits, not starting with 0"),
      dgettext_noop("errors", "must be E.164, e.g. +97221234567"),
      dgettext_noop("errors", "must be HH:MM"),
      dgettext_noop("errors", "must be a main number"),
      dgettext_noop("errors", "must be a platform trunk"),
      dgettext_noop("errors", "must be a valid email"),
      dgettext_noop("errors", "must be empty for platform entries"),
      dgettext_noop("errors", "must be in the future"),
      dgettext_noop("errors", "must be on or after the first day"),
      dgettext_noop("errors", "must be one line"),
      dgettext_noop("errors", "must be percentages from 1 to 100"),
      dgettext_noop("errors", "must contain %{names}"),
      dgettext_noop("errors", "must start with https://"),
      dgettext_noop("errors", "pick at least one category"),
      dgettext_noop("errors", "pick at least one day"),
      dgettext_noop("errors", "pick at least one event"),
      dgettext_noop("errors", "pick at least one scope"),
      dgettext_noop("errors", "pick at least one trunk"),
      dgettext_noop("errors", "points to an internal address"),
      dgettext_noop("errors", "set a PIN"),
      dgettext_noop(
        "errors",
        "start with %{national} for numbers at home, %{international} for numbers abroad, or +"
      ),
      dgettext_noop("errors", "organization entries are for SIP only"),
      dgettext_noop("errors", "sign-in limit entries are allow only"),
      dgettext_noop("errors", "organizations can only add allow entries"),
      dgettext_noop("errors", "the plan allows %{max} IVRs"),
      dgettext_noop("errors", "the plan allows %{max} extensions"),
      dgettext_noop("errors", "there is already a rule for this pattern here"),
      dgettext_noop("errors", "unknown placeholder: %{names}"),
      dgettext_noop("errors", "unknown trunk"),
      dgettext_noop("errors", "use digits, X, N, Z, [2-9] and a dot at the end only"),
      dgettext_noop("errors", "used by an emergency route"),
      dgettext_noop("errors", "used by an outbound route"),
      dgettext_noop("errors", "uses numbers already taken: %{numbers}")
    ]
  end
end
