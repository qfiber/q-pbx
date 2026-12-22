defmodule QPBX.Integrations.Crm.Adapter do
  @moduledoc """
  What a CRM adapter does. An error `{:unauthorized, message}` means the key no longer works (the
  connection pauses), `{:refused, message}` that the CRM will not take this one request (not
  tried again); any other error is tried again later.
  """

  @typedoc "An outside call, as `QPBX.Integrations.Crm` builds it."
  @type call :: %{
          direction: String.t(),
          number: String.t(),
          our_number: String.t() | nil,
          started_at: String.t(),
          seconds: non_neg_integer(),
          result: String.t(),
          link: String.t()
        }

  @type error :: {:unauthorized, String.t()} | {:refused, String.t()} | String.t()

  @doc "Whether the key works."
  @callback check(token :: String.t()) :: :ok | {:error, error()}

  @doc "The contact with this E.164 number, or nil."
  @callback find_contact(token :: String.t(), number :: String.t()) ::
              {:ok, String.t() | nil} | {:error, error()}

  @doc "Logs the call, on the contact when there is one: the CRM's id for it."
  @callback log_call(token :: String.t(), call(), contact :: String.t() | nil) ::
              {:ok, String.t()} | {:error, error()}
end
