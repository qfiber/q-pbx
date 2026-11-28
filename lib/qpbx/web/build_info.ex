defmodule QPBX.Web.BuildInfo do
  @moduledoc """
  The commit this server was built from, shown in the portal's footer and linked to it on
  GitHub (no release numbers yet). Packages set `QPBX_REVISION` when they build
  (`packaging/app/build-in-container.sh`: the short commit, "-modified" for uncommitted
  changes); a development build asks git; otherwise "dev".
  """

  @env System.get_env("QPBX_REVISION")
  @revision @env ||
              (try do
                 case System.cmd("git", ["rev-parse", "--short=7", "HEAD"],
                        stderr_to_stdout: true
                      ) do
                   {sha, 0} -> String.trim(sha)
                   _ -> "dev"
                 end
               rescue
                 # No git installed (a build container without QPBX_REVISION).
                 ErlangError -> "dev"
               end)

  # Rebuilt when the variable changes.
  def __mix_recompile__?, do: System.get_env("QPBX_REVISION") != @env

  @doc ~s(The short commit, e.g. "06fb918" or "06fb918-modified"; "dev" when unknown.)
  def revision, do: @revision

  @doc "The commit's page on GitHub, or nil when there is no commit."
  def commit_url do
    case Regex.run(~r/\A[0-9a-f]{7,40}/, @revision) do
      [sha] -> "https://github.com/qfiber/q-pbx/commit/" <> sha
      _ -> nil
    end
  end
end
