defmodule QPBX.Provisioning.Brand do
  @moduledoc """
  A brand of phone (#81): the files its phones ask for, how its phones name themselves, and how
  its configuration is written from `QPBX.Provisioning.Settings`. Brands are listed in
  `QPBX.Provisioning`; adding one is one module (see the README).
  """

  @doc "File names the brand's phones ask for, each with the MAC as its first capture."
  @callback files() :: [Regex.t()]

  @doc """
  What its phones' User-Agent matches; nil for the brand served when no other brand asking for
  the same file name matches (a file name only one brand asks for needs none).
  """
  @callback user_agent() :: Regex.t() | nil

  @doc "The reply's content type."
  @callback content_type() :: String.t()

  @doc """
  The file named `file` (one `files/0` matched) for a device found by
  `QPBX.Core.provisioning_device/1`: most brands serve one file, a Poly two.
  """
  @callback config(device :: map(), base_url :: String.t(), file :: String.t()) :: String.t()
end
