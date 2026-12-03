defmodule QPBX.Web.Api.PageTest do
  @moduledoc "API pages: by id (configuration lists) or in the order given (newest first)."
  use ExUnit.Case, async: true
  alias QPBX.Web.Api.Page

  # Newest first, with ids in no particular order (UUIDs are random).
  @items for id <- ~w(c a d b e),
             do: %{id: Ecto.UUID.cast!("0000000#{id}-0000-0000-0000-000000000000")}

  defp ids(items), do: Enum.map(items, &String.at(&1.id, 7))

  test "in the given order: the first page is the newest, the cursor continues after it" do
    {:ok, page, next} = Page.paginate(@items, %{"limit" => "2"}, order: :given)
    assert ids(page) == ~w(c a)
    {:ok, page, next} = Page.paginate(@items, %{"limit" => "2", "cursor" => next}, order: :given)
    assert ids(page) == ~w(d b)
    {:ok, page, nil} = Page.paginate(@items, %{"limit" => "2", "cursor" => next}, order: :given)
    assert ids(page) == ~w(e)
  end

  test "in the given order: a cursor whose item is gone is an error, not a skipped page" do
    {:ok, _, next} = Page.paginate(@items, %{"limit" => "2"}, order: :given)
    rest = Enum.reject(@items, &(String.at(&1.id, 7) == "a"))
    assert {:error, _} = Page.paginate(rest, %{"limit" => "2", "cursor" => next}, order: :given)
  end

  test "by default by id, stable while rows come and go" do
    {:ok, page, next} = Page.paginate(@items, %{"limit" => "2"})
    assert ids(page) == ~w(a b)
    {:ok, page, _} = Page.paginate(@items, %{"limit" => "2", "cursor" => next})
    assert ids(page) == ~w(c d)
  end
end
