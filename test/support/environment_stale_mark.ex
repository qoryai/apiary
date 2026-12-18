defmodule Apiary.EnvironmentStaleMark do
  @moduledoc """
  `environments.stale_at` back for a test of a migration that ran while it existed: the
  migration that drops it (`DropTheStaleMarkOfAnEnvironment`) run down inside the test's
  transaction, which rolls it back as the test ends. The column comes back empty. Ecto
  warns that an older migration ran after a newer one; a test that runs an older
  migration up after `back!/0` captures the log.
  """

  @migration {20_261_224_150_000, Apiary.Repo.Migrations.DropTheStaleMarkOfAnEnvironment,
              "drop_the_stale_mark_of_an_environment"}
  @options [log: false, migration_lock: false]

  @doc "Runs `DropTheStaleMarkOfAnEnvironment` down: `environments.stale_at` back, empty."
  def back! do
    {version, migration, name} = @migration

    if not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok = Ecto.Migrator.down(Apiary.Repo, version, migration, @options)
  end
end
