defmodule QPBX.Core.FeatureCodes do
  @moduledoc """
  Feature codes: what a phone dials to use a feature. The defaults follow FreePBX, so phones and
  habits carry over; a tenant admin may change any of them (only changes are stored). Codes are
  `*` or `#` then digits or `*`, 2 to 6 characters; one code may not begin another (the PBX could
  not tell `*7` from `*72...`). Features marked `:suffix` take digits after the code (a number
  to forward to, an extension to pick up, speak to or listen to, a time condition's code, a
  pause's reason).
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, FeatureCode, Scope}
  alias QPBX.Repo

  # {name, default, takes digits after it}
  @features [
    {"voicemail", "*97", false},
    {"echo", "*43", false},
    {"dnd_on", "*78", false},
    {"dnd_off", "*79", false},
    {"dnd_toggle", "*76", false},
    {"forward_all_on", "*72", true},
    {"forward_all_off", "*73", false},
    {"forward_busy_on", "*90", true},
    {"forward_busy_off", "*91", false},
    {"forward_no_answer_on", "*52", true},
    {"forward_no_answer_off", "*53", false},
    {"pickup_any", "*8", false},
    {"pickup", "**", true},
    {"office_closed", "*28", true},
    {"agent_login", "*45", true},
    {"agent_pause", "*46", true},
    {"intercom", "*47", true},
    {"page", "*48", true},
    {"listen", "*30", true},
    {"whisper", "*31", true},
    {"barge", "*32", true},
    {"wakeup", "*68", true}
  ]

  @names Enum.map(@features, &elem(&1, 0))

  def names, do: @names
  def defaults, do: Map.new(@features, fn {n, c, _} -> {n, c} end)
  def suffix?(name), do: Enum.any?(@features, fn {n, _, s} -> n == name and s end)

  @doc "The tenant's codes: name => code (defaults with its changes)."
  def codes(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> codes_of(tid) end)

  @doc false
  # For call control's snapshot, inside the tenant's scope.
  def codes_of(tid) do
    own = Repo.all(from f in FeatureCode, where: f.tenant_id == ^tid, select: {f.name, f.code})
    Map.merge(defaults(), Map.new(own))
  end

  @doc """
  Sets the tenant's codes (`%{name => code}`; a code equal to the default, or empty, goes back
  to the default). `{:ok, codes}` or `{:error, %{name => {message, bindings}}}`.
  """
  def save(%Scope{kind: :tenant, tenant_id: tid} = scope, changes, actor) do
    current = codes(scope)

    wanted =
      Map.new(@names, fn n ->
        code = changes |> Map.get(n, current[n]) |> to_string() |> String.trim()
        {n, if(code == "", do: defaults()[n], else: code)}
      end)

    # Problems are reported on the codes being changed (the rest were valid already).
    changed = for {n, c} <- wanted, c != current[n], do: n

    case Map.take(problems(wanted), changed) do
      errors when errors == %{} ->
        Scope.run(scope, fn -> store(tid, wanted, actor) end)
        |> Changes.announce(tid, "feature_codes")

      errors ->
        {:error, errors}
    end
  end

  defp store(tid, wanted, actor) do
    Repo.transaction(fn ->
      Repo.delete_all(from f in FeatureCode, where: f.tenant_id == ^tid)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      rows =
        for {n, c} <- wanted,
            c != defaults()[n],
            do: %{
              id: Ecto.UUID.generate(),
              tenant_id: tid,
              name: n,
              code: c,
              inserted_at: now,
              updated_at: now
            }

      Repo.insert_all(FeatureCode, rows)
      # The tenant is the target: the change belongs to it whoever made it.
      QPBX.Core.audit(
        actor,
        "feature_codes.update",
        %QPBX.Core.Tenant{id: tid},
        Map.new(rows, &{&1.name, &1.code})
      )

      wanted
    end)
  end

  @doc """
  What is wrong with a set of codes: `%{name => {message, bindings}}` (translated like changeset
  errors), empty when none.
  """
  def problems(codes) do
    Enum.reduce(codes, %{}, fn {n, c}, acc ->
      others = Enum.reject(codes, fn {o, _} -> o == n end)

      cond do
        not Regex.match?(~r/\A[*#][0-9*]{1,5}\z/, c) ->
          Map.put(acc, n, {"must be * or # then digits or *, 2 to 6 characters", []})

        clash =
            Enum.find(others, fn {_, oc} ->
              String.starts_with?(oc, c) or String.starts_with?(c, oc)
            end) ->
          Map.put(acc, n, {"clashes with %{code}", [code: elem(clash, 1)]})

        true ->
          acc
      end
    end)
  end
end
