defmodule Apiary.Repo.Migrations.StartAnArtifactTypeNameWithALetter do
  use Ecto.Migration

  # A custom artifact type's name, and an artifact's type and name, start with a letter:
  # lowercase letters and digits in groups joined by single hyphens, with a letter first,
  # 1 to 64 bytes (`Apiary.Artifacts.Type.name?/1`). The checks are added NOT VALID, so a
  # row written before with a digit first stays and the upgrade cannot fail on it; every
  # row inserted or updated from now on is checked. Down puts back the checks that took a
  # digit first, which every row passes.

  @name "^[a-z][a-z0-9]*(-[a-z0-9]+)*$"
  @old_name "^[a-z0-9]+(-[a-z0-9]+)*$"

  def up do
    replace(@name, "NOT VALID")
  end

  def down do
    replace(@old_name, "")
  end

  defp replace(pattern, validity) do
    for {table, constraint, column} <- [
          {"artifact_types", "artifact_types_name_check", "name"},
          {"artifacts", "artifacts_type_check", "type"},
          {"artifacts", "artifacts_name_check", "name"}
        ] do
      execute "ALTER TABLE #{table} DROP CONSTRAINT #{constraint}"

      execute """
      ALTER TABLE #{table} ADD CONSTRAINT #{constraint}
        CHECK (#{column} ~ '#{pattern}' AND octet_length(#{column}) <= 64) #{validity}
      """
    end
  end
end
