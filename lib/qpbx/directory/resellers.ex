defmodule QPBX.Directory.Resellers do
  @moduledoc """
  What the settings (`QPBX.Directory.Settings`) leave out of a reseller: its mail server's password and its
  logos. A cell asks for each with its certificate, for the resellers that have a company in it.
  """
  require Logger
  alias QPBX.{Billing, Core, Notify}
  alias QPBX.Core.{Reseller, SharedResellers}
  alias QPBX.Directory.Membership

  ## On the directory

  @doc "One part of a reseller (`password`, `logo_light`, `logo_dark`) in base64, nil: it has none; with its mark."
  @spec part(term(), term()) ::
          {:ok, %{mark: String.t() | nil, value: String.t() | nil}} | {:error, :invalid_request}
  def part(id, part) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Reseller{} = r <- Core.get_reseller(id),
         {:ok, value} <- value(r, part) do
      {:ok, %{mark: SharedResellers.mark(r), value: value && Base.encode64(value)}}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp value(r, "password"), do: {:ok, r.smtp_password}
  defp value(%{logo_light: nil}, "logo_light"), do: {:ok, nil}
  defp value(%{logo_dark: nil}, "logo_dark"), do: {:ok, nil}

  # One that cannot be read now is not one it does not have.
  defp value(r, "logo_" <> theme) when theme in ~w(light dark),
    do: with({:ok, _type, logo} <- Notify.brand_logo(r, theme), do: {:ok, logo})

  defp value(_, _), do: :error

  ## In a cell

  @doc """
  After each heartbeat: the copies the directory has no more go once nothing hangs on them, and the
  password and logos of the others are asked for where they are not the last; what fails, again with the next.
  """
  @spec follow() :: :ok
  def follow do
    for r <- SharedResellers.gone(Billing.billed_resellers()),
        do: {:ok, _} = Notify.remove_copied_reseller(r)

    for r <- SharedResellers.wanting(),
        {:error, text} <- [take(r)],
        do: Logger.warning("directory: password and logos of #{r.slug} not taken: #{text}")

    :ok
  end

  defp take(r) do
    with {:ok, password} <- ask(r, "password"),
         :ok <- SharedResellers.put_password(r, password),
         :ok <- take_logo(r, "light"),
         :ok <- take_logo(r, "dark"),
         do: SharedResellers.taken(r)
  end

  defp take_logo(r, theme) do
    with {:ok, logo} <- ask(r, "logo_" <> theme), do: put_logo(r, theme, logo)
  end

  defp put_logo(r, theme, logo) do
    if same?(r, theme, logo) do
      :ok
    else
      case Notify.copy_brand_logo(r, theme, logo) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, "logo: #{inspect(reason)}"}
      end
    end
  end

  defp same?(%{logo_light: nil}, "light", nil), do: true
  defp same?(%{logo_dark: nil}, "dark", nil), do: true
  defp same?(_, _, nil), do: false
  defp same?(r, theme, logo), do: match?({:ok, _, ^logo}, Notify.brand_logo(r, theme))

  defp ask(%{id: id, directory_mark: mark}, part) do
    case Membership.ask("/directory/reseller", %{id: id, part: part}) do
      {:ok, %{"mark" => ^mark, "value" => nil}} -> {:ok, nil}
      {:ok, %{"mark" => ^mark, "value" => value}} when is_binary(value) -> decoded(value)
      {:ok, %{"mark" => _, "value" => _}} -> {:error, "changed since it was copied"}
      {:ok, _} -> {:error, "unexpected answer"}
      error -> error
    end
  end

  defp decoded(value),
    do: with(:error <- Base.decode64(value), do: {:error, "unexpected answer"})
end
