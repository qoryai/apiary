defmodule Apiary.Repo.Migrations.ListUpTo250ResourcesInARunCredentialEntry do
  use Ecto.Migration

  # A run's credential entry (`Apiary.Runs.RunCredential`) lists 1 to 250 resources, in
  # place of 1 to 64: an Explore run's read entry covers every destination of its
  # workspace that comes through one connection, and a workspace has at most 250. The other
  # rules of `run_credentials_values_check` stay. Every row passes the wider check. Rolled
  # back, the check takes 1 to 64 again, and the rollback fails while a row lists more.

  def up do
    values_check(250)
  end

  def down do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM run_credentials WHERE jsonb_array_length(resources) > 64) THEN
        RAISE EXCEPTION 'Delete the run_credentials rows with more than 64 resources, then roll back again'
          USING ERRCODE = 'check_violation';
      END IF;
    END
    $$
    """

    values_check(64)
  end

  defp values_check(most) do
    drop constraint(:run_credentials, :run_credentials_values_check)

    create constraint(:run_credentials, :run_credentials_values_check,
             check: """
             jsonb_typeof(resources) = 'array'
             AND jsonb_array_length(resources) BETWEEN 1 AND #{most}
             AND NOT jsonb_path_exists(resources, '$[*] ? (@.type() != "object")')
             AND jsonb_typeof(apply) = 'array'
             AND jsonb_array_length(apply) BETWEEN 1 AND 16
             AND NOT jsonb_path_exists(apply, '$[*] ? (@.type() != "object")')
             AND (placeholders IS NULL OR (cardinality(placeholders) BETWEEN 1 AND 16
                  AND array_position(placeholders, NULL) IS NULL))
             """
           )
  end
end
