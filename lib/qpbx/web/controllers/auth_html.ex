defmodule QPBX.Web.AuthHTML do
  @moduledoc "Login, 2FA and account setup pages."
  use QPBX.Web, :html

  def login(assigns) do
    ~H"""
    <Layouts.auth
      flash={@flash}
      brand={@brand}
      locale={@locale}
      platform?={@platform?}
      login={@action}
    >
      <div class="space-y-1">
        <p class="text-sm font-semibold uppercase tracking-wider text-secondary">
          {if @platform?, do: gettext("Platform admin"), else: gettext("Welcome back")}
        </p>
        <h1 class="text-2xl font-semibold">
          {if @platform?, do: gettext("Platform admin login"), else: gettext("Log in")}
        </h1>
        <p class="text-sm text-muted">{gettext("Sign in with your email and password.")}</p>
      </div>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <div :if={@sso} class="space-y-3">
        <.link href={~p"/sso/#{@sso}"} id="sso-login" class="btn btn-primary w-full">
          <.icon name="hero-finger-print" class="size-5" />
          {gettext("Sign in with your organization's account")}
        </.link>
        <div class="divider text-xs text-muted">{gettext("or")}</div>
      </div>
      <.form for={@form} action={@action} id="login-form" class="space-y-1">
        <.input
          field={@form[:email]}
          type="email"
          label={gettext("Email")}
          autocomplete="username"
          dir="ltr"
          required
        />
        <.input
          field={@form[:password]}
          type="password"
          label={gettext("Password")}
          autocomplete="current-password"
          required
        />
        <QPBX.Web.Captcha.widget form="login-form" challenge={@captcha_challenge} />
        <.button variant="primary" class="w-full mt-3">
          {gettext("Log in")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.button>
      </.form>
      <p class="text-xs text-muted">
        {gettext("Forgot your password? Ask your administrator for a new setup link.")}
      </p>
      <p :if={@some_in_cells?} id="in-its-cell" class="text-xs text-muted">
        {gettext("Admins of a reseller that is kept in one cell sign in at that cell's own address.")}
      </p>
      <p :if={@directory && @reseller?} id="moved" class="text-xs text-muted">
        {gettext(
          "Once your account on the directory has a password and a second factor, you sign in there only."
        )}
      </p>
      <.link :if={@directory} href={@directory} id="on-directory" class="link text-sm">
        {if @shared_email?,
          do: gettext("Use another email"),
          else: gettext("Sign in on the directory")}
      </.link>
    </Layouts.auth>
    """
  end

  @doc "On the directory of several cells: the email, which finds the cell to sign in at."
  def find_cell(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale} login={@action}>
      <.header>
        {gettext("Log in")}
        <:subtitle>{gettext("Enter your email. The password comes on the next page.")}</:subtitle>
      </.header>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <.form for={@form} action={@action} id="find-cell-form" class="space-y-1">
        <.input
          field={@form[:email]}
          type="email"
          label={gettext("Email")}
          autocomplete="username"
          dir="ltr"
          maxlength="255"
          required
        />
        <QPBX.Web.Captcha.widget form="find-cell-form" challenge={@captcha_challenge} />
        <.button variant="primary" class="w-full mt-3">
          {gettext("Continue")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.button>
      </.form>
      <.link
        :if={@platform_login?}
        href={~p"/platform/login"}
        id="platform-login"
        class="link text-xs text-muted"
      >
        {gettext("Platform admin")}
      </.link>
    </Layouts.auth>
    """
  end

  @doc "On to a cell's own address, by itself (`data-continue` in app.js) or with a click; `intro` says what for."
  def to_cell(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale} login={@action}>
      <.header>
        {@page_title}
        <:subtitle>
          {@intro}
          <span dir="ltr" class="font-semibold break-all">{@host}</span>
        </:subtitle>
      </.header>
      <.link href={@url} id="to-cell" data-continue class="btn btn-primary w-full">
        {gettext("Continue")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
      </.link>
    </Layouts.auth>
    """
  end

  @doc "In a cell, for someone the directory sent with a pass (app.js takes it from the address into the form)."
  def enter(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>
        {gettext("Open cell")}
        <:subtitle :if={!@error}>
          {gettext("Continue only if you have just opened this cell on the directory yourself.")}
        </:subtitle>
      </.header>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <.form :if={!@error} for={%{}} action={~p"/enter"} id="enter-form">
        <input type="hidden" name="token" value="" autocomplete="off" />
        <.button variant="primary" class="w-full">
          {gettext("Continue")} <.icon name="hero-arrow-right" class="size-4 rtl:rotate-180" />
        </.button>
      </.form>
    </Layouts.auth>
    """
  end

  def totp(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>
        {gettext("Two-factor authentication")}
        <:subtitle>
          {if @passkey,
            do: gettext("Use your passkey or security key, or enter a code."),
            else: gettext("Enter the 6-digit code from your authenticator app.")}
        </:subtitle>
      </.header>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <.passkey_form
        :if={@passkey}
        mode="get"
        options={@passkey}
        action={~p"/2fa/passkey"}
        label={gettext("Use a passkey")}
      />
      <p :if={@passkey_at} class="text-sm" id="passkey-elsewhere">
        {gettext("Your passkey works on your default address:")}
        <a href={"https://#{@passkey_at}"} class="link" dir="ltr">{@passkey_at}</a>
      </p>
      <.form for={@form} action={~p"/2fa"} id="totp-form">
        <.input
          field={@form[:code]}
          label={gettext("Code")}
          autocomplete="one-time-code"
          autocapitalize="off"
          spellcheck="false"
          dir="ltr"
          required
        />
        <.button variant="primary" class="w-full">{gettext("Verify")}</.button>
      </.form>
      <p class="text-sm text-muted">
        {gettext("Lost your phone? Enter one of your recovery codes instead.")}
      </p>
    </Layouts.auth>
    """
  end

  # sobelow_skip ["XSS.Raw"]
  # @qr_svg is generated by EQRCode on the server: only rectangles, no text from the user.
  def totp_setup(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>
        {gettext("Set up two-factor authentication")}
        <:subtitle>
          {gettext("Scan this code with an authenticator app, then enter the 6-digit code it shows.")}
        </:subtitle>
      </.header>
      <div class="flex flex-col items-center gap-2">
        <div class="bg-white p-2 rounded" aria-hidden="true">{Phoenix.HTML.raw(@qr_svg)}</div>
        <p class="text-sm">
          {gettext("Or enter this key by hand:")}
          <code class="font-mono" dir="ltr" id="totp-secret">{@secret}</code>
        </p>
      </div>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <.form for={@form} action={~p"/2fa/setup"} id="totp-setup-form">
        <.input
          field={@form[:code]}
          label={gettext("Code")}
          inputmode="numeric"
          autocomplete="one-time-code"
          required
        />
        <.button variant="primary" class="w-full">{gettext("Turn on 2FA")}</.button>
      </.form>
      <div :if={@passkey} class="divider text-xs text-muted">{gettext("or")}</div>
      <p :if={@passkey} class="text-sm text-muted">
        {gettext("Use a passkey instead: your phone, computer or a security key.")}
      </p>
      <.passkey_form
        :if={@passkey}
        mode="create"
        options={@passkey}
        action={~p"/2fa/setup/passkey"}
        label={gettext("Set up a passkey")}
      />
    </Layouts.auth>
    """
  end

  attr :mode, :string, required: true, doc: "create (set one up) or get (sign in)"
  attr :options, :map, required: true
  attr :action, :string, required: true
  attr :label, :string, required: true

  # The browser asks the authenticator (`data-passkey` in app.js), fills the hidden fields and
  # sends the form.
  defp passkey_form(assigns) do
    assigns =
      assign(assigns,
        fields:
          if(assigns.mode == "create",
            do: ~w(attestation client_data),
            else: ~w(credential_id authenticator_data signature client_data)
          )
      )

    ~H"""
    <.form for={%{}} as={:passkey} action={@action} id={"passkey-#{@mode}-form"}>
      <input :for={f <- @fields} type="hidden" name={"passkey[#{f}]"} value="" />
      <p hidden data-passkey-error class="text-sm text-error mb-2">
        {gettext("The passkey did not answer. Try again, or use another key.")}
      </p>
      <.button
        type="button"
        class="w-full"
        id={"passkey-#{@mode}"}
        data-passkey={@mode}
        data-passkey-options={Jason.encode!(@options)}
      >
        <.icon name="hero-finger-print" class="size-4" /> {@label}
      </.button>
    </.form>
    """
  end

  @doc "Right after 2FA was set up: the recovery codes, shown once."
  def recovery(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>
        {gettext("Save your recovery codes")}
        <:subtitle>
          {gettext(
            "If you lose your phone, each code signs you in once instead of the 6-digit code. They are shown only now."
          )}
        </:subtitle>
      </.header>
      <.recovery_codes codes={@codes} />
      <.form for={%{}} as={:recovery} action={~p"/2fa/recovery"} id="recovery-form" class="space-y-4">
        <label class="label cursor-pointer gap-2 whitespace-normal">
          <input
            type="checkbox"
            name="recovery[saved]"
            value="true"
            required
            class="checkbox checkbox-sm"
          />
          {gettext("I have saved these codes somewhere safe.")}
        </label>
        <.button variant="primary" class="w-full">{gettext("Continue")}</.button>
      </.form>
    </Layouts.auth>
    """
  end

  def setup(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>
        {gettext("Set up your account")}
        <:subtitle><span dir="ltr">{@email}</span></:subtitle>
      </.header>
      <p :if={@error} class="alert alert-error" role="alert">{@error}</p>
      <.form for={@form} action={@action} method="put" id="setup-form">
        <.input
          field={@form[:password]}
          type="password"
          label={gettext("New password (at least 12 characters)")}
          autocomplete="new-password"
          required
        />
        <.input
          field={@form[:password_confirmation]}
          type="password"
          label={gettext("Repeat the password")}
          autocomplete="new-password"
          required
        />
        <QPBX.Web.Captcha.widget form="setup-form" challenge={@captcha_challenge} />
        <.button variant="primary" class="w-full">{gettext("Save password")}</.button>
      </.form>
    </Layouts.auth>
    """
  end

  def blocked(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} brand={@brand} locale={@locale}>
      <.header>{gettext("Too many attempts")}</.header>
      <p class="alert alert-error" role="alert" id="blocked">
        {gettext("Too many failed attempts from your network. Try again after %{time}.",
          time: local_time(@until, nil, :datetime)
        )}
      </p>
    </Layouts.auth>
    """
  end
end
