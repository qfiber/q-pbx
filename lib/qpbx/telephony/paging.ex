defmodule QPBX.Telephony.Paging do
  @moduledoc """
  Speaking through other phones without anyone picking up (#39): the phones answer by
  themselves, asked to by a `Call-Info: <...>;answer-after=0` header (Grandstream and
  Fanvil-made phones do by default, after a warning tone).

    * `group/3`, `page/3`: one way, to the desk phones of a paging group
      (`QPBX.Core.PagingGroup`) or of one extension (feature code `page`). The caller opens a
      conference of its own (`page-<call id>`, profile `page`) that calls every phone, each
      joining muted; the caller hears a beep once they have answered (at most two seconds) and
      speaks. The page ends with the caller.
    * `intercom/3` (feature code `intercom`): both ways, to one extension: its phones are dialled
      as usual, with the header; the first to answer gets the call. A phone that does not answer by
      itself rings.

  Left out: extensions on do not disturb or on a call, the caller's own, and (one way) every
  device but desk phones: a mobile app would ring as if for a call, a fax machine would answer.
  No forwarding and no voicemail. A phone that does not answer by itself rings as long as the
  company's call settings say (`paging_ring_seconds`, `intercom_ring_seconds`).
  """
  alias QPBX.Core.{CallSettings, PagingGroup}
  alias QPBX.Telephony.{Answer, Cache, Router}
  alias QPBX.Telephony.Router.Helpers

  # The longest the caller waits for the phones before the beep.
  @wait_seconds 2
  # Phones are separated by this in the conference's list: their dial strings have commas, and
  # never this one (`Helpers.fs_text/1`).
  @separator "|"

  @doc "A paging group's number was dialled."
  def group(%PagingGroup{extension_ids: ids}, caller, %{tenant: t} = ctx),
    do: one_way(for(id <- ids, ext = Cache.extension(t, :id, id), do: ext), caller, ctx)

  @doc "One way to the extension `number`."
  def page(number, caller, %{tenant: t} = ctx),
    do: number |> then(&Router.extension(t, &1)) |> List.wrap() |> one_way(caller, ctx)

  @doc "Both ways to the extension `number`."
  def intercom(number, caller, %{tenant: t} = ctx) do
    ext = Router.extension(t, number)

    cond do
      is_nil(ext) or ext.devices == [] ->
        Router.reject("UNALLOCATED_NUMBER")

      not free?(ext, caller, ctx) ->
        Router.reject("USER_BUSY")

      true ->
        %{
          op: :dial,
          dial: auto_answer(caller, t) <> Enum.join(Router.device_legs(ext, t), ","),
          timeout: Cache.settings(t).intercom_ring_seconds,
          ext_id: ext.id,
          ext_number: ext.number,
          domain: t.tenant.sip_domain,
          busy: Router.reject("USER_BUSY"),
          no_answer: Router.reject("NO_ANSWER"),
          failed: Router.reject("USER_NOT_REGISTERED")
        }
    end
  end

  defp one_way([], _caller, _ctx), do: Router.reject("UNALLOCATED_NUMBER")

  defp one_way(exts, caller, %{tenant: t} = ctx) do
    legs =
      for ext <- exts,
          free?(ext, caller, ctx),
          desk = Enum.filter(ext.devices, &(&1.kind == "desk_phone")),
          leg <- Router.device_legs(%{ext | devices: desk}, t),
          do: auto_answer(caller, t) <> leg

    if legs == [], do: Router.reject("USER_BUSY"), else: %{op: :page, legs: legs}
  end

  defp free?(ext, caller, ctx),
    do: not ext.dnd and ext.number != caller.number and not MapSet.member?(ctx.in_use, ext.id)

  defp auto_answer(caller, t) do
    caller
    |> Router.globals()
    |> Helpers.put_global("sip_h_Call-Info=<sip:#{t.tenant.sip_domain}>;answer-after=0")
  end

  @doc "The caller's applications for a page to `legs`, in order; the call ends with them."
  def apps(legs, call_id, tenant_id, caller, settings \\ %CallSettings{}) do
    # The phones are legs of this call in the call records, which FreeSWITCH would not say: the
    # conference calls them, not the caller's channel.
    vars =
      "outcall_flags=mute,originating_leg_uuid=#{call_id},qpbx_tenant=#{tenant_id}," <>
        "qpbx_caller=#{Helpers.fs_text(caller)},qpbx_direction=internal"

    Answer.apps() ++
      [
        {"set", "conference_auto_outcall_timeout=#{settings.paging_ring_seconds}"},
        {"set", "conference_auto_outcall_maxwait=#{@wait_seconds}"},
        {"set", "conference_auto_outcall_profile=page"},
        {"set", "conference_auto_outcall_delimiter=#{@separator}"}
      ] ++
      for(leg <- legs, do: {"conference_set_auto_outcall", Helpers.put_global(leg, vars)}) ++
      [{"conference", "page-#{call_id}@page+flags{endconf}"}, {"hangup", "NORMAL_CLEARING"}]
  end
end
