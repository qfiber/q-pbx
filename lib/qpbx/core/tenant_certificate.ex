defmodule QPBX.Core.TenantCertificate do
  @moduledoc """
  A tenant SIP domain's certificate as the server's certificate script
  (`qpbx-acme-tenants`, per_host mode) left it in `<tenants_dir>/<domain>/`: issued
  (`fullchain.pem`), waiting for its DNS record (`waiting`, rewritten every 5 minutes) or refused
  by Let's Encrypt (`failed`, tried again after an hour). A status file not rewritten for a while
  belongs to a domain the script no longer looks at, and counts as nothing.
  """

  @waiting_fresh 15 * 60
  @failed_fresh 90 * 60

  @type state :: :none | :issued | :pending | {:waiting, String.t()} | {:failed, String.t()}

  @doc "The domain's state; `:none` when tenant certificates are not issued on this server."
  @spec state(String.t(), String.t() | nil) :: state()
  def state(domain, dir \\ dir())
  def state(_domain, nil), do: :none

  def state(domain, dir) do
    d = Path.join(dir, domain)

    cond do
      File.regular?(Path.join(d, "fullchain.pem")) -> :issued
      text = fresh(d, "waiting", @waiting_fresh) -> {:waiting, text}
      text = fresh(d, "failed", @failed_fresh) -> {:failed, text}
      true -> :pending
    end
  end

  @doc "Whether this server gets certificates for addresses that its own does not cover (not a lab's self-signed one)."
  @spec issues?() :: boolean()
  def issues?, do: config()[:mode] in ~w(per_host wildcard external)

  @doc "The configured folder of tenant certificates, or nil."
  def dir,
    do: config()[:tenants_dir]

  defp config, do: Application.get_env(:qpbx, QPBX.Web.Health, [])[:certificate] || []

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the domain is a tenant's SIP domain.
  defp fresh(d, name, max_age) do
    path = Path.join(d, name)

    with {:ok, %{mtime: mtime}} <- File.stat(path, time: :posix),
         true <- System.os_time(:second) - mtime < max_age,
         {:ok, text} <- File.read(path),
         text when text != "" <- String.trim(text) do
      text
    else
      _ -> nil
    end
  end
end
