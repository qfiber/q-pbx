defmodule QPBX.Integrations.Crm.HubSpot do
  @moduledoc """
  HubSpot (`QPBX.Integrations.Crm.Adapter`), with a service key the company made in HubSpot
  (Settings > Integrations > Service Keys) as a bearer token. Contacts are found by HubSpot's
  calculated phone and mobile properties, which hold the national number without the country
  code; calls are logged as call engagements (association 194: call to contact). Every request
  goes through `OutboundHTTP` to `https://api.hubapi.com` (tests point `:base` elsewhere).
  """
  @behaviour QPBX.Integrations.Crm.Adapter

  alias QPBX.Core.Countries
  alias QPBX.Integrations.OutboundHTTP

  @phones ~w(hs_searchable_calculated_phone_number hs_searchable_calculated_mobile_number)
  @status %{"answered" => "COMPLETED", "busy" => "BUSY", "no_answer" => "NO_ANSWER"}

  @impl true
  def check(token) do
    with {:ok, _} <- request(:get, token, "/crm/v3/objects/contacts?limit=1"), do: :ok
  end

  @impl true
  def find_contact(token, number) do
    body = %{
      filterGroups:
        for(
          p <- @phones,
          do: %{filters: [%{propertyName: p, operator: "IN", values: national(number)}]}
        ),
      properties: ["hs_object_id"],
      limit: 1
    }

    with {:ok, %{"results" => results}} <-
           request(:post, token, "/crm/v3/objects/contacts/search", body) do
      {:ok, Enum.find_value(results, & &1["id"])}
    end
  end

  @impl true
  def log_call(token, call, contact) do
    {from, to} =
      if call.direction == "inbound",
        do: {call.number, call.our_number},
        else: {call.our_number, call.number}

    body = %{
      properties: %{
        hs_timestamp: call.started_at,
        hs_call_direction: String.upcase(call.direction),
        hs_call_duration: Integer.to_string(call.seconds * 1000),
        hs_call_from_number: from,
        hs_call_to_number: to,
        hs_call_status: Map.get(@status, call.result, "FAILED"),
        hs_call_body: ~s(<a href="#{call.link}">#{call.link}</a>)
      },
      associations:
        for(
          id <- List.wrap(contact),
          do: %{
            to: %{id: id},
            types: [%{associationCategory: "HUBSPOT_DEFINED", associationTypeId: 194}]
          }
        )
    }

    with {:ok, %{"id" => id}} <- request(:post, token, "/crm/v3/objects/calls", body),
         do: {:ok, to_string(id)}
  end

  @doc """
  The national numbers HubSpot may hold for an E.164 number: one for a country Q-PBX lists,
  else the number without its first one, two or three digits (calling codes are that long).
  """
  def national(number) do
    case Countries.split(number) do
      {_, national} -> [national]
      nil -> for n <- 1..3, do: String.slice(String.trim_leading(number, "+"), n..-1//1)
    end
  end

  defp request(method, token, path, body \\ nil) do
    headers = [{"authorization", "Bearer " <> token}, {"content-type", "application/json"}]
    opts = [headers: headers, body: body && Jason.encode!(body)]

    case OutboundHTTP.request(method, base() <> path, opts) do
      {:ok, %{status: s, body: b}} when s in 200..299 ->
        decode(b)

      {:ok, %{status: s, body: b}} when s in [401, 403] ->
        {:error, {:unauthorized, message(s, b)}}

      {:ok, %{status: s, body: b}} when s == 429 or s >= 500 ->
        {:error, message(s, b)}

      {:ok, %{status: s, body: b}} ->
        {:error, {:refused, message(s, b)}}

      {:error, reason} ->
        {:error, "no answer: #{inspect(reason)}"}
    end
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, %{} = map} -> {:ok, map}
      _ -> {:error, "HubSpot sent something that is not JSON"}
    end
  end

  defp message(status, body) do
    case Jason.decode(body) do
      {:ok, %{"message" => m}} when is_binary(m) -> "HTTP #{status}: #{String.slice(m, 0, 300)}"
      _ -> "HTTP #{status}"
    end
  end

  defp base, do: Application.get_env(:qpbx, __MODULE__, [])[:base] || "https://api.hubapi.com"
end
