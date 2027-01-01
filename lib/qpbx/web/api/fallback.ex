defmodule QPBX.Web.Api.Fallback do
  @moduledoc "Turns an API action's `{:error, _}` into the API's error format."
  use Phoenix.Controller, formats: [:json]
  alias QPBX.Core.Reservations
  alias QPBX.Web.Api.Error

  def call(conn, {:error, %Ecto.Changeset{} = cs}) do
    {status, code, message} =
      case Reservations.refusal(cs) do
        :unavailable ->
          {503, "directory_unavailable",
           "The central directory does not answer; try again later."}

        :limited ->
          {503, "directory_limited", "A limit of the central directory is reached."}

        _ ->
          {422, "invalid", "The request has invalid fields."}
      end

    Error.send(conn, status, code, message, Error.changeset_details(cs))
  end

  def call(conn, nil), do: Error.send(conn, 404, "not_found", "Not found.")
  def call(conn, {:error, :not_found}), do: Error.send(conn, 404, "not_found", "Not found.")

  def call(conn, {:error, {:bad_request, message}}),
    do: Error.send(conn, 400, "bad_request", message)

  def call(conn, {:error, :directory}) do
    message = "This is set for all cells on their directory: #{QPBX.Directory.managed_by()}."
    Error.send(conn, 409, "set_by_directory", message)
  end

  def call(conn, {:error, {:cells_missing, names}}) do
    message = "These cells did not give all of the month: #{Enum.join(names, ", ")}."
    Error.send(conn, 422, "cells_missing", message, %{cells: names})
  end

  def call(conn, {:error, :moving}) do
    message = "This organization is moving to another server; try again in a few minutes."
    Error.send(conn, 409, "moving", message)
  end

  def call(conn, {:error, :must_be_kept}) do
    message = "The recording is younger than the days recordings are kept at least (min_days)."
    Error.send(conn, 409, "must_be_kept", message)
  end

  def call(conn, {:error, :too_many_emails}) do
    message = "This address already got its alert emails of the hour; try again later."
    Error.send(conn, 429, "too_many_emails", message)
  end

  # An outside service (the mail server) refused: the reason in plain words.
  def call(conn, {:error, {:bad_gateway, message}}),
    do: Error.send(conn, 502, "upstream_failed", message)

  def call(conn, {:error, reason}) when is_atom(reason),
    do: Error.send(conn, 422, Atom.to_string(reason), "The request was refused (#{reason}).")
end
