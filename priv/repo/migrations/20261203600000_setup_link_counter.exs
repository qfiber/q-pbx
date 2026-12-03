defmodule QPBX.Repo.Migrations.SetupLinkCounter do
  use Ecto.Migration

  def change do
    # Raised by every setup link issued; a link carries the value it was issued with, so only
    # the newest one works.
    for t <- [:users, :platform_admins] do
      alter table(t) do
        add :setup_link_counter, :integer, null: false, default: 0
      end
    end
  end
end
