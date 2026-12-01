defmodule QPBX.Telephony.Call.FaxCall do
  @moduledoc """
  A call to a fax box (`%{op: :fax}` from the router), for the call process: answered, the
  sender's T.38 accepted when it asks, our station id set to the number dialled, and `rxfax`
  writes the pages as TIFF into the private temporary folder. When `rxfax` completes (or the
  caller hangs up) the result and FreeSWITCH's `fax_*` variables go to `QPBX.Fax.received/1`,
  once.
  """
  require Logger
  alias QPBX.Storage

  @vars ~w(fax_success fax_result_code fax_result_text fax_document_transferred_pages
           fax_document_total_pages fax_remote_station_id fax_ecm_used fax_transfer_rate)

  @doc "The applications to run and the call's fax state."
  # sobelow_skip ["Traversal.FileModule"]
  # The folder is the configured temporary one; the file name a fresh UUID.
  def start(%{box_id: box, number: number}, s) do
    File.mkdir_p!(Storage.temp_dir())
    path = Path.join(Storage.temp_dir(), "fax-#{Ecto.UUID.generate()}.tif")
    ident = number |> to_string() |> String.replace(~r/[^0-9+]/, "") |> String.slice(0, 20)

    trunk = s.call.trunk_id && QPBX.Telephony.Cache.platform().trunks[s.call.trunk_id]

    apps = [
      {"answer", ""},
      # The trunk's fax settings: T.38 when the sender switches to it (or asked for, mode t38;
      # never with g711), ECM.
      {"set", "fax_enable_t38=#{(trunk && trunk.fax_mode) != "g711"}"},
      {"set", "fax_enable_t38_request=#{(trunk && trunk.fax_mode) == "t38"}"},
      {"set", "fax_use_ecm=#{if trunk, do: trunk.ecm, else: true}"},
      {"set", "fax_ident=#{ident}"},
      {"rxfax", path}
    ]

    Logger.info("call #{s.call.uuid}: receiving a fax for box #{box}")

    {apps,
     %{box_id: box, number: number, path: path, at: System.monotonic_time(:second), done: false}}
  end

  @doc "Hands what arrived to QPBX.Fax (once) and returns the state."
  def finish(%{done: true} = fax, _event, _s), do: fax

  # sobelow_skip ["Traversal.FileModule"]
  # The path is the one start/1 chose.
  def finish(fax, event, s) do
    vars = for v <- @vars, val = event["variable_" <> v], into: %{}, do: {v, val}

    QPBX.Fax.received(%{
      tenant_id: s.tenant_id,
      box_id: fax.box_id,
      path: if(File.exists?(fax.path), do: fax.path),
      caller: s.call.caller,
      number: fax.number,
      call_id: s.call.uuid,
      duration: System.monotonic_time(:second) - fax.at,
      vars: vars
    })

    Logger.info(
      "call #{s.call.uuid}: fax #{vars["fax_result_text"] || "ended"}, #{vars["fax_document_transferred_pages"] || 0} pages"
    )

    %{fax | done: true}
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: fax not handed over: #{Exception.message(e)}")
      %{fax | done: true}
  end
end
