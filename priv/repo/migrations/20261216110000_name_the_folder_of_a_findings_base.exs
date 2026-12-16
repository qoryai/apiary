defmodule Apiary.Repo.Migrations.NameTheFolderOfAFindingsBase do
  use Ecto.Migration

  # A base of the findings (`Apiary.Findings.Base`) is the base of one folder of a run:
  # `name`, the folder's name as qory gives it, or "." for the working folder. A run that
  # works on change requests in other folders has one base for each folder of one target.
  #
  # - Every stored base becomes the base of the working folder: the column's default,
  #   which rewrites no row.
  # - The check holds `name` to "." or the run contract's pattern of a folder's name. It is
  #   added NOT VALID, so adding it scans no row; the next migration validates it.
  # - The unique index of a take in and a target goes, and one of a take in, a target and
  #   a name takes its place.
  #
  # Rolled back, the column and the check go and the index is as before; the roll back
  # fails while a base has a name other than ".".
  def up do
    alter table(:finding_bases) do
      add :name, :text, null: false, default: "."
    end

    execute """
    ALTER TABLE finding_bases ADD CONSTRAINT finding_bases_name_check
      CHECK (name = '.' OR name ~ '^[a-z0-9][a-z0-9-]{0,63}$') NOT VALID
    """

    drop unique_index(:finding_bases, [:work_item_id, :take_in, :target_id])
    create unique_index(:finding_bases, [:work_item_id, :take_in, :target_id, :name])
  end

  def down do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM finding_bases WHERE name <> '.') THEN
        RAISE EXCEPTION 'Delete the findings bases with a name other than ".", then roll back again: before this migration a target has one base for each take in.'
          USING ERRCODE = 'check_violation';
      END IF;
    END
    $$
    """

    drop unique_index(:finding_bases, [:work_item_id, :take_in, :target_id, :name])
    create unique_index(:finding_bases, [:work_item_id, :take_in, :target_id])

    alter table(:finding_bases) do
      remove :name
    end
  end
end
