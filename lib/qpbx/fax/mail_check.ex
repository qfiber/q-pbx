defmodule QPBX.Fax.MailCheck do
  @moduledoc """
  Who really sent an email, and the documents in it (`QPBX.Fax.ByMail`). The adapter is set with
  `config :qpbx, QPBX.Fax, mail_check: ...`; production uses `QPBX.Fax.MailCheck.Script`, tests
  a fake.
  """

  @typedoc """
  `from` (the address in From), `message_id`, `spf` (the envelope proves From's domain, not who in it),
  `automatic` (nobody wrote it: a bounce, a vacation reply, a list), `dkim_to` (the To and Cc addresses a signature of From's domain covers, or nil), `temporary`
  (a DNS lookup failed on the way), `files` (`{name, bytes}`; none when nothing is proven) and
  `other` (names of attachments that cannot be faxed).
  """
  @type result :: %{
          from: String.t(),
          message_id: String.t(),
          spf: boolean(),
          dkim_to: [String.t()] | nil,
          temporary: boolean(),
          automatic: boolean(),
          files: [{String.t(), binary()}],
          other: [String.t()]
        }

  @doc "`{:error, {:refused, text}}`: not a message to take; any other error: the check failed."
  @callback check(
              message :: binary(),
              ip :: String.t(),
              helo :: String.t(),
              envelope :: String.t()
            ) ::
              {:ok, result()} | {:error, {:refused, String.t()} | term()}

  def check(message, ip, helo, envelope), do: impl().check(message, ip, helo, envelope)

  defp impl, do: Application.get_env(:qpbx, QPBX.Fax, [])[:mail_check] || __MODULE__.Script
end

defmodule QPBX.Fax.MailCheck.Script do
  @moduledoc """
  The real check: `priv/fax/mail_check.py` (Debian's `python3-dkim`, `python3-spf` and
  `python3-publicsuffix2`) in its own limited process, so a hostile message cannot take the app
  down. On a server it runs from `/usr/lib/qpbx/` (the package puts a copy there), the path that
  puts it in its own AppArmor sandbox (`qpbx-mailcheck`): DNS, and of the app's files only the
  message.
  """
  @behaviour QPBX.Fax.MailCheck
  alias QPBX.Fax.Limited

  # Postfix waits 180 seconds for our answer.
  @seconds 60
  @memory 512 * 1024 * 1024

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  # The paths are ours (the private temporary folder and a fresh UUID).
  def check(message, ip, helo, envelope) do
    # A folder of its own: the sandbox does not let the app list the one around it.
    dir = Path.join(QPBX.Storage.temp_dir(), "mail-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "mail")
    out = Path.join(dir, "out.json")

    try do
      File.write!(path, message)

      case Limited.run([script(), path, out, ip, helo, envelope], @memory, @seconds) do
        {_, 0} -> out |> File.read!() |> Jason.decode!() |> result(dir)
        {text, code} -> {:error, {:mail_check, code, String.slice(text, 0, 300)}}
      end
    after
      File.rm_rf(dir)
    end
  end

  defp script,
    do:
      Application.get_env(:qpbx, QPBX.Fax, [])[:mail_check_script] ||
        Application.app_dir(:qpbx, "priv/fax/mail_check.py")

  defp result(%{"refused" => text}, _dir), do: {:error, {:refused, text}}

  # sobelow_skip ["Traversal.FileModule"]
  # Only files in its own folder: the checker parses a stranger's mail, so its answer is not
  # trusted to name any other file.
  defp result(r, dir) do
    found = for %{"path" => p, "name" => n} <- r["files"], do: {n, p}

    if Enum.all?(found, fn {_, p} -> ours?(p, dir) end),
      do: read(r, for({n, p} <- found, do: {n, File.read!(p)})),
      else: {:error, {:mail_check, 1, "named a file outside its folder"}}
  end

  defp ours?(path, dir) do
    Path.dirname(Path.expand(path)) == Path.expand(dir) and
      match?({:ok, %{type: :regular}}, File.lstat(path))
  end

  defp read(r, files) do
    {:ok,
     %{
       from: r["from"],
       message_id: r["message_id"],
       spf: r["spf"],
       dkim_to: r["dkim_to"],
       temporary: r["temporary"],
       automatic: r["automatic"],
       files: files,
       other: r["other"]
     }}
  end
end
