defmodule Apiary.Repo.Migrations.KeepTheBaseAuthorTimeAndTextOfAChangeRequest do
  use Ecto.Migration

  # What the adapter reported last of a change request, each NULL where it reported none:
  # `base_ref`, the ref that the change request merges into; `author_name` and
  # `created_at`, who opened it and when, at the adapter's system; `body`, its text, and
  # `body_format`, how that text is written. Adding a column with no default rewrites no
  # row.
  def change do
    alter table(:change_requests) do
      add :base_ref, :text
      add :author_name, :text
      add :created_at, :utc_datetime
      add :body, :text
      add :body_format, :text
    end
  end
end
