defmodule QPBX.Web.Account.StatementParts do
  @moduledoc """
  Whose statements a month is on, where an installation is a directory or a cell of one (`docs/BILLING.md`, Over several
  cells), for `StatementsLive`.
  """
  use QPBX.Web, :html
  alias QPBX.{Billing, Directory}

  @doc "What the page needs of a month (nil: a reseller's, of all): the cells it waits for, those that bill it or some companies themselves, months of any year an admin has to decide about, whose it is, and whether any of it is worked out here."
  def of_month(nil),
    do: %{
      held: [],
      elsewhere: [],
      own: [],
      claims: [],
      whose: nil,
      here?: false,
      since: Billing.directory_since()
    }

  def of_month(month) do
    cells = Billing.month_cells(month)
    whose = Billing.whose_month(month)

    %{
      held: Enum.filter(cells, &Billing.cell_missing?/1),
      elsewhere: Enum.filter(cells, & &1.elsewhere),
      own: Enum.filter(cells, &(&1.own > 0 and not &1.elsewhere)),
      claims: Billing.claimed_months(),
      whose: whose,
      here?: whose != :directory or Billing.billed_here?(month),
      since: Billing.directory_since()
    }
  end

  @doc "What an admin confirms before a month is worked out all the same; nil: nothing."
  def confirm(%{held: [_ | _]}),
    do:
      gettext(
        "Work it out without what is missing? A statement you then approve never changes: what a cell gives later for a reseller's approved month is on a further statement."
      )

  def confirm(%{whose: :left}),
    do:
      gettext(
        "This month belonged to the directory. Work it out here only if it was not billed there."
      )

  def confirm(_), do: nil

  attr :state, :map, required: true, doc: "of `of_month/1`"
  attr :platform?, :boolean, required: true

  def note(assigns) do
    ~H"""
    <p :if={@state.since} id="statements-elsewhere" class="alert alert-info text-sm mb-4">
      <span>
        {gettext("From %{month} on, the statements are on the directory:",
          month: local_time(@state.since, nil, :month)
        )}
        <.directory_link platform?={@platform?} />
        <span :if={@platform?}>
          {gettext(
            "An organization that was on a plan or under a reseller of this cell's own on any day of a month is billed here for the whole of it."
          )}
        </span>
      </span>
    </p>
    <p :if={@state.whose == :left} id="statements-left" class="alert alert-warning text-sm mb-4">
      {gettext(
        "This month belonged to a directory: this cell has left it since, or the directory does not bill the month. The month a cell leaves in is billed here."
      )}
    </p>
    <div
      :for={c <- @state.claims}
      id={"claim-#{c.id}"}
      role="alert"
      class="alert alert-warning text-sm mb-4"
    >
      <.icon name="hero-exclamation-triangle" class="size-5" />
      <div>
        <span class="font-semibold" dir="ltr">{c.name}</span>
        {gettext(
          "says that the directory bills it for these months too, from before it was known here: %{months}. Nobody bills them until you decide. Accept them if they are on no statement of the cell: its days are asked for and billed here. If you refuse, the cell is told that they are its own, and an admin works them out there.",
          months: Enum.map_join(c.months, ", ", &local_time(&1, nil, :month))
        )}
        <div class="mt-2 flex gap-2">
          <button
            :for={
              {event, label, class} <- [
                {"accept_months", gettext("Accept"), "btn-primary"},
                {"refuse_months", gettext("Refuse"), "btn-ghost"}
              ]
            }
            phx-click={event}
            phx-value-id={c.id}
            phx-value-from={hd(c.months)}
            data-confirm={gettext("%{action}? This cannot be undone.", action: label)}
            class={["btn btn-sm", class]}
          >
            {label}
          </button>
        </div>
      </div>
    </div>
    <div
      :if={@state.held != []}
      id="statements-held"
      role="alert"
      class="alert alert-warning text-sm mb-4"
    >
      <.icon name="hero-exclamation-triangle" class="size-5" />
      <div>
        {gettext(
          "This month waits for these cells and is worked out by itself once they gave everything. They are asked every hour. If one has left for good, remove it on the directory: then it bills this month itself."
        )}
        <ul>
          <li :for={s <- @state.held} id={"held-#{s.cell}"}>
            <span class="font-semibold" dir="ltr">{s.cell}</span>
            <span :if={!s.given}>
              {if s.until,
                do: gettext("gave its days up to %{date}", date: local_time(s.until, nil, :date)),
                else: gettext("gave no days yet")}
            </span>
            <bdi :if={s.error} class="block break-words">{QPBX.Web.CellsParts.why(s.error)}</bdi>
            <span :if={s.refused} class="block break-words">
              {gettext("Companies in it that cannot be billed:")} <span dir="ltr">{s.refused}</span>
            </span>
          </li>
        </ul>
      </div>
    </div>
    <p :if={@state.elsewhere != []} id="statements-in-cells" class="alert alert-info text-sm mb-4">
      <span>
        {gettext(
          "These cells bill this month themselves, since they joined later, were removed before they gave all of it, their days were dropped, or an admin refused the month:"
        )}
        <span class="font-semibold" dir="ltr">
          {Enum.map_join(@state.elsewhere, ", ", & &1.cell)}
        </span>
        {gettext("One that was removed must also leave the directory before it can.")}
      </span>
    </p>
    <p :if={@state.own != []} id="statements-own" class="alert alert-info text-sm mb-4">
      <span>
        {gettext(
          "Organizations on plans or under resellers of a cell's own are billed in that cell for the whole month:"
        )}
        <span dir="ltr">{Enum.map_join(@state.own, ", ", &"#{&1.cell} (#{&1.own})")}</span>
      </span>
    </p>
    """
  end

  defp directory_link(assigns) do
    address = with %{address: address} <- Directory.membership(), do: address

    path =
      if assigns.platform?, do: ~p"/platform/billing/statements", else: ~p"/reseller/statements"

    assigns = assign(assigns, address: address, path: path)

    ~H"""
    <a :if={@address} href={@address <> @path} class="link" dir="ltr">{@address}</a>
    """
  end
end
