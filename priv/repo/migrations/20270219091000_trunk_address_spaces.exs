defmodule QPBX.Repo.Migrations.TrunkAddressSpaces do
  use Ecto.Migration

  # Addresses saved with spaces around them, which no call could be sent to (#108).
  def up,
    do:
      execute(
        "UPDATE trunk_addresses SET host = regexp_replace(host, '\\s', '', 'g') WHERE host ~ '\\s'"
      )

  def down, do: :ok
end
