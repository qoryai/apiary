defmodule Apiary.Repo.Migrations.ListTheRefsOfAPushCredentialEntry do
  use Ecto.Migration

  # An apply item of a run's push entry (`Apiary.Runs.RunCredentials`) has `push_refs`,
  # the list of the refs a push through the item may change, in place of `push_ref`, one
  # ref, as the Forager contract's run configuration has it.
  #
  # In each row of `run_credentials`, every item of `apply` and of `issued_apply` with
  # `push_ref` gets `push_refs`, a list of that one value, and loses `push_ref`; the items
  # keep their order. Only the push entries of write runs have such items, so only those
  # rows are rewritten. Stored composed documents (`composed_run_configurations.document`,
  # kept by digest) are left as they are. The check `run_credentials_push_ref_check` is
  # dropped, and `run_credentials_push_refs_check` is added: a `push` entry has at least
  # one apply item,
  # and every item is an object whose `push_refs` is an array of at least one string, none
  # empty (a strict jsonpath, so an item that is not an object, or without `push_refs`, is
  # refused). The new check reads every row once, and `run_credentials` is locked `ACCESS
  # EXCLUSIVE` from the drop of the old check until the commit: reads and writes of it
  # wait.
  #
  # Rolled back, each item whose `push_refs` is a list of one value gets it back as
  # `push_ref`, and the old check returns, under the same lock. The rollback fails while
  # an item has more than one ref, which `push_ref` cannot keep.
  @columns ~w(apply issued_apply)

  def up do
    drop constraint(:run_credentials, :run_credentials_push_ref_check)

    for column <- @columns do
      execute """
      UPDATE run_credentials
      SET #{column} = (
        SELECT jsonb_agg(
          CASE
            WHEN jsonb_typeof(item) = 'object' AND item ? 'push_ref'
            THEN (item - 'push_ref')
              || jsonb_build_object('push_refs', jsonb_build_array(item -> 'push_ref'))
            ELSE item
          END
          ORDER BY position
        )
        FROM jsonb_array_elements(#{column}) WITH ORDINALITY AS items (item, position)
      )
      WHERE CASE
        WHEN jsonb_typeof(#{column}) = 'array'
        THEN jsonb_path_exists(#{column}, 'strict $[*] ? (@.type() == "object" && exists(@.push_ref))')
        ELSE false
      END
      """
    end

    create constraint(:run_credentials, :run_credentials_push_refs_check,
             check: """
             purpose <> 'push' OR (
               jsonb_typeof(apply) = 'array'
               AND jsonb_array_length(apply) >= 1
               AND jsonb_array_length(apply) = jsonb_array_length(
                 jsonb_path_query_array(
                   apply,
                   'strict $[*] ? (@.type() == "object" && @.push_refs.type() == "array" && @.push_refs.size() >= 1 && !exists(@.push_refs[*] ? (@.type() != "string" || @ == "")))'
                 )
               )
             )
             """
           )
  end

  def down do
    for column <- @columns do
      execute """
      DO $$
      BEGIN
        IF EXISTS (
          SELECT 1 FROM run_credentials
          WHERE CASE
            WHEN jsonb_typeof(#{column}) = 'array'
            THEN jsonb_path_exists(
              #{column},
              'strict $[*] ? (@.type() == "object" && @.push_refs.type() == "array" && @.push_refs.size() > 1)'
            )
            ELSE false
          END
        ) THEN
          RAISE EXCEPTION 'Delete the run_credentials rows with more than one ref in the push_refs of an item of #{column}, then roll back again'
            USING ERRCODE = 'check_violation';
        END IF;
      END
      $$
      """
    end

    drop constraint(:run_credentials, :run_credentials_push_refs_check)

    for column <- @columns do
      execute """
      UPDATE run_credentials
      SET #{column} = (
        SELECT jsonb_agg(
          CASE
            WHEN jsonb_path_exists(item, 'strict $ ? (@.type() == "object" && @.push_refs.type() == "array" && @.push_refs.size() == 1)')
            THEN (item - 'push_refs') || jsonb_build_object('push_ref', item -> 'push_refs' -> 0)
            ELSE item
          END
          ORDER BY position
        )
        FROM jsonb_array_elements(#{column}) WITH ORDINALITY AS items (item, position)
      )
      WHERE CASE
        WHEN jsonb_typeof(#{column}) = 'array'
        THEN jsonb_path_exists(
          #{column},
          'strict $[*] ? (@.type() == "object" && @.push_refs.type() == "array" && @.push_refs.size() == 1)'
        )
        ELSE false
      END
      """
    end

    create constraint(:run_credentials, :run_credentials_push_ref_check,
             check: """
             purpose <> 'push' OR (
               jsonb_typeof(apply) = 'array'
               AND jsonb_array_length(apply) >= 1
               AND jsonb_array_length(apply) = jsonb_array_length(
                 jsonb_path_query_array(
                   apply,
                   'strict $[*] ? (@.type() == "object" && @.push_ref.type() == "string" && @.push_ref like_regex "^.+")'
                 )
               )
             )
             """
           )
  end
end
