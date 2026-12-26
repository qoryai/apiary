defmodule Apiary.Runs.PushedResultMigrationTest do
  # The migrations that widen the checks on a pushed commit and on a place's pushed
  # head, run down and up again inside the test's transaction, which rolls it all back.
  # They change tables under every other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is kept from the output and shown
  # only when a test fails.
  @moduletag :capture_log

  import Apiary.OrganisationsFixtures

  @commits {20_261_231_130_000, Apiary.Repo.Migrations.KeepAPushedResultOfAnyForm,
            "keep_a_pushed_result_of_any_form"}
  @heads {20_261_231_130_100, Apiary.Repo.Migrations.KeepAPushedHeadOfAnyForm,
          "keep_a_pushed_head_of_any_form"}
  @validate {20_261_231_130_200, Apiary.Repo.Migrations.ValidateTheChecksOfAPushedResult,
             "validate_the_checks_of_a_pushed_result"}

  @commit String.duplicate("a", 40)
  @long_commit String.duplicate("b", 64)

  setup_all do
    for {version, migration, name} <- [@commits, @heads, @validate],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  # Whether each of the two checks is validated, by name.
  defp validated do
    %{rows: rows} =
      Repo.query!("""
      SELECT conname, convalidated FROM pg_constraint
      WHERE conname IN ('run_pushed_commits_commit_check', 'write_places_pushed_head_check')
      """)

    Map.new(rows, fn [name, validated] -> {name, validated} end)
  end

  defp both(validated),
    do: %{
      "run_pushed_commits_commit_check" => validated,
      "write_places_pushed_head_check" => validated
    }

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, run: Apiary.RunEventsFixtures.run_fixture(scope)}
  end

  # A pushed commit and a place's head, `ref` each, as a report writes them.
  defp push!(%{scope: scope, run: run}, sequence, ref) do
    Repo.insert!(%Apiary.Runs.PushedCommit{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      run_id: run.id,
      sequence: sequence,
      collection: "R_1",
      write_path: "place",
      system: "forge",
      path: "acme/shop",
      commit: ref,
      at: DateTime.utc_now()
    })

    Repo.insert!(%Apiary.Dispatches.WritePlace{
      organisation_id: scope.organisation.id,
      collection: "R_1",
      path: "place-#{sequence}",
      pushed_head: ref,
      pushed_at: DateTime.utc_now()
    })
  end

  defp kept do
    commits = Repo.all(from c in Apiary.Runs.PushedCommit, order_by: c.sequence, select: c.commit)

    heads =
      Repo.all(
        from p in Apiary.Dispatches.WritePlace,
          order_by: p.path,
          select: {p.pushed_head, not is_nil(p.pushed_at)}
      )

    {commits, heads}
  end

  test "commit ids are written before, between and after them; the rows there stay", ctx do
    Enum.each([@validate, @heads, @commits], &down!/1)
    assert validated() == both(true)
    push!(ctx, 1, @commit)

    Enum.each([@commits, @heads], &up!/1)
    # Added without a scan of the rows.
    assert validated() == both(false)
    push!(ctx, 2, @long_commit)

    up!(@validate)
    assert validated() == both(true)
    push!(ctx, 3, @commit <> String.duplicate("c", 24))

    assert {[@commit, @long_commit, _third], [{@commit, true}, {@long_commit, true}, _head]} =
             kept()
  end

  test "rolled back, a reference that is no commit id is gone, and commit ids stay", ctx do
    push!(ctx, 1, @commit)
    push!(ctx, 2, "reply-7")

    Enum.each([@validate, @heads, @commits], &down!/1)

    assert kept() == {[@commit], [{@commit, true}, {nil, false}]}
    Enum.each([@commits, @heads, @validate], &up!/1)
  end

  test "an empty reference and one over 256 bytes are refused", ctx do
    push!(ctx, 1, String.duplicate("r", 256))

    for ref <- ["", String.duplicate("r", 257)],
        {table, column} <- [{"run_pushed_commits", "commit"}, {"write_places", "pushed_head"}] do
      # A savepoint of the test's transaction, rolled back.
      assert {:error, %Postgrex.Error{postgres: %{code: :check_violation}}} =
               Repo.query("UPDATE #{table} SET #{column} = $1", [ref], mode: :savepoint)
    end
  end
end
