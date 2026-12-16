defmodule Apiary.WorkItems.ProcessRowsMigrationTest do
  # The migration that keeps a work item's place in each process (`work_item_processes`)
  # runs down and up again inside the test's transaction, which rolls it all back: up gives
  # each work item in a stage the row of its process. The later migration that drops the
  # place columns of `work_items` runs down first, so the work items have them, and the
  # table of gate marks, which refers to the rows, and the running index, which reads
  # `ended_at`, before that. Not async: the migration
  # creates a table that other tests write.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo}
  alias Apiary.Processes.Version
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is shown only when a test fails.
  @moduletag :capture_log
  @moduletag needs: :workflow_model

  @migration {20_261_220_090_000, Apiary.Repo.Migrations.KeepAWorkItemSPlaceInEachProcess,
              "keep_a_work_item_s_place_in_each_process"}
  @drop {20_261_220_120_000, Apiary.Repo.Migrations.DropThePlaceColumnsOfAWorkItem,
         "drop_the_place_columns_of_a_work_item"}
  @starts {20_261_223_090_000, Apiary.Repo.Migrations.StartProcessesOnTheirStarts,
           "start_processes_on_their_starts"}
  @gate_views {20_261_223_093_700, Apiary.Repo.Migrations.KeepWhenAPersonLastSawAGateAsk,
               "keep_when_a_person_last_saw_a_gate_ask"}
  @running {20_261_224_093_000, Apiary.Repo.Migrations.KeepOnlyLiveRowsInTheRunningIndex,
            "keep_only_live_rows_in_the_running_index"}
  @options [log: false, migration_lock: false]

  @deliver "pr_0000000001"
  @fix "pr_0000000002"
  @fix_stage "st_00000000f1"

  setup_all do
    for {version, migration, name} <- [@migration, @drop, @starts, @gate_views, @running],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  defp place!(work_item, stage_id) do
    fields = [
      stage_id: stage_id,
      stage_state: :at_gate,
      stage_round: 2,
      stage_entered_at: DateTime.utc_now(),
      stage_entry: 1,
      loop_entry: 0,
      stage_loop_rounds: %{"0" => 2},
      stage_workflow: "implement-plan"
    ]

    Repo.update_all(from(w in "work_items", where: w.id == type(^work_item.id, :binary_id)),
      set: Keyword.update!(fields, :stage_state, &Atom.to_string/1)
    )

    struct!(work_item, fields)
  end

  # The columns that the first migration makes, which the later ones keep.
  defp rows(work_item),
    do:
      Repo.all(
        from p in WorkItemProcess,
          where: p.work_item_id == ^work_item.id,
          select:
            struct(p, [
              :id,
              :process_id,
              :organisation_id,
              :workspace_id | WorkItemProcess.place_fields()
            ])
      )

  defp place(row), do: Map.take(row, WorkItemProcess.place_fields())

  defp ended_at(work_item),
    do:
      Repo.one!(
        from p in WorkItemProcess, where: p.work_item_id == ^work_item.id, select: p.ended_at
      )

  test "each work item in a stage gets the row of its process, in a v1 and a v2 file" do
    down!(@gate_views)
    down!(@running)
    down!(@starts)
    down!(@drop)
    %{scope: one} = sign_up_fixture()
    v1 = Processes.current(one.workspace)
    [%{"id" => first} | _rest] = v1.document["stages"]
    in_v1 = place!(work_item_fixture(one), first)
    unplaced = work_item_fixture(one)

    %{scope: two} = sign_up_fixture()
    v2 = Processes.current(two.workspace)

    document = %{
      "schema" => "qory.process/v2",
      "processes" => [
        %{"id" => @deliver, "stages" => v2.document["stages"]},
        %{"id" => @fix, "stages" => [%{"id" => @fix_stage, "name" => "Fix"}]}
      ]
    }

    Repo.update_all(from(v in Version, where: v.id == ^v2.id), set: [document: document])
    v2 = Repo.get!(Version, v2.id)
    in_v2 = place!(work_item_fixture(two), @fix_stage)
    in_no_process = place!(work_item_fixture(two), "st_0000000099")

    down!(@migration)
    up!(@migration)

    v1_id = Processes.process_id(v1, first)
    assert v1_id =~ ~r/\Apr_[0-9a-hjkmnp-tv-z]{10}\z/
    assert [%WorkItemProcess{process_id: ^v1_id} = row] = rows(in_v1)
    assert place(row) == place(in_v1)
    assert {row.organisation_id, row.workspace_id} == {in_v1.organisation_id, in_v1.workspace_id}

    assert Processes.process_id(v2, @fix_stage) == @fix
    assert [%WorkItemProcess{process_id: @fix} = row] = rows(in_v2)
    assert place(row) == place(in_v2)

    assert rows(unplaced) == []
    assert rows(in_no_process) == []
  end

  test "rolled back, the drop gives each work item the place columns its row has" do
    %{scope: scope} = sign_up_fixture()
    [%{"id" => first} | _rest] = Processes.current(scope.workspace).document["stages"]
    placed = work_item_fixture(scope)

    Apiary.StagesFixtures.place_row!(placed.id,
      stage_id: first,
      stage_state: :at_gate,
      stage_round: 2,
      stage_entered_at: DateTime.utc_now(),
      stage_entry: 1,
      loop_entry: 0,
      stage_loop_rounds: %{"0" => 2},
      stage_workflow: "implement-plan"
    )

    unplaced = work_item_fixture(scope)
    down!(@running)
    down!(@starts)
    down!(@drop)

    assert %{stage_id: ^first, stage_round: 2} = columns("work_items", placed)
    assert columns("work_items", placed) == columns("work_item_processes", placed)

    assert %{stage_id: nil, stage_state: nil, stage_loop_rounds: %{}} =
             columns("work_items", unplaced)
  end

  test "the running index keeps only live rows, and down keeps every running row" do
    assert running_index() =~ "ended_at IS NULL"
    down!(@running)
    refute running_index() =~ "ended_at"
    up!(@running)
    assert running_index() =~ "ended_at IS NULL"
  end

  defp running_index do
    %{rows: [[definition]]} =
      Repo.query!(
        "SELECT indexdef FROM pg_indexes WHERE indexname = 'work_item_processes_running_index'"
      )

    definition
  end

  # The place columns of `table` for the work item, as the database has them.
  defp columns("work_items", work_item),
    do: one!(from(w in "work_items", where: w.id == type(^work_item.id, :binary_id)))

  defp columns("work_item_processes", work_item),
    do:
      one!(
        from(p in "work_item_processes",
          where: p.work_item_id == type(^work_item.id, :binary_id)
        )
      )

  defp one!(query),
    do: Repo.one!(from(r in query, select: map(r, ^WorkItemProcess.place_fields())))

  test "the starts keep each work item's row as its taken-in row, and down keeps it alone" do
    %{scope: scope} = sign_up_fixture()
    [%{"id" => first} | _rest] = Processes.current(scope.workspace).document["stages"]
    placed = work_item_fixture(scope)
    Apiary.StagesFixtures.place_row!(placed.id, stage_id: first, stage_state: :at_gate)
    [taken_in] = rows(placed)
    done = work_item_fixture(scope)
    Apiary.StagesFixtures.place_row!(done.id, stage_id: first, stage_state: :done)
    closed = work_item_fixture(scope)
    Apiary.StagesFixtures.place_row!(closed.id, stage_id: first, stage_state: :at_gate)
    closed_at = DateTime.utc_now()

    Repo.update_all(from(w in WorkItem, where: w.id == ^closed.id),
      set: [state: :closed, closed_at: closed_at]
    )

    down!(@starts)
    up!(@starts)
    assert Repo.get!(WorkItem, placed.id).taken_in_work_item_process_id == taken_in.id

    # The row of a work item that finished or was closed has ended; a live one has not.
    assert ended_at(placed) == nil
    assert %DateTime{} = ended_at(done)
    assert DateTime.compare(ended_at(closed), closed_at) == :eq

    # A row of another process goes on down; the taken-in row stays.
    Repo.insert!(%WorkItemProcess{
      organisation_id: placed.organisation_id,
      workspace_id: placed.workspace_id,
      work_item_id: placed.id,
      process_id: @fix,
      stage_id: @fix_stage
    })

    down!(@starts)
    assert [%{id: id}] = rows(placed)
    assert id == taken_in.id
    up!(@starts)
  end
end
