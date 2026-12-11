defmodule Apiary.Repo.Migrations.KeepTheDraftAndBaseOfASession do
  use Ecto.Migration

  # What a next-session request says of the change request, kept on `shared_run_sessions`
  # with the session whose end it reports, each null where the request had none:
  #
  #   * `draft_version`: the version of the change request that the session worked on;
  #   * `base`: what the merge of the base after the session did, `current`, `merged` or
  #     `conflicted`;
  #   * `base_version`: the version of the base that was merged, or tried.
  #
  # A run also sends the request before its first session, with the session number 0. Its
  # answer is kept on a row with `sequence` 0 and `forager_session` 0, which is no session
  # of the run, so the two checks let 0 in, together only.
  #
  # The checks are added valid, in the migration's one transaction: the table is scanned
  # under the lock that adds the columns. It has one row for each session of a run, and
  # every row from before passes: the old checks held both numbers at 1 or more.
  def up do
    alter table(:shared_run_sessions) do
      add :draft_version, :text
      add :base, :text
      add :base_version, :text
    end

    drop constraint(:shared_run_sessions, :shared_run_sessions_sequence_check)
    drop constraint(:shared_run_sessions, :shared_run_sessions_forager_session_check)

    create constraint(:shared_run_sessions, :shared_run_sessions_sequence_check,
             check: "sequence >= 0"
           )

    create constraint(:shared_run_sessions, :shared_run_sessions_forager_session_check,
             check:
               "forager_session IS NULL OR (forager_session >= 1 AND sequence >= 1) OR (forager_session = 0 AND sequence = 0)"
           )

    create constraint(:shared_run_sessions, :shared_run_sessions_base_check,
             check: "base IS NULL OR base IN ('current', 'merged', 'conflicted')"
           )
  end

  # Rolled back, the rows with `sequence` 0 are deleted, because the old checks refuse
  # them: a run that repeats its request before the first session then gets no stored
  # answer. The three columns go with what they kept. The rows of the runs whose stage
  # has no `shared_run: true` in the run's process version are deleted too: the code
  # from before reads every row as a session, and reads such a run by its end.
  def down do
    execute "DELETE FROM shared_run_sessions WHERE sequence = 0"

    execute """
    DELETE FROM shared_run_sessions s
    USING dispatch_runs d
    WHERE d.id = s.dispatch_run_id
      AND NOT EXISTS (
        SELECT 1
        FROM process_versions v,
          jsonb_array_elements(
            CASE
              WHEN jsonb_typeof(v.document -> 'stages') = 'array' THEN v.document -> 'stages'
              ELSE '[]'::jsonb
            END
          ) stage
        WHERE v.id = d.process_version_id
          AND stage ->> 'id' = d.stage_id
          AND stage -> 'shared_run' = 'true'::jsonb
      )
    """

    drop constraint(:shared_run_sessions, :shared_run_sessions_base_check)
    drop constraint(:shared_run_sessions, :shared_run_sessions_forager_session_check)
    drop constraint(:shared_run_sessions, :shared_run_sessions_sequence_check)

    create constraint(:shared_run_sessions, :shared_run_sessions_sequence_check,
             check: "sequence >= 1"
           )

    create constraint(:shared_run_sessions, :shared_run_sessions_forager_session_check,
             check: "forager_session IS NULL OR forager_session >= 1"
           )

    alter table(:shared_run_sessions) do
      remove :base_version
      remove :base
      remove :draft_version
    end
  end
end
