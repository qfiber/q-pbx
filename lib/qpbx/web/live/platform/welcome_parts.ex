defmodule QPBX.Web.Platform.WelcomeParts do
  @moduledoc "The welcome page's own parts (`QPBX.Web.Platform.WelcomeLive`): the steps, the terms, backups and security."
  use QPBX.Web, :html

  attr :steps, :list, required: true
  attr :step, :string, required: true
  attr :accepted, :boolean, required: true

  def steps(assigns) do
    ~H"""
    <ol id="welcome-steps" class="flex flex-wrap gap-2 text-sm">
      <li :for={{s, i} <- Enum.with_index(@steps, 1)}>
        <.link
          :if={@accepted}
          patch={~p"/platform/welcome?step=#{s}"}
          class={["badge badge-lg", if(s == @step, do: "badge-primary", else: "badge-ghost")]}
        >
          {i}. {step_name(s)}
        </.link>
        <span
          :if={!@accepted}
          class={[
            "badge badge-lg",
            if(s == @step, do: "badge-primary", else: "badge-ghost opacity-60")
          ]}
        >
          {i}. {step_name(s)}
        </span>
      </li>
    </ol>
    """
  end

  defp step_name("terms"), do: gettext("Terms")
  defp step_name("region"), do: gettext("Region and language")
  defp step_name("email"), do: gettext("Email")
  defp step_name("emergency"), do: gettext("Emergency calls")
  defp step_name("backups"), do: gettext("Backups")
  defp step_name("updates"), do: gettext("Updates")
  defp step_name("security"), do: gettext("Security")

  attr :accepted, :boolean, required: true

  def terms(assigns) do
    ~H"""
    <.section
      title={gettext("License and terms of use")}
      icon="hero-scale"
      hint={gettext("Every platform admin accepts these once, and again when they change.")}
    >
      <div id="terms-text" class="prose prose-sm max-w-none space-y-3">
        <p>
          {gettext(
            "Q-PBX is free software under the GNU Affero General Public License, version 3 (AGPL-3.0). You may use, study, change and share it. If you change it and let others use it over a network, you must offer them your changed source code under the same license."
          )}
          <a
            href="https://www.gnu.org/licenses/agpl-3.0.html"
            target="_blank"
            rel="noopener noreferrer"
            class="link"
          >
            {gettext("Read the license")}
          </a>
        </p>
        <h3 class="font-semibold pt-2">{gettext("Provided as is")}</h3>
        <p>
          {gettext(
            "The software is provided as is, without any warranty, to the extent the law allows. Its authors and contributors are not responsible for any loss or damage from using it or being unable to use it: lost or failed calls and faxes, emergency calls that do not connect, lost data or recordings, charges from carriers, fraud by others, or downtime."
          )}
        </p>
        <h3 class="font-semibold pt-2">{gettext("Fair use")}</h3>
        <p>
          {gettext(
            "Do no harm with it. Do not use Q-PBX for fraud, unsolicited or abusive calls and faxes, caller ID spoofing to deceive, recording or listening to calls without the consent the law requires, or anything else unlawful."
          )}
        </p>
        <h3 class="font-semibold pt-2">{gettext("Your responsibility")}</h3>
        <p>
          {gettext(
            "You run this server and are responsible for it: following the laws that apply to you and your customers (telecommunications, emergency calls, call recording, privacy and data protection), keeping it secure and up to date, and keeping backups. Emergency calls depend on your carriers, network and settings: test them, and tell your users where they may not work."
          )}
        </p>
      </div>

      <p :if={@accepted} id="terms-accepted" class="mt-4 text-sm text-success">
        <.icon name="hero-check-circle" class="size-4" /> {gettext("You accepted these terms.")}
      </p>

      <form :if={!@accepted} id="terms-form" phx-submit="accept" class="mt-4 space-y-3">
        <label class="flex items-start gap-2">
          <input type="checkbox" name="agree" value="true" class="checkbox checkbox-sm mt-0.5" />
          <span>{gettext("I have read and accept the license and these terms of use.")}</span>
        </label>
        <.button variant="primary" id="accept-terms">{gettext("Accept and continue")}</.button>
      </form>
    </.section>
    """
  end

  attr :account, :any, required: true

  def backups(assigns) do
    ~H"""
    <.section
      title={gettext("Backups")}
      icon="hero-circle-stack"
      hint={gettext("Nightly encrypted backups of the database and files, off this server.")}
    >
      <.live_component module={QPBX.Web.Platform.BackupSetup} id="backup-setup" account={@account} />
    </.section>
    """
  end

  def security(assigns) do
    ~H"""
    <.section
      title={gettext("Keep the platform reachable and safe")}
      icon="hero-shield-check"
      hint={gettext("Optional, and worth doing now.")}
    >
      <ul class="space-y-2">
        <li>
          <.link navigate={~p"/platform/admins"} id="welcome-admins" class="link">
            {gettext("Add a second platform admin")}
          </.link>
          <span class="text-sm text-muted">
            {gettext("so a lost phone or password does not lock everyone out.")}
          </span>
        </li>
        <li>
          <.link navigate={~p"/platform/firewall"} id="welcome-firewall" class="link">
            {gettext("Allow the admin pages from your offices only")}
          </.link>
          <span class="text-sm text-muted">
            {gettext("(firewall entries with the admin pages scope).")}
          </span>
        </li>
      </ul>
    </.section>
    """
  end
end
