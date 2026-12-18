defmodule QPBX.Provisioning.Phonebook do
  @moduledoc """
  The company phonebook (#50) as a Grandstream XML phonebook (Grandstream's "XML Phonebook
  Guide": `<AddressBook>`, a `<Contact>` each with `<FirstName>`, `<Company>`, `<Phone>` with
  `<phonenumber>` and `<accountindex>`, and `<Group>` naming a `<pbgroup>`). Two groups: the
  phonebook's contacts, then the extensions. Numbers are shown the national way of the
  company's numbering (what its phones dial). Values are XML-escaped. For Yealink phones (#82)
  the same entries as Yealink's remote phonebook (its administrator guide V86.60:
  `<YealinkIPPhoneDirectory>`, a `<DirectoryEntry>` each with `<Name>` and a `<Telephone>` per
  number), contacts first, without groups; for Poly phones (#84) their contact directory
  (`<directory><item_list>`, an `<item>` per number with `<fn>` and `<ct>`); for Cisco MPP phones
  (#85) Cisco's XML directory (`<CiscoIPPhoneDirectory>`, a `<DirectoryEntry>` per number); for
  Snom phones (#86) Snom's remote directory (`<tbook>` 2.0, a `<contact>` each).
  """
  alias QPBX.Core
  alias QPBX.Core.{Numbers, Scope}
  alias QPBX.Provisioning.Settings

  @doc "A tenant's phonebook in `format`, from its contacts, extensions and numbering."
  @spec of_tenant(:grandstream | :yealink | :poly | :cisco | :snom, map()) :: String.t()
  def of_tenant(format, t) do
    scope = %Scope{kind: :tenant, tenant_id: t.id}

    xml(
      format,
      Core.list_contacts(scope),
      Core.list_extensions(scope),
      Core.number_rule(scope)
    )
  end

  @doc """
  The XML for a tenant's `contacts` and `extensions` in `format` (`:grandstream` or `:yealink`),
  (`rule`: its numbering).
  """
  @spec xml(:grandstream | :yealink | :poly | :cisco | :snom, [map()], [map()], map()) ::
          String.t()
  def xml(format, contacts, extensions, rule) do
    {book, internal} = {"Contacts", "Extensions"}

    entries =
      for(
        c <- contacts,
        c.numbers != [],
        do: {c.name, c.company, Enum.map(c.numbers, &Numbers.display(&1, rule)), 1}
      ) ++ for(e <- extensions, do: {e.name || e.number, nil, [e.number], 2})

    format |> write(entries, book, internal) |> IO.iodata_to_binary()
  end

  defp write(:grandstream, entries, book, internal) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<AddressBook>\n<version>1</version>\n),
      group(1, book),
      group(2, internal),
      for({name, company, numbers, g} <- entries, do: contact(name, company, numbers, g)),
      "</AddressBook>\n"
    ]
  end

  # Yealink's remote phonebook: an entry each, its numbers as `Telephone`s (no groups: those
  # need a menu file of their own).
  defp write(:yealink, entries, _book, _internal) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<YealinkIPPhoneDirectory>\n),
      for {name, _company, numbers, _g} <- entries do
        [
          "<DirectoryEntry><Name>",
          Settings.xml_escape(name),
          "</Name>",
          for(n <- numbers, do: ["<Telephone>", Settings.xml_escape(n), "</Telephone>"]),
          "</DirectoryEntry>\n"
        ]
      end,
      "</YealinkIPPhoneDirectory>\n"
    ]
  end

  # Snom's remote XML directory (`<tbook>` version 2.0): a contact each, extensions typed so.
  defp write(:snom, entries, _book, _internal) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<tbook e="2" version="2.0" complete="true">\n),
      for {name, company, numbers, g} <- entries do
        type = if g == 2, do: "extension", else: "business"

        [
          ~s(<contact fav="false" vip="false" blocked="false"><first_name>),
          Settings.xml_escape(name),
          "</first_name><last_name></last_name><organization>",
          Settings.xml_escape(company || ""),
          "</organization><numbers>",
          for(
            n <- numbers,
            do: [
              ~s(<number no="),
              Settings.xml_escape(n),
              ~s(" type="),
              type,
              ~s(" outgoing_id="0"/>)
            ]
          ),
          "</numbers></contact>\n"
        ]
      end,
      "</tbook>\n"
    ]
  end

  # Cisco's XML directory (its XML services' `<CiscoIPPhoneDirectory>`): an entry per number.
  defp write(:cisco, entries, _book, _internal) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<CiscoIPPhoneDirectory>\n),
      "<Title>Phonebook</Title>\n<Prompt>Select a number</Prompt>\n",
      for {name, _company, numbers, _g} <- entries, n <- numbers do
        [
          "<DirectoryEntry><Name>",
          Settings.xml_escape(name),
          "</Name><Telephone>",
          Settings.xml_escape(n),
          "</Telephone></DirectoryEntry>\n"
        ]
      end,
      "</CiscoIPPhoneDirectory>\n"
    ]
  end

  # A Poly's contact directory (`<mac>-directory.xml`): an item per number, the name in `fn`.
  defp write(:poly, entries, _book, _internal) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<directory>\n<item_list>\n),
      for {name, _company, numbers, _g} <- entries, n <- numbers do
        [
          "<item><fn>",
          Settings.xml_escape(name),
          "</fn><ct>",
          Settings.xml_escape(n),
          "</ct></item>\n"
        ]
      end,
      "</item_list>\n</directory>\n"
    ]
  end

  defp group(id, name),
    do: ["<pbgroup><id>#{id}</id><name>", Settings.xml_escape(name), "</name></pbgroup>\n"]

  defp contact(name, company, numbers, group) do
    [
      "<Contact><FirstName>",
      Settings.xml_escape(name),
      "</FirstName>",
      if(company, do: ["<Company>", Settings.xml_escape(company), "</Company>"], else: []),
      for(
        n <- numbers,
        do: [
          ~s(<Phone type="Work"><phonenumber>),
          Settings.xml_escape(n),
          "</phonenumber><accountindex>0</accountindex></Phone>"
        ]
      ),
      "<Group>#{group}</Group></Contact>\n"
    ]
  end
end
