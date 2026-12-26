defmodule QPBX.Migration.CSV.Extensions do
  @moduledoc """
  Extensions from a CSV file, a row each: the extension with its call features, one phone
  (its SIP login is the extension number) and, when asked, a voicemail box. A row whose number
  already exists is left as it is; a row with a value that does not fit is not imported, and the
  report says which value and why. A dry run checks every row the same way and writes nothing.
  Passwords and PINs made up for the rows that leave them empty are shown once, in the report.
  """
  import QPBX.Migration.CSV.Rows
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Formats
  alias QPBX.Migration.{CSV, Stop}

  @columns ~w(number name caller_id sip_password mac voicemail voicemail_pin voicemail_email
              call_waiting dnd ring_seconds forward_always forward_busy forward_no_answer
              follow_me call_type fax_box)

  def columns, do: @columns

  @doc "A template: the header and two example rows."
  def template do
    CSV.line(@columns) <>
      CSV.line(
        ~w(101 Reception +442079460123) ++
          ["", "", "yes", "", "reception@example.com", "yes", "no", "20", "", "", "", "", "", ""]
      ) <>
      CSV.line(
        ["102", "Dana Levi", "", "", "00:0B:82:12:34:56", "no", "", "", "", "", "30"] ++
          ["", "101", "101", "+447700900123", "audio", ""]
      )
  end

  def run(scope, rows, actor, apply?) do
    ctx = %{
      rule: Core.number_rule(scope),
      existing: Map.new(Core.list_extensions(scope), &{&1.number, &1.id}),
      fax_boxes: Map.new(Core.list_fax_boxes(scope), &{String.downcase(&1.name), &1.id})
    }

    st = scope |> new(actor, apply?) |> columns(rows, @columns)
    rows |> Enum.reduce(st, &row(&2, &1, ctx)) |> report()
  end

  defp row(st, r, ctx) do
    number = get(r, "number")
    label = String.trim("#{number} #{get(r, "name")}")

    case seen(st, number, r.line) do
      {:again, first} ->
        item(st, :extension, label, :skipped, ["line #{r.line}: number also on line #{first}"])

      {:new, st} ->
        case ctx.existing[number] do
          nil -> new_row(st, r, label, ctx)
          id -> item(st, :extension, label, :exists, ["already here: left as it is"], id)
        end
    end
  end

  defp new_row(st, r, label, ctx) do
    case plan(r, ctx) do
      {:ok, plan} ->
        extension(st, label, plan)

      {:error, notes} ->
        item(st, :extension, label, :skipped, Enum.map(notes, &"line #{r.line}: #{&1}"))
    end
  end

  ## Reading a row

  defp plan(r, ctx) do
    {attrs, errors} =
      [
        text(r, "number", :number),
        text(r, "name", :name),
        conv(r, "caller_id", :external_caller_id, &phone(&1, ctx.rule)),
        conv(r, "call_waiting", :call_waiting, &bool/1),
        conv(r, "dnd", :dnd, &bool/1),
        conv(r, "ring_seconds", :no_answer_seconds, &int/1),
        conv(r, "forward_always", :forward_always, &target(&1, ctx.rule)),
        conv(r, "forward_busy", :forward_busy, &target(&1, ctx.rule)),
        conv(r, "forward_no_answer", :forward_no_answer, &target(&1, ctx.rule)),
        follow_me(r, ctx.rule),
        conv(r, "call_type", :call_type, &call_type/1),
        conv(r, "fax_box", :fax_box_id, &lookup(ctx.fax_boxes, String.downcase(&1)))
      ]
      |> Enum.reduce({%{}, []}, fn
        {:ok, kv}, {a, e} -> {Map.merge(a, kv), e}
        {:error, msg}, {a, e} -> {a, e ++ [msg]}
      end)

    errors = errors ++ changeset_errors(attrs) ++ voicemail_errors(r)

    with [] <- errors,
         {:ok, voicemail} <- bool(get(r, "voicemail")) do
      {:ok,
       %{
         attrs: attrs,
         password: get(r, "sip_password"),
         mac: get(r, "mac"),
         voicemail:
           if(voicemail, do: %{pin: get(r, "voicemail_pin"), email: get(r, "voicemail_email")})
       }}
    else
      errors when is_list(errors) -> {:error, errors}
      :error -> {:error, ["voicemail: yes or no"]}
    end
  end

  defp text(r, col, key), do: {:ok, %{key => get(r, col)}}

  # An empty cell leaves the field to its default.
  defp conv(r, col, key, fun) do
    case get(r, col) do
      "" ->
        {:ok, %{}}

      v ->
        case fun.(v) do
          {:ok, nil} -> {:ok, %{}}
          {:ok, x} -> {:ok, %{key => x}}
          :error -> {:error, "#{col}: #{inspect(v)} #{hint(col)}"}
        end
    end
  end

  defp hint("caller_id"), do: "is not a phone number"
  defp hint("ring_seconds"), do: "is not a number of seconds"
  defp hint("call_type"), do: "is not audio, fax or mixed"
  defp hint("fax_box"), do: "is not a fax box of this company"
  defp hint(col) when col in ~w(call_waiting dnd), do: "is not yes or no"
  defp hint(_), do: "is not an extension or a phone number"

  # Several numbers, separated by spaces or semicolons; given ones switch follow-me on.
  defp follow_me(r, rule) do
    raw = get(r, "follow_me")
    found = raw |> String.split(~r/[;\s|]+/, trim: true) |> Enum.map(&target(&1, rule))

    cond do
      found == [] ->
        {:ok, %{}}

      Enum.all?(found, &match?({:ok, _}, &1)) ->
        {:ok, %{follow_me_numbers: Enum.map(found, &elem(&1, 1)), follow_me_enabled: true}}

      true ->
        {:error, "follow_me: #{inspect(raw)} #{hint("follow_me")}"}
    end
  end

  defp int(v) do
    case Integer.parse(v) do
      {n, ""} -> {:ok, n}
      _ -> :error
    end
  end

  defp call_type(v) do
    v = String.downcase(v)
    if v in Core.Extension.call_types(), do: {:ok, v}, else: :error
  end

  defp lookup(map, key) do
    case map[key] do
      nil -> :error
      id -> {:ok, id}
    end
  end

  # What the extension itself would refuse (all but a number taken, checked above).
  defp changeset_errors(attrs) do
    cs = Core.change_extension(%Core.Extension{}, attrs)
    if cs.valid?, do: [], else: [errors(cs)]
  end

  defp voicemail_errors(r) do
    pin = get(r, "voicemail_pin")
    email = get(r, "voicemail_email")

    if(pin == "" or Regex.match?(~r/\A\d{4,10}\z/, pin),
      do: [],
      else: ["voicemail_pin: 4 to 10 digits"]
    ) ++
      if(email == "" or Formats.email?(email),
        do: [],
        else: ["voicemail_email: #{inspect(email)} is not an email address"]
      )
  end

  ## Writing

  defp extension(%{apply: false} = st, label, plan),
    do: item(st, :extension, label, :new, planned_notes(plan))

  defp extension(st, label, plan) do
    case Core.create_extension(st.scope, plan.attrs, st.actor) do
      {:ok, ext} ->
        notes = phone(st, ext, label, plan) ++ mailbox(st, ext, plan.voicemail)
        failed = Enum.any?(notes, &String.starts_with?(&1, ["phone not added", "voicemail not"]))
        status = if failed, do: :partial, else: :new
        item(st, :extension, label, status, notes, ext.id)

      {:error, cs} ->
        item(st, :extension, label, :skipped, [errors(cs)])
    end
  end

  defp planned_notes(plan) do
    pw = if plan.password == "", do: ["a SIP password is made up"], else: []

    vm =
      cond do
        is_nil(plan.voicemail) -> []
        plan.voicemail.pin == "" -> ["voicemail", "a voicemail PIN is made up"]
        true -> ["voicemail"]
      end

    pw ++ vm
  end

  defp phone(st, ext, label, plan) do
    attrs = %{label: "", kind: "desk_phone", password: plan.password, mac: blank(plan.mac)}

    st.scope
    |> Core.add_device(ext, attrs, st.actor)
    |> Stop.at(st, :extension, label, fn -> Core.delete_extension(st.scope, ext, st.actor) end)
    |> case do
      {:ok, _device, password} when password == plan.password ->
        []

      {:ok, _device, password} ->
        ["SIP login #{ext.number}, new password: #{password}"]

      {:error, reason} ->
        ["phone not added: " <> errors(reason)]
    end
  end

  defp blank(""), do: nil
  defp blank(v), do: v

  defp mailbox(_st, _ext, nil), do: []

  defp mailbox(st, ext, vm) do
    {pin, note} =
      if vm.pin == "", do: new_pin("made up"), else: {vm.pin, []}

    attrs = %{pin: pin, email: blank(vm.email), attach_audio: true, enabled: true}

    case Telephony.save_mailbox(st.scope, ext.id, attrs, st.actor) do
      {:ok, _} ->
        ["voicemail"] ++ note

      {:error, %Ecto.Changeset{errors: e} = cs} ->
        if e[:pin] && vm.pin != "",
          do: mailbox(st, ext, %{vm | pin: ""}) |> weak(),
          else: ["voicemail not created: " <> errors(cs)]
    end
  end

  defp new_pin(why) do
    pin = Integer.to_string(100_000 + :rand.uniform(899_999))
    {pin, ["voicemail PIN #{why}: #{pin}"]}
  end

  defp weak(notes),
    do: Enum.map(notes, &String.replace(&1, "made up", "refused as too weak, a new one"))
end
