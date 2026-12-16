defmodule Apiary.Repo.Migrations.KeepTheWritePathOfAChangeRequest do
  use Ecto.Migration

  # `change_requests.write_path`: the path inside the collection where a run writes to
  # update the change request, as the adapter reported it last, NULL where it reported
  # none. Adding a column with no default rewrites no row.
  def change do
    alter table(:change_requests) do
      add :write_path, :text
    end
  end
end
