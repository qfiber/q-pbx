defmodule QPBX.Notify.AlertText do
  @moduledoc """
  An alert's words in each reader's language. A source gives its title and message as
  untranslated sentences with values (`{msgid, bindings}`, the sentence marked with
  `dgettext_noop("alerts", ...)` so the translators see it); `put/3` fills in the English
  `title` and `message` (what webhooks, the API and Alertmanager read) and keeps the sentences
  in `data.i18n`. `localize/2` gives the title and message in a language: translated with each
  value isolated (Unicode FSI/PDI) so a number, a name or an address keeps its own direction
  inside an Arabic sentence; an alert without sentences (raised before, or by hand) keeps its
  English words.
  """

  @fsi "\u2068"
  @pdi "\u2069"

  @doc """
  The alert's attributes with its English `title` and `message` and `data.i18n`. `message` is
  one `{msgid, bindings}` or a list of them (joined with a space); a plain string in the list is
  kept as it is (not translated): "\n" breaks the line, "\n\n" starts a paragraph, anything else
  is a value such as a list of names.
  """
  def put(attrs, {_, _} = title, message) do
    parts = List.wrap(message)
    i18n = %{"title" => pack(title), "message" => Enum.map(parts, &pack/1)}

    attrs
    |> Map.put(:title, english(title))
    |> Map.put(:message, join(parts, &english/1))
    |> Map.update(:data, %{i18n: i18n}, &Map.put(&1 || %{}, :i18n, i18n))
  end

  @doc "`{title, message}` in `locale`."
  def localize(%{data: %{"i18n" => %{"title" => t, "message" => m}}} = alert, locale) do
    Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
      {translate(t), join(List.wrap(m), &translate/1)}
    end)
  rescue
    # A sentence or a value that no longer fits: the English words.
    _ -> {alert.title, alert.message}
  end

  # Just raised (not read back from the database): atom keys.
  def localize(%{data: %{i18n: i18n}} = alert, locale),
    do: localize(%{alert | data: %{"i18n" => stringify(i18n)}}, locale)

  def localize(alert, _locale), do: {alert.title, alert.message}

  defp stringify(%{} = m), do: Map.new(m, fn {k, v} -> {to_string(k), stringify(v)} end)
  defp stringify(l) when is_list(l), do: Enum.map(l, &stringify/1)
  defp stringify(v), do: v

  defp join(parts, word),
    do:
      parts
      |> Enum.map_join(" ", word)
      |> String.replace(~r/ *(\n+) */, "\\1")
      |> String.trim()

  defp pack(text) when is_binary(text), do: text

  defp pack({msgid, bindings}),
    do: %{"id" => msgid, "b" => Map.new(bindings, fn {k, v} -> {to_string(k), to_string(v)} end)}

  defp english(text) when is_binary(text), do: text

  defp english({msgid, bindings}) do
    Enum.reduce(bindings, msgid, fn {k, v}, acc ->
      String.replace(acc, "%{#{k}}", to_string(v))
    end)
  end

  defp translate(text) when is_binary(text), do: text

  defp translate(%{"id" => id, "b" => b}) do
    bindings = Map.new(b, fn {k, v} -> {String.to_existing_atom(k), @fsi <> v <> @pdi} end)
    Gettext.dgettext(QPBX.Notify.Gettext, "alerts", id, bindings)
  end
end
