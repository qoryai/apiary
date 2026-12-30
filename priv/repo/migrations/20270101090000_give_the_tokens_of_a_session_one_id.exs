defmodule Apiary.Repo.Migrations.GiveTheTokensOfASessionOneId do
  use Ecto.Migration

  # A session's token is replaced while the person stays logged in: after seven days, and
  # when they log in again. `session_id` is the id of the session's first token, in each
  # token that replaced it, so a log-out ends them all. It is empty in the first token, and
  # in every token there is today: each of those counts as a session.
  def change do
    alter table(:users_tokens) do
      add :session_id, :binary_id
    end

    create index(:users_tokens, [:session_id], where: "session_id IS NOT NULL")
  end
end
