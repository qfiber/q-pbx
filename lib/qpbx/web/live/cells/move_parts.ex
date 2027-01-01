defmodule QPBX.Web.Cells.MoveParts do
  @moduledoc "The pieces of the pages about companies that move between cells (`MovesLive`, `MoveLive`)."
  use QPBX.Web, :html

  @doc "A company by the name in its address; by its id once it is in no cell."
  def name(places, %{organization_id: id}), do: if(p = places[id], do: p.name, else: id)

  attr :move, :any, required: true

  def state(assigns) do
    assigns = assign(assigns, :state, state_of(assigns.move))

    ~H"""
    <.chip tone={elem(@state, 0)}>{elem(@state, 1)}</.chip>
    """
  end

  defp state_of(%{state: "cancelled"}), do: {:plain, gettext("Cancelled")}
  defp state_of(%{state: "moved", arrived_at: nil}), do: {:warm, gettext("Arriving")}
  defp state_of(%{state: "moved", removed_at: nil}), do: {:ok, gettext("Moved")}
  defp state_of(%{state: "moved"}), do: {:ok, gettext("Moved, the old copy is removed")}
  defp state_of(%{state: "moving", held_at: %DateTime{}}), do: {:danger, gettext("Paused")}
  defp state_of(%{state: "moving"}), do: {:warm, gettext("Switching")}
  defp state_of(%{begin_at: %DateTime{}}), do: {:warm, gettext("Planned")}

  defp state_of(%{said: said}) do
    if said["prepared_at"],
      do: {:ok, gettext("Copied, works in the old cell")},
      else: {:plain, gettext("Copying")}
  end

  attr :move, :any, required: true

  @doc "How much of it is in the new cell."
  def copying(assigns) do
    ~H"""
    <.section title={gettext("The copy")} icon="hero-document-duplicate">
      <p :if={!@move.said["rows_total"]} id="copy" class="text-sm text-muted">
        {gettext("The new cell begins within a minute.")}
      </p>
      <p :if={@move.said["rows_total"]} id="copy" class="text-sm">
        {gettext("Records: %{done} of %{total}. Files: %{files} of %{all_files}.",
          done: @move.said["rows_done"] || 0,
          total: @move.said["rows_total"],
          files: @move.said["files_done"] || 0,
          all_files: @move.said["files_total"] || 0
        )}
        <span class="block text-muted">
          {gettext("What changes in the old cell until the switch is copied too.")}
        </span>
      </p>
      <p :if={(@move.said["files_missing"] || 0) > 0} id="files-missing" class="text-sm mt-2">
        {ngettext(
          "1 file cannot be read in the old cell either.",
          "%{count} files cannot be read in the old cell either.",
          @move.said["files_missing"]
        )}
      </p>
      <p :if={@move.said["error"]} id="copy-error" role="alert" class="text-sm text-error mt-2">
        {gettext("It stopped and is tried again:")}
        <span class="block break-words" dir="ltr">{@move.said["error"]}</span>
      </p>
    </.section>
    """
  end

  attr :move, :any, required: true
  attr :stands, :list, required: true

  def in_the_way(assigns) do
    ~H"""
    <.section :if={@stands != []} title={gettext("Before it can be switched")} icon="hero-no-symbol">
      <ul id="in-the-way" class="list-disc ps-5 space-y-1 text-sm">
        <li :for={code <- @stands}>
          {stands(code)}
          <span
            :if={code == "certificate" && @move.said["certificate"]}
            class="block text-xs text-muted break-words"
            dir="ltr"
          >
            {@move.said["certificate"]}
          </span>
        </li>
      </ul>
    </.section>
    """
  end

  defp stands("not_prepared"), do: gettext("It is not copied yet.")
  defp stands("plan"), do: gettext("Its plan is not in the new cell.")

  defp stands("reseller"),
    do: gettext("Its reseller may not be in the new cell: allow it on the reseller's page.")

  defp stands("emergency"),
    do: gettext("The new cell has no route for emergency calls in its country.")

  defp stands("trunk_address"),
    do:
      gettext(
        "An IP trunk in the new cell already has the address of one of its carriers. Each address can belong to one trunk only."
      )

  defp stands("certificate"),
    do:
      gettext(
        "The new cell has no certificate for its address yet. It gets one by itself, through the old cell."
      )

  attr :move, :any, required: true

  @doc "What an admin does outside Q-PBX: before the switch, and the DNS records after it."
  def outside(assigns) do
    moved? = assigns.move.state == "moved"
    target = if moved?, do: assigns.move.to_cell, else: assigns.move.from_cell

    assigns =
      assign(assigns,
        moved?: moved?,
        target: URI.parse(target.address).host,
        dns: assigns.move.said["dns"] || [],
        carriers: assigns.move.old_said["carriers"] || [],
        phones: assigns.move.old_said["phones"] || []
      )

    ~H"""
    <.section
      :if={@dns != [] or @carriers != [] or @phones != []}
      title={gettext("For you to do")}
      icon="hero-clipboard-document-check"
    >
      <div :if={@dns != []} id="dns" class="text-sm">
        <p class="mb-2">
          {if @moved?,
            do:
              gettext(
                "Change these DNS records now, so that its people and phones find the new cell:"
              ),
            else:
              gettext(
                "Add these DNS records now, with a lifetime (TTL) of 60 seconds. They still lead to the old cell; you change them right after the switch:"
              )}
        </p>
        <.table id="dns-records" rows={@dns} row_id={&"dns-#{&1["name"]}"}>
          <:col :let={d} label={gettext("Name")}><span dir="ltr">{d["name"]}</span></:col>
          <:col label={gettext("CNAME to")}><span dir="ltr">{@target}</span></:col>
          <:col :let={d} label={gettext("Leads to now")}>
            <span dir="ltr">{Enum.join(d["addresses"], ", ")}</span>
            <.chip :if={d["here"]} tone={if @moved?, do: :ok, else: :warm}>
              {gettext("The new cell")}
            </.chip>
          </:col>
        </.table>
      </div>
      <div :if={@carriers != []} id="carriers" class="text-sm mt-3">
        <p>
          {gettext(
            "Carriers of its own that know it by the old cell's address. Give them the new cell's:"
          )}
        </p>
        <p class="font-medium">{Enum.join(@carriers, ", ")}</p>
      </div>
      <div :if={@phones != []} id="phones-by-hand" class="text-sm mt-3">
        <p>
          {gettext(
            "Phones set up by hand. They follow the DNS record if their server is the organization's address; one that has the old cell's name there must be changed:"
          )}
        </p>
        <p dir="ltr" class="font-medium break-words">{Enum.join(@phones, ", ")}</p>
      </div>
    </.section>
    """
  end

  attr :move, :any, required: true

  def switching(assigns) do
    ~H"""
    <.section title={gettext("Switching")} icon="hero-arrows-right-left">
      <p id="switching" class="text-sm">
        {cond do
          @move.held_at ->
            gettext("It is paused since %{time}: the last changes are copied.",
              time: local_time(@move.held_at, nil, :clock_seconds)
            )

          @move.ready_at ->
            gettext("The copy is up to date. The old cell waits for its calls to end.")

          true ->
            gettext("The copy is brought up to date. It still works as always.")
        end}
      </p>
    </.section>
    """
  end

  attr :move, :any, required: true
  attr :keep_days, :integer, required: true

  def after_it(assigns) do
    said = assigns.move.old_said

    assigns =
      assign(assigns,
        phones: assigns.move.said["phones"],
        calls: said["calls"] || 0,
        last_call: utc(said["last_call"]),
        until:
          assigns.move.arrived_at &&
            DateTime.add(assigns.move.arrived_at, assigns.keep_days, :day)
      )

    ~H"""
    <.section :if={@phones} title={gettext("Its phones")} icon="hero-phone">
      <p id="phones" class="text-sm">
        {ngettext(
          "1 phone is online in the new cell.",
          "%{count} phones are online in the new cell.",
          @phones["online"]
        )}
      </p>
      <p :if={@phones["away"] != []} id="phones-away" class="text-sm mt-2">
        {gettext("Not registered there:")}
        <span class="font-medium break-words" dir="ltr">{Enum.join(@phones["away"], ", ")}</span>
      </p>
    </.section>
    <.section title={gettext("The old cell")} icon="hero-archive-box">
      <p :if={@calls > 0} id="late-calls" class="text-sm mb-2">
        {ngettext(
          "1 call still came to the old cell, and was refused. Check the DNS records and the carriers.",
          "%{count} calls still came to the old cell, and were refused. Check the DNS records and the carriers.",
          @calls
        )}
        <span :if={@last_call}>
          {gettext("The last one: %{time}.", time: local_time(@last_call, nil, :datetime))}
        </span>
      </p>
      <p id="old-copy" class="text-sm">
        {cond do
          @move.removed_at ->
            gettext("Its copy was removed on %{time}. Backups made before hold it until they expire.",
              time: local_time(@move.removed_at, nil, :datetime)
            )

          @move.remove_asked ->
            gettext(
              "Its copy is removed as soon as no call came there for 30 minutes and the new cell has all its records."
            )

          @until ->
            gettext("A locked copy stays there until %{time}.",
              time: local_time(@until, nil, :datetime)
            )

          true ->
            gettext("The new cell is taking it over.")
        end}
      </p>
      <.button
        :if={@move.arrived_at && !@move.removed_at && !@move.remove_asked}
        type="button"
        phx-click="remove_copy"
        id="remove-copy"
        class="btn btn-sm mt-2"
        data-confirm={gettext("Remove the copy in the old cell? This cannot be undone.")}
      >
        {gettext("Remove it now")}
      </.button>
    </.section>
    """
  end

  defp utc(nil), do: nil

  defp utc(text) do
    case NaiveDateTime.from_iso8601(text) do
      {:ok, at} -> DateTime.from_naive!(at, "Etc/UTC")
      _ -> nil
    end
  end
end
