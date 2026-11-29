defmodule QPBX.Web.ErrorMessagesTest do
  @moduledoc "Every validation message in the code is listed for translation."
  use ExUnit.Case, async: true
  alias QPBX.Web.CoreComponents

  # add_error(cs, :field, "...") and message: "..." in changesets (alert texts built with
  # #{...} are not validation messages and are left out).
  defp patterns,
    do: [
      ~r/add_error\(\s*[&\w.]+,\s*[:\w.]+,\s*"((?:[^"\\]|\\.)*)"/,
      ~r/\bmessage:\s*"((?:[^"\\]|\\.)*)"/
    ]

  test "QPBX.Web.ErrorMessages lists every message the code writes" do
    listed = MapSet.new(QPBX.Web.ErrorMessages.messages())

    found =
      for file <- Path.wildcard("lib/qpbx/**/*.ex"),
          text = File.read!(file),
          re <- patterns(),
          [_, msg] <- Regex.scan(re, text),
          not String.contains?(msg, "\#{"),
          uniq: true,
          do: msg

    assert found -- MapSet.to_list(listed) == []
  end

  test "they are shown in the user's language, with their bindings" do
    Gettext.with_locale(QPBX.Web.Gettext, "ar", fn ->
      assert CoreComponents.translate_error({"is already in use", []}) == "مستخدم بالفعل"

      assert CoreComponents.translate_error({"clashes with %{code}", [code: "*72"]}) ==
               "يتعارض مع *72"
    end)
  end
end
