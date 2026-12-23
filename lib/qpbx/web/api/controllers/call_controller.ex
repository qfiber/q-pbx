defmodule QPBX.Web.Api.CallController do
  @moduledoc "Call records, their CSV export and daily usage (tenant keys)."
  use QPBX.Web, :api_controller
  alias QPBX.Telephony
  alias QPBX.Telephony.Cdr

  @filters ~w(from to number direction disposition leg extension problems)

  defp filter_params,
    do: [
      query("from", "first day (the tenant's time zone)", %{type: "string", format: "date"}),
      query("to", "last day", %{type: "string", format: "date"}),
      query("number", "part of the caller or destination"),
      query("direction", "", %{type: "string", enum: Telephony.cdr_directions()}),
      query("disposition", "", %{type: "string", enum: ~w(answered busy no_answer failed)}),
      query("leg", "a (one row per call, default) or all", %{type: "string", enum: ~w(a all)}),
      query("extension", "one extension's calls (its number)"),
      query(
        "problems",
        "1: only calls with a problem (a leg failed, ended by a media timeout or an unconfirmed answer, or answered without any audio)",
        %{type: "string", enum: ["1"]}
      )
    ]

  def operation(:index),
    do:
      op("Calls", "Call records, newest first", "read", :tenant,
        params: Page.params() ++ filter_params(),
        response: {:list, Schemas.of(Cdr, "CallRecord")}
      )

  def operation(:export),
    do:
      op("Calls", "Every matching call record as CSV, oldest first", "read", :tenant,
        params: filter_params(),
        response: {:binary, "text/csv"}
      )

  def operation(:history),
    do:
      op(
        "Calls",
        "Calls and faxes (received and sent) as one CSV, oldest first: a row each, type call or fax",
        "read",
        :tenant,
        params: [
          query("from", "first day (the tenant's time zone)", %{type: "string", format: "date"}),
          query("to", "last day", %{type: "string", format: "date"})
        ],
        response: {:binary, "text/csv"}
      )

  @count %{type: "integer"}
  @seconds %{type: "integer", description: "seconds"}
  @taken %{calls: @count, answered: @count, missed: @count}
  @columns %{answered: @count, missed: @count, outgoing: @count}
  @name %{type: ["string", "null"], description: "null when it is gone"}

  def operation(:report),
    do:
      op(
        "Calls",
        "The calls with the outside over a range of days: totals, by day, hour of the day, number, extension and ring group",
        "read",
        :tenant,
        params:
          report_days() ++
            [
              query(
                "number",
                "one of the company's numbers (E.164): the calls that came in on it"
              ),
              query("extension", "an extension's number: the calls it placed or that rang it")
            ],
        response: %{
          type: "object",
          description:
            "answered: a person took the call, or the conference room or fax box it reached; one that ended in a menu, a queue or voicemail is missed. Calls between extensions are left out",
          properties: %{
            from: %{type: "string", format: "date"},
            to: %{type: "string", format: "date"},
            total: %{
              type: "object",
              properties: %{
                incoming: @count,
                answered: @count,
                missed: @count,
                outgoing: @count,
                outgoing_answered: @count,
                talk_seconds: @seconds,
                average_talk_seconds: %{
                  type: ["integer", "null"],
                  description: "per answered call"
                }
              }
            },
            days: objects(Map.put(@columns, :day, %{type: "string", format: "date"})),
            hours: objects(Map.put(@columns, :hour, %{type: "integer", description: "0 to 23"})),
            numbers:
              objects(Map.merge(@taken, %{number: %{type: "string"}, talk_seconds: @seconds})),
            extensions:
              objects(%{
                number: %{type: "string"},
                name: @name,
                placed: %{type: "integer", description: "calls out"},
                answered: @count,
                missed: %{
                  type: "integer",
                  description: "rang and not answered, and no other phone took the call first"
                },
                talk_seconds: @seconds
              }),
            ring_groups:
              objects(
                Map.merge(@taken, %{
                  id: %{type: "string", format: "uuid"},
                  name: %{type: "string"}
                })
              )
          }
        }
      )

  def operation(:trace),
    do:
      op(
        "Calls",
        "A call's diagnosis: the path it took, its legs with their audio, the parties and every SIP message (format json, text or pcap)",
        "read",
        :tenant,
        params: [
          query("format", "json (default), text or pcap", %{
            type: "string",
            enum: ~w(json text pcap)
          })
        ],
        response: %{
          type: "object",
          properties: %{
            call_id: %{type: "string", format: "uuid"},
            hints: %{
              type: "array",
              description:
                "What went wrong, most serious first: level problem, warning or info; key; a plain-language explanation",
              items: %{type: "object"}
            },
            path: %{
              type: "array",
              description:
                "The steps the call took, in order: at, type (number, time_condition, ivr, ivr_key, ring_group, queue, ring, forward, transfer, voicemail, ...), what that type says (name, number, numbers, result, by) and text, the step in words. Empty for calls from before paths were kept",
              items: %{type: "object"}
            },
            legs: %{type: "array", items: %{type: "object"}},
            parties: %{type: "array", items: %{type: "object"}},
            messages: %{type: "array", items: %{type: "object"}}
          }
        }
      )

  def operation(:usage),
    do:
      op("Calls", "Daily totals per direction, newest first", "read", :tenant,
        params: [query("days", "how many days back (1 to 366, default 31)", %{type: "integer"})],
        response:
          {:list,
           %{
             type: "object",
             properties: %{
               day: %{type: "string", format: "date"},
               direction: %{type: "string"},
               calls: %{type: "integer"},
               answered: %{type: "integer"},
               seconds: %{type: "integer"}
             }
           }}
      )

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # The content type is fixed per format, never from the request.
  def trace(conn, %{"id" => id} = params) do
    case Telephony.call_trace(scope(conn), id) do
      nil ->
        {:error, :not_found}

      tr ->
        case params["format"] do
          "pcap" ->
            conn
            |> put_resp_content_type("application/vnd.tcpdump.pcap", nil)
            |> send_resp(200, Telephony.call_trace_pcap(tr))

          "text" ->
            conn
            |> put_resp_content_type("text/plain")
            |> send_resp(200, Telephony.call_trace_text(tr, product(conn)))

          _ ->
            json(conn, %{data: render_trace(tr, product(conn))})
        end
    end
  end

  # What the key's company calls us, in the words of the hints.
  defp product(conn), do: QPBX.Core.brand(scope(conn).tenant_id).name

  defp render_trace(tr, product) do
    %{
      call_id: tr.call_id,
      hints:
        for(
          h <- Telephony.call_hints(tr),
          do: %{
            level: h.level,
            key: h.key,
            explanation: h |> QPBX.Web.DiagnosisText.text(product) |> plain()
          }
        ),
      path:
        for(
          step <- tr.path,
          do: Map.put(step, "text", step |> QPBX.Web.CallPathParts.text() |> plain())
        ),
      legs:
        for(
          leg <- tr.legs,
          do: Map.put(Schemas.render(leg), :audio, Telephony.leg_audio(leg))
        ),
      parties:
        for(
          lane <- tr.lanes,
          do: %{
            kind: lane.kind,
            name: QPBX.Web.CallTraceParts.lane_label(lane, product),
            address: lane[:address]
          }
        ),
      messages:
        for(
          r <- tr.rows,
          do: %{
            at: r.at,
            offset_ms: r.offset_ms,
            from: r.from,
            to: r.to,
            label: r.label,
            proto: r.message.proto,
            text: r.text
          }
        )
    }
  end

  def report(conn, params) do
    with {:ok, report} <- scope(conn) |> Telephony.call_report(params) |> bad_request(),
         do: data(conn, report)
  end

  # Without the marks that keep numbers readable inside right-to-left text.
  defp plain(text), do: String.replace(text, ~r/[\x{2066}\x{2068}\x{2069}]/u, "")

  def index(conn, params) do
    keyset_paged(conn, params, :started_at, fn limit, before ->
      Telephony.search_cdrs(scope(conn), filters(params), tz(conn), limit: limit, before: before)
    end)
  end

  def export(conn, params),
    do:
      QPBX.Web.CallsController.send_csv(
        conn,
        scope(conn),
        filters(params),
        tz(conn)
      )

  def history(conn, params),
    do: QPBX.Web.HistoryController.send_csv(conn, scope(conn), params, tz(conn))

  def usage(conn, params) do
    days =
      case Integer.parse(params["days"] || "31") do
        {n, ""} when n in 1..366 -> n
        _ -> 31
      end

    whole_list(conn, Telephony.usage_daily(scope(conn), days))
  end

  defp filters(params), do: Map.take(params, @filters)
  defp tz(conn), do: actor(conn).tenant.timezone
end
