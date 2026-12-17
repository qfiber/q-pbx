defmodule QPBX.Fax.ByMail do
  @moduledoc """
  Faxes sent by email: the rules (`QPBX.Fax.MailDoor` speaks SMTP and answers with what these
  return). A message to `<number>@fax.<the organization's SIP domain>` becomes a fax when

  - its sender is proven: SPF for the envelope's domain, or a DKIM signature that covers the
    recipient (`QPBX.Fax.MailCheck`), either one for the domain in From;
  - that address, or its whole domain, is among a fax box's allowed senders. The box gives the
    caller ID, the tries and the retention; listed on several, the box naming the exact address
    wins, then the first by name;
  - it brings one PDF or TIFF, or up to 20 images.

  From there it is the same fax as one sent from the portal (`QPBX.Fax.Sending`): the plan, the
  number and dial rules, spend limits, retries, and the report, which goes to the sender.
  Refusals are errors with the SMTP reply as text: what the sender's own mail server shows them.
  """
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Events, Repo}
  alias QPBX.Core.Scope
  alias QPBX.Fax.{MailCheck, Record, Sending}

  @doc "The domain an organization's faxes are mailed to, or nil when this server takes no mail."
  def domain(tenant) do
    if Application.get_env(:qpbx, QPBX.Fax, [])[:mail_port], do: "fax." <> tenant.sip_domain
  end

  @doc """
  A recipient: `{:ok, %{address, tenant_id, to}}` (`to` in E.164) or `{:error, reply}`.
  """
  def recipient(address) do
    address = String.downcase(address)

    with [number, "fax." <> domain] <- String.split(address, "@"),
         tid when is_binary(tid) <- Core.tenant_id_for_domain(domain),
         true <- Core.plan_feature?(Core.get_tenant(tid), "fax"),
         {:ok, to} <- Core.to_e164(scope(tid), number) do
      {:ok, %{address: address, tenant_id: tid, to: to}}
    else
      :error ->
        {:error, "550 5.1.1 Write the fax number before the @, such as +442079460123@..."}

      _ ->
        {:error, "550 5.1.1 No faxes are sent from this address"}
    end
  end

  @doc """
  Takes a message for `recipients` (`recipient/1`, all of one organization): `mail` has `data`,
  `ip`, `helo` and `envelope` (the sender in the envelope). `queue` places a fax (its id), in
  the same transaction as its record: all of the message's faxes are queued, or none.
  `:ok` or `{:error, reply}`.
  """
  def take([%{tenant_id: tid} | _] = recipients, mail, queue) do
    with {:ok, m} <- check(mail),
         :ok <- proven(m, recipients, tid, mail.ip),
         {:ok, box} <- allowed(tid, m.from),
         {:ok, docs, name} <- documents(m),
         :ok <- within_rate(tid, box, m.from, length(recipients)) do
      attrs = %{"fax_box_id" => box.id, "documents" => docs, "filename" => name}
      submit(recipients, attrs, m, queue)
    end
    |> tap(&log(&1, tid, mail))
  end

  defp check(mail) do
    case MailCheck.check(mail.data, mail.ip, mail.helo, mail.envelope) do
      {:ok, m} ->
        {:ok, m}

      {:error, {:refused, text}} ->
        {:error, "554 5.6.0 Not faxed: #{text}"}

      {:error, reason} ->
        Logger.error("fax by email: the check failed: #{inspect(reason)}")
        {:error, "451 4.3.0 The message could not be checked now, try again later"}
    end
  end

  # A signed message proves itself only for the addresses it was written to (MailCheck).
  defp proven(m, recipients, tid, ip) do
    cond do
      m.spf or (m.dkim_to && Enum.all?(recipients, &(&1.address in m.dkim_to))) ->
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
           "(SPF or DKIM of its domain; with DKIM alone, the fax address in To or Cc)"}
    end
  end

  defp allowed(tid, from) do
    boxes = Core.list_fax_boxes(scope(tid))
    [_, domain] = String.split(from, "@")

    case Enum.find(boxes, &(from in &1.allowed_senders)) ||
           Enum.find(boxes, &(domain in &1.allowed_senders)) do
      nil ->
        {:error,
         "550 5.7.1 Not faxed: #{from} may not send faxes here; an administrator can add it to a fax box"}

      box ->
        {:ok, box}
    end
  end

  defp documents(%{other: [name | _]}),
    do: {:error, "554 5.6.1 Not faxed: #{name} is not a PDF, TIFF, JPEG or PNG"}

  defp documents(%{files: []}),
    do: {:error, "554 5.6.0 Not faxed: attach the document (PDF or TIFF) or images (JPEG or PNG)"}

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
        {:error, "550 5.7.1 Not faxed: more recipients than the faxes allowed in an hour"}

      by_sender + n > per_sender or by_box + n > per_box ->
        {:error, "452 4.7.1 Too many faxes by email in an hour, try again later"}

      true ->
        :ok
    end
  end

  defp submit([%{tenant_id: tid} | _] = recipients, attrs, m, queue) do
    key = :crypto.hash(:sha256, [m.from, 0, m.message_id]) |> Base.encode16(case: :lower)
    opts = [sent_by: m.from, report_email: m.from, message_key: key]

    numbers = recipients |> Enum.map(& &1.to) |> Enum.uniq() |> Enum.reject(&sent?(tid, key, &1))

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
        Enum.each(numbers, &with({:error, reason} <- one.(&1), do: Repo.rollback(reason)))
      end)

    case result do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reply(reason)}
    end
  end

  # A mail server that missed our answer sends the message again; so may someone who was sent
  # a copy of a signed one.
  defp sent?(tid, key, to),
    do: Repo.get_by(Record, tenant_id: tid, message_key: key, remote_number: to) != nil

  defp reply(:document_type),
    do: "554 5.6.1 Not faxed: attach one PDF or TIFF, or up to 20 images, that can be read"

  defp reply(:too_large), do: "552 5.3.4 Not faxed: the document is too large"
  defp reply(:no_fax), do: "550 5.7.1 Not faxed: the organization's plan does not include fax"
  defp reply(_), do: "451 4.3.0 The fax could not be queued now, try again later"

  defp log(result, tid, mail) do
    what = if result == :ok, do: "queued", else: elem(result, 1)

    Logger.info(
      "fax by email for #{tid} from #{inspect(mail.envelope)} at #{mail.ip}: #{inspect(what)}"
    )
  end

  defp scope(tid), do: %Scope{kind: :tenant, tenant_id: tid}
end
