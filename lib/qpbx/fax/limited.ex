defmodule QPBX.Fax.Limited do
  @moduledoc """
  Runs a program that reads files or mail from outside in its own OS process with limits
  (`timeout`, `prlimit`: memory, file size, no new processes), for the fax converters and the
  check of mail. Returns `{output, exit_code}` as `System.cmd/3`.
  """
  @max_file 200 * 1024 * 1024

  # The arguments are a list, never a shell line. Temporary files go to the folder the files
  # are in (the sandboxes write nowhere else); --nproc=1: the app's user already has more
  # processes than that, so the program cannot start any.
  # sobelow_skip ["CI.System"]
  def run(argv, memory, seconds) do
    limits = ["--as=#{memory}", "--fsize=#{@max_file}", "--nproc=1", "--"]

    System.cmd("timeout", ["#{seconds}", "prlimit" | limits] ++ argv,
      stderr_to_stdout: true,
      env: env()
    )
  end

  # Only what a program needs: the app's environment holds its secrets (the master key, the
  # database password, the Erlang cookie), which a program parsing a stranger's file never sees.
  @keep ~w(PATH HOME LANG LC_ALL LC_CTYPE)
  @doc false
  def env do
    for({name, _} <- System.get_env(), name not in @keep, do: {name, nil}) ++
      [{"TMPDIR", QPBX.Storage.temp_dir()}]
  end
end
