defmodule QPBX.Web.Api.Schemas do
  @moduledoc """
  Records as JSON and their OpenAPI schemas, both derived from the Ecto schema, so a new
  field shows up in the API and its document together. Secrets are never rendered: redacted
  fields and the names in `@hidden`. Loaded has-many and has-one associations are nested;
  belongs-to ones appear as their `_id`.
  """
  alias QPBX.Core.{
    ApiKey,
    Conference,
    Device,
    Ivr,
    OutboundRoute,
    Queue,
    RingGroup,
    TimeCondition,
    User,
    VoiceAgent
  }

  @hidden ~w(hashed_password password totp_secret totp_last_used_at token_hash ha1 pin pin_hash
             sso_subject scim_username scim_external_id file_key recording_key push_token expires_in fingerprint told_about weekly_told_at
             from_directory directory_mark directory_mark_taken directory_removed_at moved handed_up
             elsewhere_tenants elsewhere_extensions elsewhere_numbers
             calls_share calls_grant calls_proof free told_at acknowledged_as)a

  # Values a schema adds to its fields.
  defp extras(%Device{sip_credential: %{username: u}}), do: %{sip_username: u}
  defp extras(%User{user_role: %{role: role}}), do: %{role: role}
  defp extras(%ApiKey{reseller_id: r}) when is_binary(r), do: %{kind: "reseller"}
  defp extras(%ApiKey{tenant_id: tid}), do: %{kind: if(tid, do: "tenant", else: "platform")}
  defp extras(%OutboundRoute{trunk_ids: ids}), do: %{trunk_ids: ids}

  defp extras(%Conference{} = c),
    do: %{pin_set: c.pin_hash != nil, moderator_pin_set: c.moderator_pin_hash != nil}

  defp extras(%VoiceAgent{password: p}), do: %{password_set: p != nil}
  defp extras(_), do: %{}

  @extra_props %{
    QPBX.Core.DialRule => %{
      time_condition_id: %{
        type: ["string", "null"],
        format: "uuid",
        description: "the rule holds only while this time condition is open; null: always"
      },
      pins: %{
        type: "array",
        maxItems: 20,
        description:
          "an allow rule asks for one of these before the call goes out (the audit log names whose); the list given replaces it: keep one by its id (no pin), add one with name and pin",
        items: %{
          type: "object",
          required: ["name"],
          properties: %{
            id: %{type: "string", format: "uuid"},
            name: %{type: "string", maxLength: 40, description: "who it is for"},
            pin: %{type: "string", pattern: "^\\d{4,10}$", writeOnly: true}
          }
        }
      }
    },
    VoiceAgent => %{
      password_set: %{type: "boolean", readOnly: true},
      transport: %{type: "string", enum: VoiceAgent.transports()},
      port: %{type: ["integer", "null"], description: "null: 5061 with TLS, else 5060"}
    },
    Device => %{
      sip_username: %{type: ["string", "null"]},
      port: %{
        type: ["integer", "null"],
        description:
          "with a MAC: an analog adapter's port (1 or 2), or a DECT base's handset (1 to 10), whose devices share the MAC; null otherwise"
      },
      keys: %{
        type: "array",
        description: "a provisioned phone's keys: each a busy lamp",
        items: %{
          type: "object",
          required: ["position", "extension"],
          properties: %{
            position: %{type: "integer", minimum: 1, maximum: QPBX.Core.DeviceKey.max_position()},
            extension: %{
              type: "string",
              description:
                "an extension number, or a feature code with a lamp (a queue agent's *45101, *46101)"
            },
            label: %{type: ["string", "null"], maxLength: 20}
          }
        }
      }
    },
    User => %{role: %{type: "string", enum: ["tenant_admin", "tenant_user"]}},
    Conference => %{pin_set: %{type: "boolean"}, moderator_pin_set: %{type: "boolean"}},
    ApiKey => %{kind: %{type: "string", enum: ["tenant", "reseller", "platform"]}},
    RingGroup => %{
      members: %{
        type: "array",
        description: "ring order",
        items: %{
          type: "object",
          required: ["type"],
          properties: %{
            type: %{type: "string", enum: ["extension", "external"]},
            extension_id: %{type: ["string", "null"], format: "uuid"},
            number: %{type: ["string", "null"], description: "E.164"},
            ring_seconds: %{type: ["integer", "null"], description: "this member's ring time"}
          }
        }
      },
      strategy: %{type: "string", enum: RingGroup.strategies()}
    },
    Queue => %{
      members: %{
        type: "array",
        description: "the agents, in order",
        items: %{
          type: "object",
          required: ["extension_id"],
          properties: %{extension_id: %{type: "string", format: "uuid"}}
        }
      },
      strategy: %{type: "string", enum: Queue.strategies()},
      max_wait_seconds: %{type: ["integer", "null"], description: "null: no limit"}
    },
    Ivr => %{
      options: %{
        type: "array",
        items: %{
          type: "object",
          required: ["key", "type"],
          properties: %{
            key: %{type: "string", enum: Ivr.keys()},
            type: %{type: "string", description: "a destination kind"},
            id: %{type: ["string", "null"], format: "uuid"},
            number: %{type: ["string", "null"], description: "E.164"}
          }
        }
      },
      system_prompt: %{
        type: ["string", "null"],
        description: "a path from GET /v1/prompts/system"
      }
    },
    TimeCondition => %{
      rules: %{
        type: "array",
        description: "open hours, in the tenant's time zone",
        items: %{
          type: "object",
          required: ["days", "from", "to"],
          properties: %{
            days: %{
              type: "array",
              items: %{type: "integer", minimum: 1, maximum: 7},
              description: "1 Monday to 7 Sunday"
            },
            from: %{type: "string", example: "09:00"},
            to: %{
              type: "string",
              example: "17:00",
              description: "at or before from: ends the next day"
            }
          }
        }
      },
      override: %{type: ["string", "null"], enum: ["closed", "open", nil]}
    },
    OutboundRoute => %{
      trunk_ids: %{
        type: "array",
        items: %{type: "string", format: "uuid"},
        description: "failover order"
      }
    }
  }

  # Nested records that are not exposed on their own.
  @skip_assocs [:user_role, :route_trunks, :sip_credential]

  def render(list) when is_list(list), do: Enum.map(list, &render/1)

  def render(%mod{} = rec) when mod not in [DateTime, Date, NaiveDateTime] do
    # function_exported?/3 is false for a module not loaded yet (an embedded schema, lazily).
    if Code.ensure_loaded?(mod) and function_exported?(mod, :__schema__, 1) do
      fields = Enum.map(shown(mod), &{&1, render(Map.get(rec, &1))})

      assocs =
        for a <- many(mod), loaded?(Map.get(rec, a)), do: {a, render(Map.get(rec, a))}

      Map.new(fields ++ assocs) |> Map.merge(extras(rec))
    else
      rec
    end
  end

  def render(other), do: other

  @doc "The OpenAPI schema of a record type; `name` makes it a named component."
  def of(mod, name \\ nil, depth \\ 1) do
    props =
      for(f <- shown(mod), into: %{}, do: {f, type(mod.__schema__(:type, f))})
      |> Map.merge(Map.get(@extra_props, mod, %{}))

    props = if depth > 0, do: Map.merge(props, nested(mod, depth)), else: props

    schema = %{type: "object", properties: props}
    if name, do: Map.put(schema, :"x-name", name), else: schema
  end

  defp nested(mod, depth) do
    Map.new(many(mod), fn a ->
      %{cardinality: c, related: rel} = mod.__schema__(:association, a)
      inner = of(rel, nil, depth - 1)
      {a, if(c == :many, do: %{type: "array", items: inner}, else: inner)}
    end)
  end

  @doc "A request body: the record's fields without ids, timestamps or the tenant."
  def input(mod, name, required \\ [], extra \\ %{}) do
    props =
      Map.drop(of(mod, nil, 0).properties, [
        :id,
        :tenant_id,
        :inserted_at,
        :updated_at,
        :edge_id,
        :suspended_at,
        :suspended_by,
        :moving_at,
        :moved_to,
        :moved_address,
        :logo_light,
        :logo_dark,
        :portal_domain,
        :onboarded_at
        | QPBX.Core.brand_look_fields()
      ])
      |> Map.merge(extra)

    %{"x-name": name, type: "object", properties: props}
    |> then(&if(required == [], do: &1, else: Map.put(&1, :required, required)))
  end

  defp shown(mod),
    do:
      (mod.__schema__(:fields) -- mod.__schema__(:redact_fields))
      |> Enum.reject(&(&1 in @hidden))

  defp many(mod) do
    for a <- mod.__schema__(:associations),
        a not in @skip_assocs,
        match?(
          %{cardinality: _, __struct__: s} when s != Ecto.Association.BelongsTo,
          mod.__schema__(:association, a)
        ),
        do: a
  end

  defp loaded?(%Ecto.Association.NotLoaded{}), do: false
  defp loaded?(_), do: true

  defp type(t) when t in [:binary_id, Ecto.UUID], do: %{type: "string", format: "uuid"}

  defp type(t) when t in [:utc_datetime, :utc_datetime_usec, :naive_datetime],
    do: %{type: "string", format: "date-time"}

  defp type(:date), do: %{type: "string", format: "date"}
  defp type(:integer), do: %{type: "integer"}
  defp type(:boolean), do: %{type: "boolean"}
  defp type(:map), do: %{type: "object"}

  defp type({:parameterized, {Ecto.Embedded, %{cardinality: :many, related: mod}}}),
    do: %{type: "array", items: of(mod, nil, 0)}

  defp type({:array, t}), do: %{type: "array", items: type(t)}
  defp type(_), do: %{type: "string"}

  def error,
    do: %{
      "x-name": "Error",
      type: "object",
      required: ["error"],
      properties: %{
        error: %{
          type: "object",
          required: ["code", "message"],
          properties: %{
            code: %{type: "string", example: "not_found"},
            message: %{type: "string"},
            details: %{type: "object"}
          }
        }
      }
    }
end
