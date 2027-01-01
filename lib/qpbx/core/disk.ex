defmodule QPBX.Core.Disk do
  @moduledoc "How full a disk is."

  @doc "The free part of the disk that `path` is on, in percent."
  @spec free_percent(String.t()) :: {:ok, non_neg_integer()} | {:error, String.t()}
  def free_percent(path) do
    case System.cmd("df", ["-P", "-k", path], stderr_to_stdout: true) do
      {out, 0} -> parse_df(out)
      {out, _} -> {:error, String.trim(out)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc false
  def parse_df(out) do
    with [_header, line | _] <- String.split(out, "\n", trim: true),
         [_fs, total, _used, avail | _] <- String.split(line),
         {total, ""} when total > 0 <- Integer.parse(total),
         {avail, ""} <- Integer.parse(avail) do
      {:ok, div(avail * 100, total)}
    else
      _ -> {:error, "cannot parse df output"}
    end
  end
end
