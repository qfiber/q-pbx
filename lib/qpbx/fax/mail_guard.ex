defmodule QPBX.Fax.MailGuard do
  @moduledoc """
  Keeps faxes by email from being abused (`QPBX.Fax.ByMail` asks and tells):

  - our own email about a refused message goes to one sender at most `replies_per_day` times in a
    day. Past it, and to anyone whose address nothing proves, only the sending server is told;
  - an address whose messages were refused `refusals_per_hour` times in an hour is blocked in the
    firewall, on the mail port only, for `block_minutes`. Never one that brought a fax in the last
    day (mail services carry many senders), nor one on the firewall's allow list. A mail server
    that is blocked keeps its mail and tries again, so a wrong block delays a fax, not more.

  What happened is in the database for two days: every app server counts the same.
  shortcut: an IPv6 sender is one address, not its /64, group them when one is seen changing it.
  """
  import Ecto.Query
  alias QPBX.Core.Formats
  alias QPBX.Repo

  @actor {:system, "fax by email"}

  defmodule Settings do
    @moduledoc "The limits (one row, the platform's)."
    use Ecto.Schema

    @primary_key {:id, :boolean, autogenerate: false}
    schema "fax_mail_settings" do
      field :replies_per_day, :integer
      field :refusals_per_hour, :integer
      field :block_minutes, :integer
      field :message_mb, :integer
      timestamps(type: :utc_datetime)
    end

    # 0: no replies; no blocks.
    @ranges [
      replies_per_day: {0, 100},
      refusals_per_hour: {0, 1000},
      block_minutes: {5, 43_200},
      # Postfix takes what the most becomes in an email (roles/fax_mail).
      message_mb: {1, 25}
    ]

    @doc "The least and most a setting may be."
    def range(field), do: Keyword.fetch!(@ranges, field)

    def changeset(settings, attrs) do
      fields = Keyword.keys(@ranges)

      settings
      |> Ecto.Changeset.cast(attrs, fields)
      |> Ecto.Changeset.validate_required(fields)
      |> Formats.validate_ranges(@ranges)
    end
  end

  defmodule Entry do
    @moduledoc "One message: the address that brought it and what was done (`taken`, `refused`, `own_error`)."
    use Ecto.Schema

    @primary_key {:id, :binary_id, autogenerate: true}
    schema "fax_mail_log" do
      field :ip, :string
      field :outcome, :string
      field :replied_to, :string
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  def settings, do: Repo.get!(Settings, true)
  def change_settings(settings, attrs \\ %{}), do: Settings.changeset(settings, attrs)

  def update_settings(attrs, actor) do
    cs = Settings.changeset(settings(), attrs)

    Repo.transaction(fn ->
      with {:ok, s} <- Repo.update(cs),
           {:ok, _} <- QPBX.Core.audit(actor, "fax_mail_settings.update", nil, cs.changes) do
        s
      else
        {:error, e} -> Repo.rollback(e)
      end
    end)
  end

  @doc "Whether `to` (an address, or \"@domain\" for a domain's together) may get one more reply today."
  def reply?(to) do
    sent =
      Repo.aggregate(
        from(e in Entry, where: e.replied_to == ^to and e.inserted_at > ^ago(86_400)),
        :count
      )

    sent < settings().replies_per_day
  end

  @doc "The largest message, in bytes: the documents as they grow in an email (base64)."
  def max_message, do: settings().message_mb * 1_400_000

  @doc "A message from `ip` became faxes."
  def taken(ip), do: note(ip, "taken")

  @doc "An allowed sender's message could not be faxed: their mistake, no abuse."
  def own_error(ip, replied_to), do: note(ip, "own_error", replied_to)

  @doc "A message, or an address it was for, was refused. Too many in an hour: the firewall."
  def refused(ip, replied_to \\ nil) do
    note(ip, "refused", replied_to)
    s = settings()

    n =
      Repo.aggregate(
        from(e in Entry,
          where: e.ip == ^ip and e.outcome == "refused" and e.inserted_at > ^ago(3600)
        ),
        :count
      )

    if s.refusals_per_hour > 0 and n >= s.refusals_per_hour and not brought_faxes?(ip) do
      reason = "faxes by email: #{n} messages refused in an hour"
      QPBX.Firewall.block(ip, "mail", reason, s.block_minutes * 60, @actor)
    end

    :ok
  end

  def prune, do: Repo.delete_all(from e in Entry, where: e.inserted_at < ^ago(2 * 86_400))

  defp brought_faxes?(ip),
    do:
      Repo.exists?(
        from e in Entry,
          where: e.ip == ^ip and e.outcome == "taken" and e.inserted_at > ^ago(86_400)
      )

  defp note(ip, outcome, replied_to \\ nil) do
    Repo.insert!(%Entry{ip: ip, outcome: outcome, replied_to: replied_to})
    :ok
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)
end
