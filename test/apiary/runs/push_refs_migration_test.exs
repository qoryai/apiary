defmodule Apiary.Runs.PushRefsMigrationTest do
  # The migration that lists the refs of a push entry, run down and up again inside the
  # test's transaction, which rolls it all back: up turns each stored `push_ref` into
  # `push_refs`, a list of that one ref, in `apply` and in `issued_apply`, and takes a push
  # entry only with such a list on every apply item; down turns each list of one ref back,
  # and refuses while an item has more than one. Not async: it changes the schema under
  # other tests.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :factory

  import Apiary.OrganisationsFixtures

  alias Apiary.Runs.{RunCredential, RunCredentialIssue, RunCredentials, WorkCredential}
  alias Apiary.WorkItems.WorkItem

  @version 20_261_210_090_000
  @migration Apiary.Repo.Migrations.ListTheRefsOfAPushCredentialEntry

  @apply [
    %{"hosts" => ["git.example.com"], "scheme" => "bearer", "paths" => ["/{target.path}/*"]}
  ]
  @ref "refs/heads/qory/wi_0123456789abcdef"

  setup_all do
    if not Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_list_the_refs_of_a_push_credential_entry.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  # The constraint that refuses the write of `fun`, as the schema's insert or a statement
  # raises it.
  defp refused(constraint, fun) do
    named =
      try do
        fun.()
        nil
      rescue
        error in Ecto.ConstraintError -> error.constraint
        error in Postgrex.Error -> error.postgres.constraint
      end

    assert named == constraint
  end

  # A claimed run with its work entry, and the push entry its claim would add.
  setup do
    %{scope: scope} = sign_up_fixture()
    ctx = Apiary.SealedRunsFixtures.sealed_run_fixture(scope, work: @apply)
    work = Repo.get_by!(RunCredential, run_id: ctx.run.id, purpose: :work)
    item = %WorkItem{public_id: "wi_0123456789abcdef"}
    push = RunCredentials.push_from(work, :write, item)
    %{run: ctx.run, work: work, push: %{Ecto.put_meta(push, state: :built) | id: nil}}
  end

  # Writes `value`, any JSON, to `column` of the run's push entry, past the schema.
  defp set!(run, column, value) do
    Repo.query!(
      "UPDATE run_credentials SET #{column} = $1::text::jsonb WHERE run_id = $2 AND purpose = 'push'",
      [Jason.encode!(value), Ecto.UUID.dump!(run.id)]
    )
  end

  defp entry(run, name), do: Repo.get_by!(RunCredential, run_id: run.id, name: name)

  test "up turns each stored push_ref into push_refs, and down turns it back", ctx do
    Repo.insert!(ctx.push)
    [item] = ctx.push.apply
    assert item["push_refs"] == [@ref]
    work = entry(ctx.run, "work-1")

    down!()

    assert [%{"push_ref" => @ref} = old] = entry(ctx.run, "push-1").apply
    refute Map.has_key?(old, "push_refs")
    assert Map.delete(old, "push_ref") == Map.delete(item, "push_refs")

    refused("run_credentials_push_ref_check", fn -> set!(ctx.run, "apply", [item]) end)

    # A row stored before the migration: two items, each with `push_ref`, and the items
    # of its first credential, the second without one.
    first = Map.put(old, "methods", ["GET"])
    second = %{old | "hosts" => ["api.git.example.com"], "push_ref" => "refs/heads/qory/x"}
    bare = Map.delete(second, "push_ref")
    set!(ctx.run, "apply", [first, second])
    set!(ctx.run, "issued_apply", [second, bare])

    # No row has an empty list in either column: the table's checks refuse one, so the
    # rewrite never reads one.
    refused("run_credentials_issued_apply_check", fn -> set!(ctx.run, "issued_apply", []) end)

    refused("run_credentials_values_check", fn ->
      Repo.query!(
        "UPDATE run_credentials SET apply = '[]'::jsonb WHERE run_id = $1 AND purpose = 'work'",
        [Ecto.UUID.dump!(ctx.run.id)]
      )
    end)

    up!()

    listed = fn item ->
      item |> Map.delete("push_ref") |> Map.put("push_refs", [item["push_ref"]])
    end

    push = entry(ctx.run, "push-1")
    assert push.apply == [listed.(first), listed.(second)]
    assert push.issued_apply == [listed.(second), bare]
    assert entry(ctx.run, "work-1") == work

    # A renewal's items, as the check forms them from the migrated entry, are those kept
    # at the run's start; items with `push_ref` are not.
    issued = fn apply ->
      %RunCredentialIssue{value: fn -> "t" end, expires_at: nil, apply: apply}
    end

    assert WorkCredential.keep(%{row: push, issued: issued.([listed.(second), bare])}) == :ok

    assert WorkCredential.keep(%{row: push, issued: issued.([second, bare])}) ==
             {:error, :apply_moved}

    refused("run_credentials_push_refs_check", fn -> set!(ctx.run, "apply", [first]) end)

    down!()

    push = entry(ctx.run, "push-1")
    assert push.apply == [first, second]
    assert push.issued_apply == [second, bare]
    assert entry(ctx.run, "work-1") == work

    up!()
  end

  test "down refuses while an item has more than one ref", ctx do
    Repo.insert!(ctx.push)
    [item] = ctx.push.apply
    two = Map.put(item, "push_refs", [@ref, "refs/heads/feature/login"])

    for column <- ~w(apply issued_apply) do
      set!(ctx.run, column, [item, two])

      error = assert_raise(Postgrex.Error, &down!/0)

      assert error.postgres.message =~
               "more than one ref in the push_refs of an item of #{column}"

      set!(ctx.run, column, [item])
    end

    down!()
    up!()
    assert entry(ctx.run, "push-1").apply == [item]
  end

  test "up takes a push entry only with one ref or more, none empty, on every apply item",
       ctx do
    item = hd(ctx.push.apply)
    bare = Map.delete(item, "push_refs")
    refs = fn value -> Map.put(item, "push_refs", value) end

    for apply <- [
          [bare],
          [item, bare],
          [Map.put(bare, "push_ref", @ref)],
          [refs.([])],
          [refs.([""])],
          [refs.([@ref, ""])],
          [refs.([7])],
          [refs.([nil])],
          [refs.(@ref)],
          [refs.(nil)],
          []
        ] do
      refused("run_credentials_push_refs_check", fn ->
        Repo.insert!(%{ctx.push | apply: apply})
      end)
    end

    Repo.insert!(%{ctx.push | apply: [item, refs.(["refs/heads/qory/x", @ref])]})

    # Values the schema's list of maps does not take are written as they are: a ref that is
    # not a string, and an item that is not an object.
    for apply <- [
          [refs.([["a"]])],
          [refs.([true])],
          [refs.([%{"a" => "b"}])],
          [refs.(%{"a" => "b"})],
          [refs.(["a"]), []],
          [[refs.(["a"])]],
          [refs.(["a"]), "a"],
          [refs.(["a"]), nil]
        ] do
      refused("run_credentials_push_refs_check", fn -> set!(ctx.run, "apply", apply) end)
    end

    # An apply value that is not an array: an object, a string, a number, a JSON null.
    for value <- [%{"push_refs" => ["a"]}, "a", 7, nil] do
      refused("run_credentials_push_refs_check", fn -> set!(ctx.run, "apply", value) end)
    end

    assert %{num_rows: 1} = set!(ctx.run, "apply", [refs.(["a"]), refs.(["b", "c"])])

    # The work entry has no push_refs, and stays valid.
    assert [%{"hosts" => _} = work_item] = entry(ctx.run, "work-1").apply
    refute Map.has_key?(work_item, "push_refs")
  end
end
