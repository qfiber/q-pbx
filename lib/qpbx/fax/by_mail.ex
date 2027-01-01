defmodule QPBX.Fax.ByMail do
  @moduledoc """
  Faxes sent by email: the rules (`QPBX.Fax.MailDoor` speaks SMTP and answers with what these
  return). A message to `<number>@fax.<the organization's SIP domain>` becomes a fax when

  - its sender is proven: SPF for the envelope's domain, or a DKIM signature that covers the
    recipient (`QPBX.Fax.MailCheck`), either one for the domain in From. Where only the address
    itself is allowed, not its domain, SPF counts only when the envelope names that same address;
  - that address, or its whole domain, is among a fax box's allowed senders. The box gives the
    caller ID, the tries and the retention; listed on several, the box naming the exact address
    wins, then the first by name;
  - it brings one PDF or TIFF, or up to 20 images.

  From there it is the same fax as one sent from the portal (`QPBX.Fax.Sending`): the plan, the
  number and dial rules, spend limits, retries, and the report, which goes to the sender.
  A message that becomes no fax is either

  - accepted and answered with an email of ours that says why (`QPBX.Notify.deliver_fax_refusal/1`),
    when the sender is proven, a person, and has not had their few for the day; or
  - refused while the sending server waits, an SMTP reply as text that this server shows its user.
    Never an email to an address nothing proves: it would reach whoever was forged.

  `QPBX.Fax.MailGuard` counts both, and blocks who keeps being refused.
  """
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Events, Notify, Repo}
  alias QPBX.Core.Scope
  alias QPBX.Fax.{MailCheck, MailGuard, MailSeen, Record, Sending}

  @doc "The domain an organization's faxes are mailed to, or nil when this server takes no mail."
  def domain(tenant) do
    if Application.get_env(:qpbx, QPBX.Fax, [])[:mail_port], do: "fax." <> tenant.sip_domain
  end

  @doc """
  A recipient: `{:ok, %{address, tenant_id, to}}` (`to` in E.164, nil when there is no number
  before the @: `take/3` tells the sender) or `{:error, reply}`.
  """
  def recipient(address) do
    address = String.downcase(address)

    with [number, "fax." <> domain] <- String.split(address, "@"),
         tid when is_binary(tid) <- Core.tenant_id_for_domain(domain),
         %{moving_at: nil} = tenant <- Core.get_tenant(tid),
         true <- Core.plan_feature?(tenant, "fax") do
      to =
        case Core.to_e164(scope(tid), number) do
          {:ok, to} -> to
          _ -> nil
        end

      {:ok, %{address: address, tenant_id: tid, to: to}}
    else
      # On its way to another cell: by the next try its address leads there.
      %{moving_at: _} -> {:error, "450 4.3.2 Try again later"}
      _ -> {:error, "550 5.1.1 No faxes are sent from this address"}
    end
  end

  @doc "The sending server at `ip` asked for an address that is nobody's."
  def unknown_recipient(nil), do: :ok
  def unknown_recipient(ip), do: MailGuard.refused(ip)

  @doc """
  Takes a message for `recipients` (`recipient/1`, all of one organization): `mail` has `data`,
  `ip`, `helo` and `envelope` (the sender in the envelope). `queue` places a fax (its id), in
  the same transaction as its record: all of the message's faxes are queued, or none.
  `:ok`; `{:ok, :told}`, no fax and the sender hears why by email; or `{:error, reply}`.
  """
  def take([%{tenant_id: tid} | _] = recipients, mail, queue) do
    result =
      with {:ok, m} <- check(mail),
           do: recipients |> decide(m, tid, mail, queue) |> answer(m, recipients, mail.ip)

    tap(result, &log(&1, tid, mail))
  end

  # `:ok`, `{:error, reply}`, or `{:refused, reason, detail}`: a proven sender can be told.
  defp decide(recipients, m, tid, mail, queue) do
    with :ok <- proven(m, recipients, tid, mail),
         {:ok, box} <- allowed(tid, m.from),
         :ok <- numbers(recipients),
         {:ok, docs, name} <- documents(m),
         :ok <- within_rate(tid, box, m.from, length(recipients)) do
      attrs = %{"fax_box_id" => box.id, "documents" => docs, "filename" => name}
      submit(recipients, attrs, m, queue)
    end
  end

  defp answer({:refused, reason, detail}, m, [%{tenant_id: tid} | _] = recipients, ip) do
    # Strangers are counted by their domain: one can make up any number of addresses in it.
    stranger? = reason == :not_allowed
    to = if stranger?, do: "@" <> domain_of(m.from), else: m.from

    if not m.automatic and MailGuard.reply?(to) do
      Notify.deliver_fax_refusal(%{
        tenant_id: tid,
        email: m.from,
        locale: Core.get_tenant(tid).locale || "en",
        to: Enum.map_join(recipients, ", ", & &1.address),
        reason: reason,
        detail: detail
      })

      if stranger?, do: MailGuard.refused(ip, to), else: MailGuard.own_error(ip, to)
      {:ok, :told}
    else
      if stranger?, do: MailGuard.refused(ip), else: MailGuard.own_error(ip, nil)
      {:error, smtp(reason, detail)}
    end
  end

  defp answer(:ok, _m, _recipients, ip), do: MailGuard.taken(ip)

  defp answer({:error, reply} = error, _m, _recipients, ip) do
    if not String.starts_with?(reply, "4"), do: MailGuard.refused(ip)
    error
  end

  defp domain_of(address), do: address |> String.split("@") |> List.last()

  defp check(mail) do
    case MailCheck.check(mail.data, mail.ip, mail.helo, mail.envelope) do
      {:ok, m} ->
        {:ok, m}

      {:error, {:refused, text}} ->
        MailGuard.refused(mail.ip)
        {:error, "554 5.6.0 Not faxed: #{text}"}

      {:error, reason} ->
        Logger.error("fax by email: the check failed: #{inspect(reason)}")
        if stopped?(reason), do: MailGuard.refused(mail.ip)
        {:error, "451 4.3.0 The message could not be checked now, try again later"}
    end
  end

  # Out of time (124) or killed by a signal (128 and up): the message did that. Any other failure
  # is the server's own (a full disk, a missing library), which must not block anyone. Nor is DNS
  # counted: its lookups give up well before the time is out, as `temporary`.
  defp stopped?({:mail_check, code, _}), do: code == 124 or code >= 128
  defp stopped?(_), do: false

  # A signed message proves itself only for the addresses it was written to (MailCheck).
  defp proven(m, recipients, tid, %{ip: ip} = mail) do
    cond do
      (m.spf and envelope_enough?(tid, m.from, mail.envelope)) or
          (m.dkim_to && Enum.all?(recipients, &(&1.address in m.dkim_to))) ->
        :ok

      m.temporary ->
        {:error, "451 4.7.0 The sender could not be checked now, try again later"}

      true ->
        with {:ok, _box} <- allowed(tid, m.from) do
          Events.publish(%Events.FaxMailForged{
            tenant_id: tid,
            sender: m.from,
            ip: ip,
            at: DateTime.utc_now()
          })
        end

        # The same words whether or not the address is allowed: it may not be its owner asking.
        {:error,
         "550 5.7.1 Not faxed: nothing proves this message is from #{m.from} " <>
           "(SPF or DKIM of its domain; SPF with the same envelope sender, DKIM with the fax address in To or Cc)"}
    end
  end

  # SPF proves the domain. Many providers check the envelope against who signed in, but not From:
  # on a shared domain, another customer could write an allowed address there.
  defp envelope_enough?(tid, from, envelope) do
    senders = Enum.flat_map(Core.list_fax_boxes(scope(tid)), & &1.allowed_senders)
    String.downcase(envelope) == from or from not in senders or domain_of(from) in senders
  end

  defp allowed(tid, from) do
    boxes = Core.list_fax_boxes(scope(tid))
    domain = domain_of(from)

    case Enum.find(boxes, &(from in &1.allowed_senders)) ||
           Enum.find(boxes, &(domain in &1.allowed_senders)) do
      nil ->
        {:refused, :not_allowed, from}

      box ->
        {:ok, box}
    end
  end

  # All of the message or none of it: one address without a number stops the others too.
  defp numbers(recipients) do
    case Enum.find(recipients, &is_nil(&1.to)) do
      nil -> :ok
      %{address: address} -> {:refused, :number, address}
    end
  end

  defp documents(%{other: [name | _]}), do: {:refused, :file_type, name}
  defp documents(%{files: []}), do: {:refused, :no_file, nil}

  defp documents(%{files: [{name, _} | _] = files}),
    do: {:ok, Enum.map(files, &elem(&1, 1)), name}

  # The company's limits for an hour (its call settings). Past one the sender's server is asked to
  # wait and tries again; a message over one by itself would never get in, so it is refused.
  defp within_rate(tid, box, from, n) do
    %{fax_mail_sender_per_hour: per_sender, fax_mail_box_per_hour: per_box} =
      Core.call_settings(scope(tid))

    hour_ago = DateTime.add(DateTime.utc_now(), -3600)

    recent =
      from f in Record,
        where: f.tenant_id == ^tid and not is_nil(f.message_key) and f.received_at > ^hour_ago

    [by_sender, by_box] =
      for q <- [where(recent, report_email: ^from), where(recent, fax_box_id: ^box.id)],
          do: Repo.aggregate(q, :count)

    cond do
      n > min(per_sender, per_box) ->
        {:refused, :recipients, nil}

      by_sender + n > per_sender or by_box + n > per_box ->
        {:error, "452 4.7.1 Too many faxes by email in an hour, try again later"}

      true ->
        :ok
    end
  end

  defp submit([%{tenant_id: tid} | _] = recipients, attrs, m, queue) do
    key = :crypto.hash(:sha256, [m.from, 0, m.message_id]) |> Base.encode16(case: :lower)
    opts = [sent_by: m.from, report_email: m.from, message_key: key]

    numbers = recipients |> Enum.map(& &1.to) |> Enum.uniq()

    one = fn to ->
      with {:ok, f} <-
             Sending.submit(
               scope(tid),
               Map.put(attrs, "to", to),
               {:system, "email from #{m.from}"},
               opts
             ),
           do: {:ok, _} = queue.(f.id)
    end

    result =
      Repo.transaction(fn ->
        # A mail server that missed our answer sends the message again.
        for to <- numbers,
            MailSeen.first?(tid, key, to),
            {:error, reason} <- [one.(to)],
            do: Repo.rollback(reason)
      end)

    case result do
      {:ok, _} -> :ok
      {:error, reason} -> failure(reason)
    end
  end

  defp failure(:document_type), do: {:refused, :documents, nil}
  defp failure(:too_large), do: {:refused, :too_large, nil}

  defp failure(:no_fax),
    do: {:error, "550 5.7.1 Not faxed: the organization's plan does not include fax"}

  defp failure(_), do: {:error, "451 4.3.0 The fax could not be queued now, try again later"}

  # The same reasons for the sending server, when no email of ours goes out.
  defp smtp(:not_allowed, from),
    do:
      "550 5.7.1 Not faxed: #{from} may not send faxes here; an administrator can add it to a fax box"

  defp smtp(:number, _),
    do: "550 5.1.1 Write the fax number before the @, such as +442079460123@..."

  defp smtp(:file_type, name),
    do: "554 5.6.1 Not faxed: #{name} is not a PDF, TIFF, JPEG or PNG"

  defp smtp(:no_file, _),
    do: "554 5.6.0 Not faxed: attach the document (PDF or TIFF) or images (JPEG or PNG)"

  defp smtp(:documents, _),
    do: "554 5.6.1 Not faxed: attach one PDF or TIFF, or up to 20 images, that can be read"

  defp smtp(:too_large, _), do: "552 5.3.4 Not faxed: the document is too large"

  defp smtp(:recipients, _),
    do: "550 5.7.1 Not faxed: more recipients than the faxes allowed in an hour"

  defp log(result, tid, mail) do
    what =
      case result do
        :ok -> "queued"
        {:ok, :told} -> "not faxed, the sender is told by email"
        {:error, reply} -> reply
      end

    Logger.info(
      "fax by email for #{tid} from #{inspect(mail.envelope)} at #{mail.ip}: #{inspect(what)}"
    )
  end

  defp scope(tid), do: %Scope{kind: :tenant, tenant_id: tid}
end
