defmodule QPBX.Directory.Answer do
  @moduledoc """
  A cell's answer to a question of the directory (`QPBX.Directory.Questions`), read as untrusted: of the shape and size
  asked for, or `{:error, text}` as a whole. Its texts are cut and made one line.
  """
  alias QPBX.Directory.{Cells, DayAnswer, History}

  @unexpected {:error, "unexpected answer"}
  # Ten times the devices a cell is made for (docs/CLUSTER.md: 1,000), were each a company's only one.
  @most_rows 10_000
  # At most 500 bytes a row; a health answer is a few hundred.
  @most_bytes %{
    "companies" => 5_000_000,
    "calls" => 5_000_000,
    "days" => 10_000_000,
    # A hundred rows with their texts in every language.
    "alerts" => 2_000_000,
    "audit" => 1_000_000,
    "health" => 64_000
  }
  @most_failing 50
  @highest 1_000_000_000
  @directions ~w(inbound outbound internal)

  @doc "The largest body taken for a question."
  @spec most_bytes(String.t()) :: pos_integer()
  def most_bytes(question), do: Map.get(@most_bytes, question, 64_000)

  @doc "Its rows (`companies`, `calls`), its alerts or audit entries, its health or its companies' days for billing."
  @spec read(String.t(), map(), map()) :: {:ok, [map()] | map()} | {:error, String.t()}
  def read("companies", answer, params) do
    with {:ok, rows} <- rows(answer["companies"], &company(&1, params)),
         do: {:ok, Enum.uniq_by(rows, & &1.id)}
  end

  def read("calls", answer, params), do: rows(answer["calls"], &call(&1, params))
  def read("health", answer, _params), do: health(answer)

  def read("days", answer, params),
    do: with(:error <- DayAnswer.read(answer, params), do: @unexpected)

  def read(question, answer, params) when question in ~w(alerts audit),
    do: with(:error <- History.rows(question, answer, params), do: @unexpected)

  def read(_question, _answer, _params), do: @unexpected

  defp rows(rows, read) when is_list(rows) and length(rows) <= @most_rows do
    rows = Enum.map(rows, read)
    if nil in rows, do: @unexpected, else: {:ok, rows}
  end

  defp rows(_, _read), do: @unexpected

  # nil: not a company, or not one it was asked for.
  defp company(
         %{
           "id" => id,
           "name" => name,
           "sip_domain" => domain,
           "reseller_id" => reseller,
           "suspended" => suspended,
           "extensions" => extensions,
           "numbers" => numbers
         } = row,
         params
       )
       when is_binary(name) and is_binary(domain) and is_boolean(suspended) and
              extensions in 0..@highest and numbers in 0..@highest do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, reseller} <- if(reseller, do: Ecto.UUID.cast(reseller), else: {:ok, nil}),
         true <- Map.get(params, :reseller, reseller) == reseller do
      %{
        id: id,
        name: Cells.line(name),
        sip_domain: Cells.line(domain),
        reseller_id: reseller,
        plan: Cells.line(row["plan"]),
        suspended: suspended,
        extensions: extensions,
        numbers: numbers
      }
    else
      _ -> nil
    end
  end

  defp company(_row, _params), do: nil

  defp call(%{"company" => company, "answered" => answered, "started_at" => at} = row, _params)
       when is_binary(company) and is_boolean(answered) and is_binary(at) do
    # A year that every time zone and date format can show.
    case {DateTime.from_iso8601(at), row["direction"]} do
      {{:ok, %{year: year} = at, _}, direction}
      when year in 2000..2999 and direction in [nil | @directions] ->
        %{
          company: Cells.line(company),
          from: Cells.line(row["from"]),
          to: Cells.line(row["to"]),
          direction: direction,
          answered: answered,
          started_at: at,
          emergency: row["emergency"] == true,
          recording: row["recording"] == true
        }

      _ ->
        nil
    end
  end

  defp call(_row, _params), do: nil

  defp health(%{"status" => status, "failing" => failing, "release" => release, "calls" => calls})
       when status in ~w(ok degraded down) and is_list(failing) and
              length(failing) <= @most_failing and is_binary(release) and calls in 0..@highest do
    if Enum.all?(failing, &is_binary/1),
      do:
        {:ok,
         %{
           status: status,
           failing: Enum.map(failing, &Cells.line/1),
           release: Cells.line(release),
           calls: calls
         }},
      else: @unexpected
  end

  defp health(_), do: @unexpected
end
