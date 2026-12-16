defmodule Apiary.Repo.Migrations.LetQoryApiaryWriteAnArtifactVersion do
  use Ecto.Migration

  # `writer` of `artifact_versions` takes a third value, `apiary`: a version that Qory
  # Apiary wrote itself (`Apiary.Artifacts.ChangeDescription`), with no run and no account.
  #
  # The check is added NOT VALID, so adding it takes no scan of `artifact_versions` under
  # its lock; the next migration validates it. Rolled back, the check is as it was, and
  # the roll back fails while a version has the value.
  @before "(writer = 'run' AND user_id IS NULL) OR (writer = 'person' AND run_id IS NULL)"

  def up do
    drop constraint(:artifact_versions, :artifact_versions_writer_check)

    create constraint(:artifact_versions, :artifact_versions_writer_check,
             check: "#{@before} OR (writer = 'apiary' AND run_id IS NULL AND user_id IS NULL)",
             validate: false
           )
  end

  def down do
    drop constraint(:artifact_versions, :artifact_versions_writer_check)
    create constraint(:artifact_versions, :artifact_versions_writer_check, check: @before)
  end
end
