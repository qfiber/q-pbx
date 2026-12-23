defmodule QPBX.Migration.ThreeCX.Parse do
  @moduledoc """
  Turns a 3CX version 20 backup (`QPBX.Migration.ThreeCX.Backup`) into the model the import steps
  read (`QPBX.Migration.Import`; its keys as `QPBX.Migration.FreePBX.Parse` documents them),
  `source` "3CX". Here: extensions with their "Available" status' forwarding, voicemail and
  phones, contacts, blocked numbers, recordings and hold music; routing in `ParseRouting`.

  3CX's stock recordings (`@stock`) are its own: never imported.
  """
  alias QPBX.Migration.ThreeCX.{ParseRouting, Xml}

  @stock ~w(onhold.wav Empty.wav OfficeClosed.wav USProgresstone.wav)

  def parse(backup, number_rule) do
    tenant = Xml.first(backup.root, ["Tenants", "Tenant"])
    dns = tenant |> Xml.first(["DN"]) |> then(&((&1 && &1.nodes) || []))
    company = company_music(backup)
    {extensions, off} = Enum.split_with(users(dns), &(Xml.text(&1, ["Enabled"]) != "False"))

    routing =
      ParseRouting.parse(tenant, dns, number_rule, fn file ->
        file = recording(file)
        if file != company, do: file
      end)

    classes = for %{music: f} when f != nil <- routing.queues, uniq: true, do: f

    Map.merge(
      %{
        source: "3CX",
        extensions: Enum.map(extensions, &extension/1),
        mailboxes: Map.new(extensions, &{number(&1), mailbox(&1)}),
        greetings: Map.new(backup.greetings, fn {ext, wav} -> {{ext, "unavailable"}, wav} end),
        contacts: contacts(tenant),
        blocked: Enum.filter(blocked(tenant), &plain?(&1.number)),
        recordings:
          Map.new(backup.prompts, fn {f, wav} -> {f, %{name: Path.rootname(f), audio: wav}} end),
        keep_recordings: Enum.sort(Map.keys(backup.prompts) -- [company | classes ++ @stock]),
        music: music([{"default", company} | Enum.map(classes, &{&1, &1})], backup.prompts),
        announcements: [],
        conferences: [],
        daynight: [],
        parking: nil,
        left: left(tenant, off)
      },
      routing
    )
  end

  @doc "A DN's number."
  def number(dn), do: Xml.text(dn, ["Number"])

  @doc "A DN's or the tenant's settings by name (empty ones left out)."
  def props(node, kind \\ "DNProperty") do
    for p <- Xml.all(node, ["Properties", kind]),
        v = Xml.text(p, ["Value"]),
        into: %{},
        do: {Xml.text(p, ["Name"]), v}
  end

  @doc "A recording named in the settings, unless it is one of 3CX's own."
  def recording(nil), do: nil

  def recording(file) do
    file = Path.basename(file)
    if file not in @stock, do: file
  end

  ## Extensions

  defp users(dns), do: dns |> Enum.filter(&(&1.tag == "Extension")) |> Enum.sort_by(&number/1)

  defp extension(e) do
    props = props(e)
    status = e |> Xml.all(["FwdProfiles", "FwdProfile"]) |> Enum.find(&named?(&1, "Available"))
    {no_answer, n1} = forward(status, "NoAnswer", number(e))
    {busy, n2} = forward(status, "Busy", number(e))
    mobile = props["MOBILENUMBER"]
    now = Xml.text(e, ["CurrentProfile"])

    %{
      number: number(e),
      name: name(e) || number(e),
      secret: Xml.text(e, ["AuthPassword"]),
      outbound_cid: Xml.text(e, ["OutboundCallerID"]),
      ring_seconds: int(Xml.text(status, ["NoAnswerTimeout"])),
      call_waiting: true,
      voicemail: Xml.text(e, ["VMEnabled"]) == "True",
      follow_me:
        if(mobile && Xml.text(status, ["RingMyMobile"]) == "True", do: [mobile], else: []),
      follow_me_on: true,
      forward: %{always: nil, busy: busy, no_answer: no_answer},
      dnd: false,
      phones: phones(e, props["SHARED_BLFS"]),
      notes:
        Enum.uniq(n1 ++ n2) ++
          if(now in [nil, "Available"],
            do: [],
            else: ["its status was #{now}: here it takes calls as when Available"]
          )
    }
  end

  defp named?(node, name), do: Xml.text(node, ["Name"]) == name

  defp name(node),
    do: blank("#{Xml.text(node, ["FirstName"])} #{Xml.text(node, ["LastName"])}")

  # Its own voicemail is what happens here anyway; other than that, a number.
  defp forward(status, kind, own) do
    route = Xml.first(status, ["AvailableRoute", kind])
    {to, notes} = route |> Xml.first(["AllCalls"]) |> forward_to(own)

    internal =
      if route && route.attrs["InternalInactive"] == "false",
        do: ["calls from inside had their own forwarding: here all calls go the same way"],
        else: []

    {to, notes ++ internal}
  end

  defp forward_to(route, own) do
    n = ParseRouting.internal(route)

    case Xml.text(route, ["To"]) do
      "External" -> {Xml.text(route, ["External"]), []}
      "Extension" when n != nil -> {n, []}
      "VoiceMail" when n in [nil, own] -> {nil, []}
      nil -> {nil, []}
      to -> {nil, ["unanswered calls went to #{String.trim("#{to} #{n}")}: not carried over"]}
    end
  end

  defp mailbox(e) do
    options = Xml.text(e, ["VMEmailOptions"])

    %{
      pin: Xml.text(e, ["VMPIN"]) || "",
      name: name(e),
      email: if(options != "None", do: Xml.text(e, ["EmailAddress"])),
      attach: String.starts_with?(options || "", "Attach")
    }
  end

  ## Phones

  defp phones(e, blfs) do
    {keys, notes} = keys(blfs)

    for p <- Xml.all(e, ["PhoneDevices", "PhoneDevice"]),
        mac = p |> Xml.text(["MAC"]) |> to_string() |> String.downcase(),
        mac =~ ~r/\A[0-9a-f]{12}\z/ and mac != "000000000000",
        do: %{mac: mac, model: Xml.text(p, ["ProvisioningFilename2"]), keys: keys, notes: notes}
  end

  defp keys(nil), do: {[], []}

  defp keys(xml) do
    case Xml.parse(xml) do
      {:ok, root} ->
        {blf, other} =
          root
          |> Xml.all(["BLFS", "BLF"])
          |> Enum.filter(&(&1.text != ""))
          |> Enum.split_with(&(&1.attrs["BLFType"] == "BLF" and &1.text =~ ~r/\A\d+\z/))

        {for(b <- blf, do: %{position: int(b.attrs["BLFNo"]), extension: b.text, label: nil}),
         for(
           b <- other,
           do: "key #{b.attrs["BLFNo"]} (#{b.attrs["BLFType"]} #{b.text}) is not carried over"
         )}

      _ ->
        {[], ["its keys could not be read"]}
    end
  end

  ## Phonebook and blocked numbers

  # The company's and the departments' (users' own are not the company's).
  defp contacts(tenant) do
    books = [tenant | Xml.all(tenant, ["Groups", "Group"])]

    for c <- Enum.flat_map(books, &Xml.all(&1, ["PhoneBookEntries", "PhoneBookEntry"])) do
      company = Xml.text(c, ["CompanyName"])

      %{
        name: name(c) || company || "Contact",
        company: company,
        group: nil,
        # A contact's other fields hold an email or a title too.
        numbers:
          for(
            %{tag: t, text: n} <- c.nodes,
            t == "PhoneNumber" or String.starts_with?(t, "AddressNumberOrData"),
            n =~ ~r/\A\+?\d[\d\s().-]{2,}\z/,
            uniq: true,
            do: n
          )
      }
    end
  end

  defp blocked(tenant) do
    for %{nodes: _} = p <- Xml.all(tenant, ["Properties", "TenantProperty"]),
        String.starts_with?(Xml.text(p, ["Name"]) || "", "BLACKLIST_"),
        n = Xml.text(p, ["Value"]),
        do: %{number: n, description: Xml.text(p, ["Description"])}
  end

  defp plain?(n), do: n =~ ~r/\A\+?\d+\z/

  ## Hold music

  # The company's file (nil: 3CX's own).
  defp company_music(backup) do
    Enum.find_value(Xml.all(backup.root, ["Parameters", "Parameter"]), fn p ->
      named?(p, "MUSICONHOLDFILE") && recording(Xml.text(p, ["Value"]))
    end)
  end

  defp music(classes, prompts) do
    for {class, f} <- classes, wav = prompts[f], into: %{}, do: {class, [{Path.rootname(f), wav}]}
  end

  ## What is left out

  defp left(tenant, off) do
    for(
      e <- off,
      do: {:extension, String.trim("#{number(e)} #{name(e)}"), "switched off in 3CX"}
    ) ++
      for(
        b <- blocked(tenant),
        not plain?(b.number),
        do:
          {:blocked, String.trim("#{b.number} #{b.description}"),
           "only whole numbers are blocked"}
      ) ++
      for(
        g <- Xml.all(tenant, ["Groups", "Group"]),
        file = recording(props(g)["DEPARTMENT_MOH_SOURCE"]),
        do:
          {:prompt, "hold music #{file}",
           "the department #{Xml.text(g, ["Name"])}'s own: numbers and queues have theirs here"}
      )
  end

  @doc false
  def int(nil), do: nil

  def int(text) do
    case Integer.parse(text) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp blank(text) do
    text = String.trim(text)
    if text != "", do: text
  end
end
