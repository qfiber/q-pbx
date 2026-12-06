defmodule QPBX.Firewall.Helper do
  @moduledoc """
  Client for `qpbx-fwd`. The adapter is configured with `config :qpbx, QPBX.Firewall,
  helper: module`: `QPBX.Firewall.Helper.Socket` in production, a fake in tests, and
  `QPBX.Firewall.Helper.Noop` where no helper runs (development).

  A target is `:local` (this server's helper) or the address of another server of the cell,
  whose helper is reached over SSH (`QPBX.Firewall.Helper.Remote`).
  """
  @typedoc "A set, its addresses, and seconds until the kernel drops an address (block sets only)."
  @type request :: {String.t(), [String.t()], %{String.t() => pos_integer()}}
  @type target :: :local | String.t()

  @doc "Replaces each set; one result per request, in order."
  @callback replace_all(target(), [request()]) :: [{String.t(), :ok | {:error, term()}}]

  def replace_all(target, requests), do: adapter().replace_all(target, requests)

  @doc false
  # The one JSON line `qpbx-fwd` takes for a request.
  def line({set, addresses, timeouts}) when timeouts == %{},
    do: [Jason.encode!(%{op: "replace", set: set, addresses: addresses}), "\n"]

  def line({set, addresses, timeouts}),
    do: [
      Jason.encode!(%{op: "replace", set: set, addresses: addresses, timeouts: timeouts}),
      "\n"
    ]

  @doc false
  # Its answer line.
  def reply(line) do
    case Jason.decode(line) do
      {:ok, %{"ok" => true}} -> :ok
      {:ok, %{"error" => error}} -> {:error, error}
      _ -> {:error, :bad_response}
    end
  end

  defp adapter,
    do: Application.get_env(:qpbx, QPBX.Firewall, [])[:helper] || QPBX.Firewall.Helper.Noop
end

defmodule QPBX.Firewall.Helper.Noop do
  @moduledoc "No helper: changes are only logged (development without nftables)."
  @behaviour QPBX.Firewall.Helper
  require Logger

  @impl true
  def replace_all(target, requests) do
    for {set, addresses, _} <- requests do
      Logger.debug("firewall (noop): #{inspect(target)} #{set} <- #{length(addresses)} entries")
      {set, :ok}
    end
  end
end

defmodule QPBX.Firewall.Helper.Socket do
  @moduledoc """
  Talks to `qpbx-fwd` over its Unix socket: one JSON line out, one back; another server's
  helper over SSH (`QPBX.Firewall.Helper.Remote`).
  """
  @behaviour QPBX.Firewall.Helper
  alias QPBX.Firewall.Helper

  @timeout 10_000

  @impl true
  def replace_all(:local, requests), do: for(r <- requests, do: {elem(r, 0), request(r)})
  def replace_all(host, requests), do: Helper.Remote.replace_all(host, requests)

  defp request(r) do
    path = Application.get_env(:qpbx, QPBX.Firewall, [])[:socket] || "/run/qpbx-fwd/fwd.sock"

    with {:ok, sock} <-
           :gen_tcp.connect(
             {:local, path},
             0,
             [:binary, active: false, packet: :line, buffer: 65_536],
             @timeout
           ) do
      try do
        with :ok <- :gen_tcp.send(sock, Helper.line(r)),
             {:ok, line} <- :gen_tcp.recv(sock, 0, @timeout),
             do: Helper.reply(line)
      after
        :gen_tcp.close(sock)
      end
    end
  end
end
