defmodule Apiary.Processes.WorkflowRenameMigrationTest do
  # The migration that gives the workflows of the software stack their new ids, run down
  # and up inside the test's transaction, which rolls it all back. Each table it changes
  # gets a row with old ids; up writes the new ids, down the old ones again, and values
  # that are not one of the 14 old ids stay as they are. The later migration that drops
  # the place columns of `work_items` runs down first. It changes many tables under every
  # other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches

  @version 20_261_212_130_000
  @migration Apiary.Repo.Migrations.RenameTheWorkflowsOfTheSoftwareStack
  @options [log: false, migration_lock: false]
  @drop_version 20_261_220_120_000
  @drop Apiary.Repo.Migrations.DropThePlaceColumnsOfAWorkItem

  setup_all do
    for {version, migration, name} <- [
          {@version, @migration, "rename_the_workflows_of_the_software_stack"},
          {@drop_version, @drop, "drop_the_place_columns_of_a_work_item"}
        ],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  setup do
    assert :ok = Ecto.Migrator.down(Repo, @drop_version, @drop, @options)
    :ok
  end

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  defp uuid(id) when is_binary(id) and byte_size(id) == 16, do: id
  defp uuid(id), do: Ecto.UUID.dump!(id)

  defp insert!(table, fields) do
    id = Ecto.UUID.bingenerate()
    now = NaiveDateTime.utc_now()
    # The tables of events have no `inserted_at`.
    stamp = if table in ~w(events work_item_events), do: %{}, else: %{"inserted_at" => now}
    fields = %{"id" => id} |> Map.merge(stamp) |> Map.merge(Map.new(fields))
    {columns, values} = Enum.unzip(fields)
    marks = Enum.map_join(1..length(columns), ", ", &"$#{&1}")

    Repo.query!(
      "INSERT INTO #{table} (#{Enum.join(columns, ", ")}) VALUES (#{marks})",
      values
    )

    id
  end

  defp set!(table, id, fields) do
    {columns, values} = Enum.unzip(fields)
    sets = columns |> Enum.with_index(2) |> Enum.map_join(", ", fn {c, i} -> "#{c} = $#{i}" end)

    assert %{num_rows: 1} =
             Repo.query!("UPDATE #{table} SET #{sets} WHERE id = $1", [id | values])
  end

  defp value(table, column, id) do
    [[value]] = Repo.query!("SELECT #{column} FROM #{table} WHERE id = $1", [id]).rows
    value
  end

  # A process document: an entry, a loop with an entry in its body, and a name that is
  # an old id but no workflow.
  defp process(explore, review, verify) do
    %{
      "schema" => "qory.process/v1",
      "stages" => [
        %{
          "id" => "st_0000000000",
          "name" => "explore-a-ticket",
          "sequence" => [
            %{"workflow" => explore},
            %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => review}]}},
            %{"workflow" => verify}
          ]
        }
      ]
    }
  end

  # Inserts a row with old ids in each table the migration changes, and returns
  # `{table, column, id, before, after}` for each value to check.
  defp old_rows do
    scope = scope_fixture()
    organisation = uuid(scope.organisation.id)
    workspace = uuid(scope.workspace.id)
    work_item = work_item_fixture(scope)
    {:ok, dispatch_run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    dispatch_run_id = uuid(dispatch_run.id)
    run = uuid(run_fixture(scope, %{dispatch_run_id: dispatch_run.id}).id)
    now = NaiveDateTime.utc_now()

    in_workspace = %{"organisation_id" => organisation, "workspace_id" => workspace}
    timed = Map.put(in_workspace, "updated_at", now)

    set!("dispatch_runs", dispatch_run_id, %{
      "workflow" => "implement-changes",
      "harness_record" => %{"commit" => "abc", "workflow" => "make-mockups"}
    })

    set!("work_items", uuid(work_item.id), %{"stage_workflow" => "shape-a-ticket"})

    set!("workspaces", workspace, %{
      "declared_workflows" => ["explore-a-ticket", "review-verification", "fix-checks"],
      "declared_access" => %{"explore-a-ticket" => "read", "write-demo-scenarios" => "write"},
      "declared_names" => %{"plan-the-build" => "Plan", "write-acceptance-checks" => "Checks"}
    })

    set!("runs", run, %{
      "about_kind" => "verify-a-ticket",
      "session_settings" => %{
        "0" => %{"workflow" => "make-a-small-change"},
        "1.0" => %{"workflow" => "review-a-small-change", "model_choice" => "triage-review"}
      },
      "run_settings" => %{"workflow" => "capture-demos"},
      "registered_at" => now,
      "registration_labels" => %{},
      "registration_about" => %{"kind" => "triage-review"},
      "registration_digest" => :crypto.strong_rand_bytes(32),
      "registration_interval_seconds" => 30,
      "registration_answer_digest" => String.duplicate("0", 64)
    })

    event =
      insert!(
        "events",
        Map.merge(in_workspace, %{
          "run_id" => run,
          "sequence" => 1,
          "node_event_id" => Ecto.UUID.bingenerate(),
          "type" => "dev.qory.run.started",
          "time" => now,
          "received_at" => now,
          "data" => %{"about" => %{"kind" => "write-specs", "title" => "fix-checks"}}
        })
      )

    # The queue wrote the run's harness walk.
    [[harness]] =
      Repo.query!("SELECT id FROM run_harnesses WHERE dispatch_run_id = $1", [dispatch_run_id]).rows

    set!("run_harnesses", harness, %{
      "workflow" => "plan-the-build",
      "workflow_levels" => %{"implement-changes" => "write", "review-changes" => "read"},
      "non_judging_workflows" => ["review-changes", "capture-demos"]
    })

    shared =
      insert!(
        "shared_run_sessions",
        Map.merge(timed, %{
          "dispatch_run_id" => dispatch_run_id,
          "sequence" => 1,
          "stage_entry" => 0,
          "round" => 1,
          "workflow" => "write-technical-decisions",
          "response" => %{"next" => "session", "session" => 2, "workflow" => "make-mockups"}
        })
      )

    record =
      insert!(
        "session_records",
        Map.merge(timed, %{"run_id" => run, "session_number" => 1, "workflow" => "fix-checks"})
      )

    artifact =
      insert!(
        "artifacts",
        Map.merge(in_workspace, %{
          "work_item_id" => uuid(work_item.id),
          "public_id" => "af_0000000000000000",
          "type" => "plan"
        })
      )

    version =
      insert!(
        "artifact_versions",
        Map.merge(in_workspace, %{
          "artifact_id" => artifact,
          "public_id" => "av_0000000000000000",
          "number" => 1,
          "writer" => "person",
          "workflow" => "review-changes"
        })
      )

    process_version =
      insert!(
        "process_versions",
        Map.merge(timed, %{
          "public_id" => "pv_0000000000000000",
          "number" => 99,
          "status" => "past",
          "document" => process("explore-a-ticket", "review-changes", "review-verification"),
          "template" => %{"commit" => "abc", "workflow" => "plan-the-build"}
        })
      )

    skip =
      insert!(
        "stage_skips",
        Map.merge(in_workspace, %{
          "work_item_id" => uuid(work_item.id),
          "stage_id" => "st_0000000000",
          "process_version_id" => process_version,
          "take_in" => 1,
          "round" => 1,
          "after_attempt" => 0,
          "stage_entry" => 0,
          "workflow" => "make-a-small-change",
          "reason" => "first_attempt_passed",
          "cause_entry" => "implement-changes"
        })
      )

    template =
      insert!("type_template_versions", %{
        "type" => "qory.example",
        "number" => 9999,
        "updated_at" => now,
        "document" => process("explore-a-ticket", "triage-review", "fix-checks")
      })

    time_limit =
      insert!(
        "time_limits",
        Map.merge(timed, %{"workflow" => "capture-demos", "minutes" => 30})
      )

    near_miss =
      insert!(
        "time_limits",
        Map.merge(timed, %{"workflow" => "explore-a-ticket-2", "minutes" => 30})
      )

    choice =
      insert!(
        "model_choices",
        Map.merge(timed, %{"workflow" => "write-specs", "tiers" => %{"light" => "model-a"}})
      )

    stack = insert!("stacks", Map.merge(timed, %{"workflow" => "verify-a-ticket"}))

    audit =
      insert!("audit_entries", %{
        "organisation_id" => organisation,
        "actor_kind" => "instance",
        "action" => "model_choice.write",
        "subject_kind" => "workspace",
        "details" => %{"level" => 4, "workflow" => "write-specs"},
        "before" => %{"workflow" => "review-verification"},
        "after" => %{"workflow" => "shape-a-ticket"}
      })

    item_event =
      insert!(
        "work_item_events",
        Map.merge(in_workspace, %{
          "work_item_id" => uuid(work_item.id),
          "kind" => "taken_in",
          "actor_kind" => "instance",
          "at" => now,
          "data" => %{"before" => %{"stage_workflow" => "verify-a-ticket"}}
        })
      )

    [
      {"dispatch_runs", "workflow", dispatch_run_id, "implement-changes", "implement-plan"},
      {"dispatch_runs", "harness_record", dispatch_run_id,
       %{"commit" => "abc", "workflow" => "make-mockups"},
       %{"commit" => "abc", "workflow" => "draw-mockups"}},
      {"work_items", "stage_workflow", uuid(work_item.id), "shape-a-ticket",
       "write-specification"},
      {"workspaces", "declared_workflows", workspace,
       ["explore-a-ticket", "review-verification", "fix-checks"],
       ["analyze-request", "review-verification", "fix-failed-checks"]},
      {"workspaces", "declared_access", workspace,
       %{"explore-a-ticket" => "read", "write-demo-scenarios" => "write"},
       %{"analyze-request" => "read", "write-demo-scenarios" => "write"}},
      {"workspaces", "declared_names", workspace,
       %{"plan-the-build" => "Plan", "write-acceptance-checks" => "Checks"},
       %{"plan-implementation" => "Plan", "write-acceptance-checks" => "Checks"}},
      {"runs", "about_kind", run, "verify-a-ticket", "verify-implementation"},
      {"runs", "session_settings", run,
       %{
         "0" => %{"workflow" => "make-a-small-change"},
         "1.0" => %{"workflow" => "review-a-small-change", "model_choice" => "triage-review"}
       },
       %{
         "0" => %{"workflow" => "implement-fast-track"},
         "1.0" => %{"workflow" => "review-fast-track", "model_choice" => "triage-review"}
       }},
      {"runs", "run_settings", run, %{"workflow" => "capture-demos"},
       %{"workflow" => "record-demos"}},
      {"runs", "registration_about", run, %{"kind" => "triage-review"},
       %{"kind" => "analyze-feedback"}},
      {"events", "data", event, %{"about" => %{"kind" => "write-specs", "title" => "fix-checks"}},
       %{"about" => %{"kind" => "write-requirements", "title" => "fix-checks"}}},
      {"run_harnesses", "workflow", harness, "plan-the-build", "plan-implementation"},
      {"run_harnesses", "workflow_levels", harness,
       %{"implement-changes" => "write", "review-changes" => "read"},
       %{"implement-plan" => "write", "review-implementation" => "read"}},
      {"run_harnesses", "non_judging_workflows", harness, ["review-changes", "capture-demos"],
       ["review-implementation", "record-demos"]},
      {"shared_run_sessions", "workflow", shared, "write-technical-decisions",
       "record-technical-decisions"},
      {"shared_run_sessions", "response", shared,
       %{"next" => "session", "session" => 2, "workflow" => "make-mockups"},
       %{"next" => "session", "session" => 2, "workflow" => "draw-mockups"}},
      {"session_records", "workflow", record, "fix-checks", "fix-failed-checks"},
      {"artifact_versions", "workflow", version, "review-changes", "review-implementation"},
      {"process_versions", "document", process_version,
       process("explore-a-ticket", "review-changes", "review-verification"),
       process("analyze-request", "review-implementation", "review-verification")},
      {"process_versions", "template", process_version,
       %{"commit" => "abc", "workflow" => "plan-the-build"},
       %{"commit" => "abc", "workflow" => "plan-implementation"}},
      {"stage_skips", "workflow", skip, "make-a-small-change", "implement-fast-track"},
      {"stage_skips", "cause_entry", skip, "implement-changes", "implement-plan"},
      {"type_template_versions", "document", template,
       process("explore-a-ticket", "triage-review", "fix-checks"),
       process("analyze-request", "analyze-feedback", "fix-failed-checks")},
      {"time_limits", "workflow", time_limit, "capture-demos", "record-demos"},
      {"time_limits", "workflow", near_miss, "explore-a-ticket-2", "explore-a-ticket-2"},
      {"model_choices", "workflow", choice, "write-specs", "write-requirements"},
      {"stacks", "workflow", stack, "verify-a-ticket", "verify-implementation"},
      {"audit_entries", "details", audit, %{"level" => 4, "workflow" => "write-specs"},
       %{"level" => 4, "workflow" => "write-requirements"}},
      {"audit_entries", "before", audit, %{"workflow" => "review-verification"},
       %{"workflow" => "review-verification"}},
      {"audit_entries", "after", audit, %{"workflow" => "shape-a-ticket"},
       %{"workflow" => "write-specification"}},
      {"work_item_events", "data", item_event,
       %{"before" => %{"stage_workflow" => "verify-a-ticket"}},
       %{"before" => %{"stage_workflow" => "verify-implementation"}}}
    ]
  end

  test "up writes the new ids in every table; down writes the old ids back" do
    down!()
    rows = old_rows()

    up!()

    for {table, column, id, _before, after_} <- rows do
      assert {table, column, value(table, column, id)} == {table, column, after_}
    end

    down!()

    for {table, column, id, before, _after} <- rows do
      assert {table, column, value(table, column, id)} == {table, column, before}
    end

    up!()
  end

  test "up keeps the row and the key of the new id where a place has both ids" do
    down!()
    scope = scope_fixture()
    workspace = uuid(scope.workspace.id)
    now = NaiveDateTime.utc_now()

    place = %{
      "organisation_id" => uuid(scope.organisation.id),
      "workspace_id" => workspace,
      "updated_at" => now
    }

    insert!("stacks", Map.put(place, "workflow", "review-changes"))
    new = insert!("stacks", Map.put(place, "workflow", "review-implementation"))

    set!("workspaces", workspace, %{
      "declared_access" => %{"review-changes" => "read", "review-implementation" => "write"},
      "declared_workflows" => ["review-changes", "review-implementation"]
    })

    up!()

    assert Repo.query!("SELECT id FROM stacks WHERE workspace_id = $1", [workspace]).rows ==
             [[new]]

    assert value("workspaces", "declared_access", workspace) == %{
             "review-implementation" => "write"
           }

    assert value("workspaces", "declared_workflows", workspace) == ["review-implementation"]
  end
end
