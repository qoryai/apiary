defmodule Apiary.Repo.Migrations.KeepWhichMemberHasAWorkItem do
  use Ecto.Migration

  # A member can have a work item in a program on the member's computer. Then no machine
  # starts a run for it:
  #
  # - `work_items.member_id`, the member, and `work_items.member_since`, when they took it.
  #
  # A run that a member has, in place of a machine:
  #
  # - `runs.member_id`, the member, nil once their account's row is gone;
  #   `runs.member_since`, when they took the run; and `runs.member_program`, the program
  #   it works in, such as `claude`.
  # - `runs_member_check`: such a run has no node, no gateway, no registration, no run key,
  #   no run code and no deadline of a machine's run.
  #
  # Each column is new and may be empty, with no default, so no row is written again. The
  # keys to `users` and the checks are added NOT VALID, so adding them takes no scan of the
  # tables under their locks; `20261231170100` validates them.
  def change do
    alter table(:work_items) do
      add :member_id,
          references(:users, type: :binary_id, on_delete: :nilify_all, validate: false)

      add :member_since, :utc_datetime_usec
    end

    create constraint(:work_items, :work_items_member_check,
             check: "member_id IS NULL OR member_since IS NOT NULL",
             validate: false
           )

    alter table(:runs) do
      add :member_id,
          references(:users, type: :binary_id, on_delete: :nilify_all, validate: false)

      add :member_since, :utc_datetime_usec
      add :member_program, :text
    end

    create constraint(:runs, :runs_member_check,
             check:
               "(member_since IS NULL AND member_id IS NULL AND member_program IS NULL) OR " <>
                 "(member_since IS NOT NULL AND member_program IS NOT NULL " <>
                 "AND char_length(member_program) BETWEEN 1 AND 64 " <>
                 "AND node_id IS NULL AND gateway_id IS NULL AND registered_at IS NULL " <>
                 "AND run_key_payload IS NULL AND run_code_sha256 IS NULL " <>
                 "AND attach_by IS NULL AND backstop_at IS NULL)",
             validate: false
           )
  end
end
