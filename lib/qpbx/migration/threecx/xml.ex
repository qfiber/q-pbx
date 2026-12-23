defmodule QPBX.Migration.ThreeCX.Xml do
  @moduledoc """
  An XML text as plain maps, `%{tag, attrs, text, nodes}` (names as strings, no atoms made from
  the file, entities refused), and the few lookups the 3CX parser needs.
  """

  @doc "`{:ok, root}` or `{:error, :bad_xml}`."
  def parse(binary) do
    opts = [
      :disallow_entities,
      external_entities: :none,
      event_state: [node("", [])],
      event_fun: &event/3
    ]

    case :xmerl_sax_parser.stream(binary, opts) do
      {:ok, [%{nodes: [root]}], _rest} -> {:ok, root}
      _ -> {:error, :bad_xml}
    end
  end

  defp event({:startElement, _, name, _, attrs}, _loc, stack),
    do: [node(to_string(name), attrs) | stack]

  defp event({:characters, text}, _loc, [n | stack]), do: [%{n | text: [n.text | text]} | stack]

  defp event({:endElement, _, _, _}, _loc, [n, parent | stack]) do
    done = %{n | text: n.text |> to_string() |> String.trim(), nodes: Enum.reverse(n.nodes)}
    [%{parent | nodes: [done | parent.nodes]} | stack]
  end

  defp event(_other, _loc, stack), do: stack

  defp node(tag, attrs) do
    %{
      tag: tag,
      attrs: Map.new(attrs, fn {_, _, k, v} -> {to_string(k), to_string(v)} end),
      text: [],
      nodes: []
    }
  end

  @doc "The elements at `path` (tags) under `node`."
  def all(nil, _path), do: []
  def all(node, []), do: [node]

  def all(node, [tag | rest]),
    do: node.nodes |> Enum.filter(&(&1.tag == tag)) |> Enum.flat_map(&all(&1, rest))

  @doc "The first element at `path`, or nil."
  def first(node, path), do: node |> all(path) |> List.first()

  @doc "The text at `path`; nil when absent or empty."
  def text(node, path) do
    case first(node, path) do
      %{text: t} when t != "" -> t
      _ -> nil
    end
  end
end
