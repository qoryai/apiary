defmodule Apiary.Repo.Migrations.RenameTheWorkflowsOfTheSoftwareStack do
  use Ecto.Migration

  # The workflows of the software stack of the Qory harness have new ids. This migration
  # writes the new id in place of the old one wherever Qory Apiary keeps a workflow id, so
  # saved settings still apply and past runs show the new names. It changes only the
  # 14 ids of @renames; down writes the old ids back.
  #
  # Where a place has a row for the old id and one for the new id (`stacks`,
  # `model_choices`, `time_limits`), the row for the old id is deleted and the other is
  # kept. In a JSON map with both ids as keys, the value under the new id is kept.

  @renames [
    {"explore-a-ticket", "analyze-request"},
    {"shape-a-ticket", "write-specification"},
    {"write-specs", "write-requirements"},
    {"write-technical-decisions", "record-technical-decisions"},
    {"make-mockups", "draw-mockups"},
    {"plan-the-build", "plan-implementation"},
    {"implement-changes", "implement-plan"},
    {"review-changes", "review-implementation"},
    {"make-a-small-change", "implement-fast-track"},
    {"review-a-small-change", "review-fast-track"},
    {"verify-a-ticket", "verify-implementation"},
    {"capture-demos", "record-demos"},
    {"triage-review", "analyze-feedback"},
    {"fix-checks", "fix-failed-checks"}
  ]

  # Columns that contain one workflow id.
  @columns [
    {"dispatch_runs", "workflow"},
    {"run_harnesses", "workflow"},
    {"shared_run_sessions", "workflow"},
    {"session_records", "workflow"},
    {"work_items", "stage_workflow"},
    {"artifact_versions", "workflow"},
    {"stage_skips", "workflow"},
    {"stage_skips", "cause_entry"},
    {"runs", "about_kind"}
  ]

  # Columns that contain one workflow id and are part of a unique index: the columns
  # besides the workflow that identify the place.
  @places [
    {"stacks", ~w(organisation_id workspace_id target_id)},
    {"model_choices", ~w(organisation_id chain workspace_id target_id)},
    {"time_limits", ~w(workspace_id target_id)}
  ]

  # Text arrays of workflow ids.
  @arrays [
    {"workspaces", "declared_workflows"},
    {"run_harnesses", "non_judging_workflows"}
  ]

  # JSON maps keyed by workflow id.
  @keyed [
    {"workspaces", "declared_access"},
    {"run_harnesses", "workflow_levels"}
  ]

  # JSON documents with a workflow id as the value of a `workflow` or `stage_workflow`
  # key, at any depth.
  @documents [
    {"process_versions", "document"},
    {"process_versions", "template"},
    {"type_template_versions", "document"},
    {"dispatch_runs", "harness_record"},
    {"runs", "session_settings"},
    {"runs", "run_settings"},
    {"audit_entries", "details"},
    {"audit_entries", "before"},
    {"audit_entries", "after"},
    {"work_item_events", "data"}
  ]

  # JSON documents with the run's workflow at `about.kind` or `kind`.
  @about [
    {"runs", "registration_about", ["kind"]},
    {"events", "data", ["about", "kind"]}
  ]

  def up, do: rename(@renames)

  def down, do: rename(Enum.map(@renames, fn {old, new} -> {new, old} end))

  defp rename(renames) do
    from = Enum.map(renames, &elem(&1, 0))
    map = "'{" <> Enum.map_join(renames, ", ", fn {a, b} -> ~s("#{a}": "#{b}") end) <> "}'"
    ids = "ARRAY[" <> Enum.map_join(from, ", ", &"'#{&1}'") <> "]::text[]"
    pattern = "'\"(" <> Enum.join(from, "|") <> ")\"'"

    execute("""
    CREATE FUNCTION pg_temp.renamed_workflow(id text) RETURNS text
    LANGUAGE sql IMMUTABLE AS $$ SELECT COALESCE(#{map}::jsonb ->> id, id) $$
    """)

    execute("""
    CREATE FUNCTION pg_temp.renamed_workflow_keys(keyed jsonb) RETURNS jsonb
    LANGUAGE sql IMMUTABLE AS $$
      SELECT COALESCE(
        jsonb_object_agg(pg_temp.renamed_workflow(key), value
          ORDER BY #{map}::jsonb ? key DESC),
        '{}'::jsonb)
      FROM jsonb_each(keyed)
    $$
    """)

    execute("""
    CREATE FUNCTION pg_temp.renamed_workflows(ids text[]) RETURNS text[]
    LANGUAGE sql IMMUTABLE AS $$
      SELECT array_agg(id ORDER BY position)
      FROM (
        SELECT pg_temp.renamed_workflow(id) AS id, min(position) AS position
        FROM unnest(ids) WITH ORDINALITY AS u(id, position)
        GROUP BY 1
      ) AS renamed
    $$
    """)

    execute("""
    CREATE FUNCTION pg_temp.renamed_workflow_values(doc jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE AS $$
    BEGIN
      CASE jsonb_typeof(doc)
        WHEN 'object' THEN
          RETURN COALESCE(
            (SELECT jsonb_object_agg(e.key,
               CASE
                 WHEN e.key IN ('workflow', 'stage_workflow')
                   AND jsonb_typeof(e.value) = 'string'
                 THEN to_jsonb(pg_temp.renamed_workflow(e.value #>> '{}'))
                 ELSE pg_temp.renamed_workflow_values(e.value)
               END)
             FROM jsonb_each(doc) AS e),
            '{}'::jsonb);
        WHEN 'array' THEN
          RETURN COALESCE(
            (SELECT jsonb_agg(pg_temp.renamed_workflow_values(e.value) ORDER BY e.position)
             FROM jsonb_array_elements(doc) WITH ORDINALITY AS e(value, position)),
            '[]'::jsonb);
        ELSE
          RETURN doc;
      END CASE;
    END
    $$
    """)

    for {table, column} <- @columns do
      execute("""
      UPDATE #{table} SET #{column} = pg_temp.renamed_workflow(#{column})
      WHERE #{column} = ANY (#{ids})
      """)
    end

    for {table, place} <- @places do
      same_place =
        Enum.map_join(place, " AND ", &"kept.#{&1} IS NOT DISTINCT FROM gone.#{&1}")

      execute("""
      DELETE FROM #{table} AS gone USING #{table} AS kept
      WHERE gone.workflow = ANY (#{ids})
        AND kept.workflow = pg_temp.renamed_workflow(gone.workflow)
        AND #{same_place}
      """)

      execute("""
      UPDATE #{table} SET workflow = pg_temp.renamed_workflow(workflow)
      WHERE workflow = ANY (#{ids})
      """)
    end

    for {table, column} <- @arrays do
      execute("""
      UPDATE #{table} SET #{column} = pg_temp.renamed_workflows(#{column})
      WHERE #{column} && #{ids}
      """)
    end

    for {table, column} <- @keyed do
      execute("""
      UPDATE #{table} SET #{column} = pg_temp.renamed_workflow_keys(#{column})
      WHERE jsonb_typeof(#{column}) = 'object' AND #{column} ?| #{ids}
      """)
    end

    # `workspaces.declared_names` is made by another migration, which may run after this
    # one: renamed only where the column is there.
    execute("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = current_schema()
          AND table_name = 'workspaces' AND column_name = 'declared_names'
      ) THEN
        EXECUTE $sql$
          UPDATE workspaces SET declared_names = pg_temp.renamed_workflow_keys(declared_names)
          WHERE jsonb_typeof(declared_names) = 'object' AND declared_names ?| #{ids}
        $sql$;
      END IF;
    END
    $$
    """)

    for {table, column} <- @documents do
      execute("""
      UPDATE #{table} SET #{column} = pg_temp.renamed_workflow_values(#{column})
      WHERE #{column}::text ~ #{pattern}
        AND pg_temp.renamed_workflow_values(#{column}) IS DISTINCT FROM #{column}
      """)
    end

    for {table, column, path} <- @about do
      at = "'{" <> Enum.join(path, ",") <> "}'"

      execute("""
      UPDATE #{table}
      SET #{column} = jsonb_set(#{column}, #{at},
        to_jsonb(pg_temp.renamed_workflow(#{column} #>> #{at})))
      WHERE #{column} #>> #{at} = ANY (#{ids})
      """)
    end

    for function <- [
          "renamed_workflow_values(jsonb)",
          "renamed_workflows(text[])",
          "renamed_workflow_keys(jsonb)",
          "renamed_workflow(text)"
        ] do
      execute("DROP FUNCTION pg_temp.#{function}")
    end
  end
end
