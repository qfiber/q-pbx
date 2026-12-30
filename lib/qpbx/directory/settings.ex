defmodule QPBX.Directory.Settings do
  @moduledoc """
  What the platform decides once (plans, prices, resellers, number formats and classes, limits, email texts), kept
  alike in every cell: each area gives and takes its own part (`QPBX.Core.SharedSettings`,
  `QPBX.Billing`, `QPBX.Notify`). The directory's heartbeat answer names the version, the SHA-256 of
  the whole as JSON; a cell that has another one asks for it, in parts, and writes all of it or nothing:
  what would let a refused call through, or leave a company unbilled, refuses it (`QPBX.Core.SharedCheck`,
  `QPBX.Billing`).
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Billing, Core, Notify, Repo}
  alias QPBX.Core.SharedSettings
  alias QPBX.Directory
  alias QPBX.Directory.Membership

  # In base64 well under the 1 MB a cell reads of an answer, and the most parts it asks for (30 MB).
  @part 600_000
  @most_parts 50
  # Taken once since this start: a newer release may know more of the same settings, and the last leader may
  # have ended before it told call control.
  @taken {__MODULE__, :taken}
  # The JSON and its version, made for every heartbeat and part: 50 ms with 10,000 prefixes.
  @made {__MODULE__, :made}
  # Until when it is used, in milliseconds. By itself: only a number is replaced without a cost.
  @fresh {__MODULE__, :fresh}
  @fresh_for 5_000
  @until ". Until a copy is taken, all of these settings can be changed in the cell too"
  # Old values of a kind in one audit entry.
  @audited 50

  ## On the directory

  @spec version() :: String.t()
  def version, do: elem(content(), 1)

  @doc "A part of the settings, from 0: `version`, `parts` and the `part` in base64."
  @spec part(term()) :: {:ok, map()} | {:error, :invalid_request}
  def part(n) do
    {json, version} = content()
    parts = div(byte_size(json) - 1, @part) + 1

    if is_integer(n) and n in 0..(parts - 1) do
      from = n * @part
      part = binary_part(json, from, min(@part, byte_size(json) - from))
      {:ok, %{version: version, parts: parts, part: Base.encode64(part)}}
    else
      {:error, :invalid_request}
    end
  end

  @doc "Something of it changes on this server: read again. Another server has it in a few seconds."
  @spec changing() :: :ok
  def changing do
    :persistent_term.put(@fresh, nil)
  end

  defp content do
    until = :persistent_term.get(@fresh, nil)
    if until && now() < until, do: :persistent_term.get(@made), else: make()
  end

  defp make do
    json = json()
    made = {json, hash(json)}
    :persistent_term.put(@made, made)
    :persistent_term.put(@fresh, now() + @fresh_for)
    made
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc "The whole as JSON, the same bytes for the same settings."
  @spec json() :: String.t()
  def json do
    [SharedSettings.export(), Billing.shared_settings(), Notify.shared_settings()]
    |> Enum.reduce(&Map.merge/2)
    |> ordered()
    |> Jason.encode!()
  end

  # The same bytes on every server and after every start, whatever order a map has there.
  defp ordered(%{} = map) when not is_struct(map),
    do:
      map
      |> Enum.map(fn {k, v} -> {to_string(k), ordered(v)} end)
      |> List.keysort(0)
      |> Jason.OrderedObject.new()

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value

  ## In a cell

  @doc "After a heartbeat: takes the directory's settings when they are not the version this cell has."
  @spec follow(Membership.t(), term()) :: :ok
  def follow(m, version) do
    cond do
      # An older directory has none; one that is its own cell has its admin's last change already.
      not is_binary(version) or Directory.enabled?() -> :ok
      # The version it has too, after an error: what was changed here while it was refused goes.
      version != m.settings_version or not taken?() or m.settings_error != nil -> take(m, version)
      true -> :ok
    end
  end

  @doc "The next one is the first since this start."
  @spec started() :: :ok
  def started do
    :persistent_term.erase(@taken)
    :ok
  end

  defp taken?, do: :persistent_term.get(@taken, false)

  defp take(m, version) do
    with {:content, {:ok, content}} <- {:content, fetch(version, 0, [])},
         {:ok, changed} <- put(m, version, content) do
      SharedSettings.announce(if(taken?(), do: changed, else: :all))
      :persistent_term.put(@taken, true)
    else
      # Nothing came: the last refusal, and its reason, stand.
      {:content, {:error, text}} when m.settings_refused -> warn(text)
      {:content, {:error, text}} -> failed(m, text, false)
      {:error, {:refused, text}} -> failed(m, text <> @until, true)
      {:error, text} -> failed(m, text, false)
    end
  end

  @doc "As `SharedSettings.own/0`, of every area."
  @spec own() :: [String.t()]
  def own do
    :ok = Notify.own_shared_settings()
    :ok = Core.leave_directory_accounts()
    SharedSettings.own(Billing.billed_resellers())
  end

  defp fetch(version, n, got) do
    with {:ok, %{"version" => ^version, "parts" => parts, "part" => part}}
         when is_integer(parts) and parts <= @most_parts and is_binary(part) <-
           Membership.ask("/directory/settings", %{part: n}),
         {:ok, bytes} <- Base.decode64(part) do
      got = [got, bytes]

      if n + 1 < parts,
        do: fetch(version, n + 1, got),
        else: read(version, IO.iodata_to_binary(got))
    else
      {:ok, %{"version" => other}} when other != version ->
        {:error, "changed while they were read"}

      {:error, text} ->
        {:error, text}

      _ ->
        {:error, "unexpected answer"}
    end
  end

  defp read(version, json) do
    with ^version <- hash(json), {:ok, %{} = content} <- Jason.decode(json) do
      {:ok, content}
    else
      _ -> {:error, "unexpected answer"}
    end
  end

  defp put(m, version, content) do
    Repo.transaction(fn ->
      case put_locked(m, version, content) do
        {:error, text} -> Repo.rollback(text)
        {:refused, _} = refused -> Repo.rollback(refused)
        changed -> changed
      end
    end)
  rescue
    # A plan deleted while a company was put on it, a value the database refuses: all of it later.
    e -> {:error, Exception.message(e)}
  end

  # The membership's row stays locked: a leader that hands over and the next one write it once.
  defp put_locked(m, version, content) do
    mine = from x in Membership, where: x.certificate == ^m.certificate

    with %{settings_version: before} <- Repo.one(lock(mine, "FOR UPDATE")),
         true <- before == m.settings_version,
         {:ok, changed} <- areas(content) do
      if changed != %{} or before != version, do: audit(changed)
      taken = [settings_version: version, settings_at: DateTime.utc_now(:second)]
      fine = [settings_refused: false, settings_error: nil, settings_error_at: nil]
      Repo.update_all(mine, set: taken ++ fine)
      changed
    else
      {kind, text} when kind in [:error, :refused] -> {kind, text}
      # Replaced, or taken by another server, meanwhile.
      _ -> %{}
    end
  end

  defp areas(content) do
    own = for %{from_directory: false, id: id} <- Core.list_plans(), do: id
    currency = Core.platform_settings().billing_currency

    billed = Billing.billed_plans() ++ Billing.billed_resellers()

    with {:ok, core} <- SharedSettings.put(content, billed),
         {:ok, prices} <- Billing.apply_shared_settings(content, own, currency),
         {:ok, emails} <- Notify.apply_shared_settings(content),
         do: {:ok, core |> Map.merge(prices) |> Map.merge(emails)}
  end

  defp audit(changed) do
    old = for {kind, old} <- changed, old not in [nil, [], %{}], do: {"old_" <> kind, most(old)}
    details = Map.new([{"changed", Map.keys(changed)} | old])
    built_in = Notify.email_templates_not_used()
    details = if built_in == [], do: details, else: Map.put(details, "emails_built_in", built_in)
    {:ok, _} = Core.audit({:system, "directory"}, "directory.settings_applied", nil, details)
  end

  defp most(old) when is_list(old) and length(old) > @audited,
    do: Enum.take(old, @audited) ++ ["and #{length(old) - @audited} more"]

  defp most(old), do: old

  defp failed(m, text, refused?) do
    warn(text)

    Membership.note(m,
      settings_refused: refused?,
      settings_error: String.slice(text, 0, 1000),
      settings_error_at: DateTime.utc_now(:second)
    )
  end

  defp warn(text), do: Logger.warning("directory: settings not taken: #{text}")

  defp hash(json), do: :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
end
