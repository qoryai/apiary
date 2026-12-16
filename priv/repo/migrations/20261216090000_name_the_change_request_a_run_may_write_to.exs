defmodule Apiary.Repo.Migrations.NameTheChangeRequestARunMayWriteTo do
  use Ecto.Migration

  # A run of the queue may name one change request that a member chose for it:
  # `named_change_request_id` (`Apiary.Dispatches.DispatchRun`). Its documents then list
  # the change request, and the run may write to it.
  #
  # - The key holds the change request to the run's organisation. When the change request
  #   goes, the run names none. It is added NOT VALID, so adding it scans no row; the next
  #   migration validates it, and the one after it indexes the key.
  # - `run_credentials` gets more than one entry of the purposes `work` and `push` a run:
  #   the collection of a change request that is not the run's target has its entries,
  #   `work-2` and `push-2`. The two indexes that held one of each go, and the index on a
  #   run and a name stays.
  # - `change_request_unwritable` is an end cause of a run of the queue and of its
  #   dispatch, for a claimed run whose change request it may not write to. Like the other
  #   causes of a handover that cannot form a run, it comes with the outcome `error`
  #   (`result_outcome`) on a run that is not a prebuild. Each check is dropped and added
  #   again NOT VALID with the new cause, so the lock on its table is short; the next
  #   migration validates it.
  #
  # Rolled back, the checks and the indexes are as before, and the rollback fails while a
  # run of the queue or a dispatch has the cause, or a run has two entries of a purpose.
  @before ~w(released closed undone run_ended lost collection_ended superseded
             variables_invalid ticket_gone inputs_invalid prebuilt
             provider_gone runtime_unserved key_gone model_gone secrets_not_allowed
             run_refused build_failed harness_unresolved target_access_gone
             write_without_work_item shared_access_differs
             model_choice_missing too_many_providers session_key_missing)
  @outcome_before ~w(variables_invalid ticket_gone inputs_invalid
                     provider_gone runtime_unserved key_gone model_gone secrets_not_allowed
                     build_failed harness_unresolved target_access_gone
                     write_without_work_item shared_access_differs
                     model_choice_missing too_many_providers session_key_missing)
  @causes ~w(change_request_unwritable)

  def up do
    alter table(:dispatch_runs) do
      add :named_change_request_id, :binary_id
    end

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_named_change_request_id_fkey
      FOREIGN KEY (named_change_request_id, organisation_id)
      REFERENCES change_requests (id, organisation_id)
      ON DELETE SET NULL (named_change_request_id) NOT VALID
    """

    for purpose <- ~w(work push),
        do: drop(index(:run_credentials, [:run_id], name: :"run_credentials_#{purpose}_index"))

    causes(@before ++ @causes, false)
    outcomes(@outcome_before ++ @causes, false)
  end

  def down do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM dispatch_runs WHERE end_cause = 'change_request_unwritable')
         OR EXISTS (SELECT 1 FROM dispatches WHERE end_cause = 'change_request_unwritable') THEN
        RAISE EXCEPTION 'Delete the runs of the queue and dispatches ended change_request_unwritable, then roll back again: the causes before this migration do not include it.'
          USING ERRCODE = 'check_violation';
      END IF;
    END
    $$
    """

    outcomes(@outcome_before, true)
    causes(@before, true)

    for purpose <- ~w(work push) do
      create unique_index(:run_credentials, [:run_id],
               where: "purpose = '#{purpose}'",
               name: :"run_credentials_#{purpose}_index"
             )
    end

    alter table(:dispatch_runs) do
      remove :named_change_request_id
    end
  end

  # Each check is added validated where `validate` is true, else NOT VALID.
  defp causes(causes, validate) do
    list = Enum.map_join(causes, ", ", &"'#{&1}'")

    for table <- [:dispatch_runs, :dispatches] do
      drop constraint(table, :"#{table}_end_cause_check")

      create constraint(table, :"#{table}_end_cause_check",
               check: "end_cause IS NULL OR end_cause IN (#{list})",
               validate: validate
             )
    end
  end

  # The checks of `result_outcome` that list the causes a run ends with the outcome `error`
  # for, before it started.
  defp outcomes(causes, validate) do
    list = Enum.map_join(causes, ", ", &"'#{&1}'")

    drop constraint(:dispatch_runs, :dispatch_runs_result_outcome_check)
    drop constraint(:dispatch_runs, :dispatch_runs_result_outcome_error_check)

    create constraint(:dispatch_runs, :dispatch_runs_result_outcome_check,
             check:
               "result_outcome IS NULL OR (" <>
                 "result_outcome IN ('proposal', 'questions', 'error', 'none', 'refused') " <>
                 "AND step <> 'prebuild' AND (COALESCE(end_cause IN ('run_ended', " <>
                 "#{list}), false) OR (end_cause = 'lost' AND result_outcome = 'questions')))",
             validate: validate
           )

    create constraint(:dispatch_runs, :dispatch_runs_result_outcome_error_check,
             check:
               "step = 'prebuild' OR NOT COALESCE(end_cause IN (#{list}), false) " <>
                 "OR COALESCE(result_outcome = 'error', false)",
             validate: validate
           )
  end
end
