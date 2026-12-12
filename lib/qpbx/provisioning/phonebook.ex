defmodule QPBX.Provisioning.Phonebook do
  @moduledoc """
  The company phonebook as a Grandstream XML phonebook (#50, Grandstream's "XML Phonebook
  Guide": `<AddressBook>`, a `<Contact>` each with `<FirstName>`, `<Company>`, `<Phone>` with
  `<phonenumber>` and `<accountindex>`, and `<Group>` naming a `<pbgroup>`). Two groups: the
  phonebook's contacts, then the extensions. Numbers are shown the national way of the
  company's numbering (what its phones dial). Values are XML-escaped.
  """
  alias QPBX.Core.Numbers

  @groups %{"ar" => {"جهات الاتصال", "الخطوط الداخلية"}}

  @doc "The XML for a tenant's `contacts` and `extensions`, in `locale` (`rule`: its numbering)."
  @spec xml([map()], [map()], map(), String.t() | nil) :: String.t()
  def xml(contacts, extensions, rule, locale) do
    {book, internal} = Map.get(@groups, locale, {"Contacts", "Extensions"})

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<AddressBook>\n<version>1</version>\n),
      group(1, book),
      group(2, internal),
      for(
        c <- contacts,
        c.numbers != [],
        do: contact(c.name, c.company, Enum.map(c.numbers, &Numbers.display(&1, rule)), 1)
      ),
      for(e <- extensions, do: contact(e.name || e.number, nil, [e.number], 2)),
      "</AddressBook>\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp group(id, name), do: ["<pbgroup><id>#{id}</id><name>", escape(name), "</name></pbgroup>\n"]

  defp contact(name, company, numbers, group) do
    [
      "<Contact><FirstName>",
      escape(name),
      "</FirstName>",
      if(company, do: ["<Company>", escape(company), "</Company>"], else: []),
      for(
        n <- numbers,
        do: [
          ~s(<Phone type="Work"><phonenumber>),
          escape(n),
          "</phonenumber><accountindex>0</accountindex></Phone>"
        ]
      ),
      "<Group>#{group}</Group></Contact>\n"
    ]
  end

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
end
