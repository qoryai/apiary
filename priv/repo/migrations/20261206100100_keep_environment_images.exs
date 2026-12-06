defmodule Apiary.Repo.Migrations.KeepEnvironmentImages do
  use Ecto.Migration

  # `environments.environment_image`: the environment image the last good build of the
  # record reported (`dev.qory.run.built`), pinned by its digest, of the form of `image`,
  # or none. A claim of a build whose environment image name has one, on any record of
  # the run's workspace, sends the build that image to start from
  # (`Apiary.Registry.RunAccess`). No record has one yet: the next build of each
  # `environment_ref` and architecture pushes its environment image and reports it.

  # The provisioner contract's `$defs/image`, as `20261017155000_keep_environments` checks
  # `image`.
  @image "^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*" <>
           "(?::[0-9]{1,5})?/)?[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*" <>
           "(?:/[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*)*@sha256:[0-9a-f]{64}$"

  def change do
    alter table(:environments) do
      add :environment_image, :text
    end

    create constraint(:environments, :environments_environment_image_check,
             check:
               "environment_image IS NULL OR " <>
                 "(char_length(environment_image) <= 327 AND environment_image ~ '#{@image}')"
           )
  end
end
