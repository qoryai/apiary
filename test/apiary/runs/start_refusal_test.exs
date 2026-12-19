defmodule Apiary.Runs.StartRefusalTest do
  # A run its gateway refused at the start, as its stage's lines say it
  # (`Apiary.Runs.StartRefusal`, `Apiary.Stages.StopCause`): a run that needs a wall, one
  # its machine could not start, and two credentials that sign in to one host, named as
  # the person knows them. The refusals are the gateway's `dev.qory.run.refused`: the data
  # of Forager's fixtures where the contract has one, and each event's data passes the
  # vendored schema (`.forager-contract-ref`).
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.ForagerSchemas
  alias Apiary.Runs.{ModelKey, Run, RunSecrets, StartRefusal}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope, %{name: "build-pool"})
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{scope: scope, key: key}
  end

  @root Path.expand("../../..", __DIR__)
  @schema "events/run.refused.schema.json"

  # The data of the one event of Forager's fixture `batch/<file>`.
  defp fixture_data!(file) do
    path = "test/fixtures/forager-contract/batch/" <> file
    assert path in Apiary.ContractFixtures.vendored(), path

    [%{"type" => "dev.qory.run.refused", "data" => data}] =
      Jason.decode!(File.read!(Path.join(@root, path)))

    data
  end

  # A run handed over under the scope's key, on the pool of `place`, that its gateway
  # refused with `data`, which passes the schema: the registered run, the run of the queue
  # ended `run_refused` and its work item.
  defp refused!(ctx, %{"code" => code} = data, place \\ :workspace) do
    assert ForagerSchemas.validate(@schema, data) == :ok

    %{run: run, dispatch: dispatch} = handed_over_fixture(ctx.scope, ctx.key)

    if place == :instance do
      pool =
        Repo.one(
          from n in Apiary.Nodes.Node, where: is_nil(n.organisation_id) and n.kind == :pool
        ) ||
          instance_pool_fixture(%{name: "qory-pool"})

      {1, _rows} =
        Repo.update_all(from(d in Dispatch, where: d.id == ^dispatch.id), set: [pool_id: pool.id])
    end

    event_fixture(run, 1, "run.refused", data)

    dispatch_run =
      DispatchRun
      |> Repo.get!(run.dispatch_run_id)
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_refused, end_detail: code)
      |> Repo.update!()

    {run, dispatch_run, Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))}
  end

  defp secret_row!(%Run{id: run_id}, position, placeholder) do
    Repo.insert!(%RunSecrets{
      run_id: run_id,
      position: position,
      kind: :credential,
      name: "secret-#{position}",
      fingerprint: :binary.copy(<<position>>, 32),
      apply: [%{"hosts" => ["npm.example.com"], "scheme" => "bearer"}],
      placeholder: placeholder
    })
  end

  test "a run that needs a wall, on the workspace's machines, asks their admin for one", ctx do
    {_run, dispatch_run, work_item} = refused!(ctx, fixture_data!("refused-wall-required.json"))

    assert StartRefusal.of(dispatch_run) == :wall_required

    assert StopCause.text(dispatch_run, work_item) ==
             "The stage did not start: it needs a wall, and the machine has none.\n" <>
               "Ask the admin of your machines to set a wall in forager.yaml, then run Explore again."
  end

  test "a run that needs a wall, on the machines shared with every workspace, asks for support",
       ctx do
    {_run, dispatch_run, work_item} =
      refused!(ctx, %{"code" => "wall_required", "names" => ["tools"]}, :instance)

    assert StopCause.text(dispatch_run, work_item) ==
             "The stage did not start: it needs a wall, and the machine has none.\n" <>
               "Contact support."
  end

  test "a run its machine could not start asks for support with the run's number", ctx do
    {run, dispatch_run, work_item} = refused!(ctx, fixture_data!("refused-internal.json"))

    assert StopCause.text(dispatch_run, work_item) ==
             "The stage did not start: its machine could not start it.\n" <>
               "Contact support with run #{Run.number_ref(run.number)}."
  end

  test "two secrets that sign in to one host are named, and the fix is on the Secrets and variables page",
       ctx do
    {run, dispatch_run, work_item} =
      refused!(ctx, %{"code" => "credential_conflict", "names" => ["secret-1", "secret-2"]})

    secret_row!(run, 1, "NPM_TOKEN")
    secret_row!(run, 2, "NPM_READ_TOKEN")

    assert StartRefusal.of(dispatch_run) ==
             {:credential_conflict, {:secret, "NPM_TOKEN"}, {:secret, "NPM_READ_TOKEN"}}

    assert StopCause.text(dispatch_run, work_item) ==
             "The stage did not start: NPM_TOKEN and NPM_READ_TOKEN sign in to the same host.\n" <>
               "Give each its own paths, or remove one, on the Secrets and variables page, then run Explore again."
  end

  test "a secret that signs in to a model key's host names the key as the Model keys page does",
       ctx do
    {:ok, provider} =
      Apiary.Connections.create_provider(
        ctx.scope,
        %{provider: "anthropic", keys: [%{value_id: "main", value: "sk-fixture-key-0123"}]},
        :workspace
      )

    value = Repo.get_by!(Apiary.Secrets.Value, secret_id: provider.secret_id)

    {run, dispatch_run, work_item} =
      refused!(ctx, %{"code" => "credential_conflict", "names" => ["anthropic-1", "secret-1"]})

    secret_row!(run, 1, "ANTHROPIC_PROXY_TOKEN")

    Repo.insert!(%ModelKey{
      run_id: run.id,
      position: 1,
      name: "anthropic-1",
      secret_value_id: value.id,
      connection_id: provider.id,
      chain: "organisation",
      api: %{"format" => "anthropic", "endpoint" => "https://api.example.com", "auth" => %{}},
      pause_for_s: 60
    })

    assert StopCause.text(dispatch_run, work_item) ==
             "The stage did not start: ANTHROPIC_PROXY_TOKEN signs in to the same host as the model key #{provider.name} · …0123.\n" <>
               "Change ANTHROPIC_PROXY_TOKEN's hosts or paths on the Secrets and variables page, then run Explore again."
  end

  test "a conflict with no secret, or names the run does not have, reads as a code Qory Apiary does not know",
       ctx do
    {_run, dispatch_run, work_item} =
      refused!(ctx, %{"code" => "credential_conflict", "names" => ["work-1", "push-1"]})

    assert StartRefusal.of(dispatch_run) == nil

    assert StopCause.text(dispatch_run, work_item) =~
             "The stage did not start. Qory Apiary cannot describe the cause (code credential_conflict)."
  end

  # Forager's fixture of the gateway's answer: two harness entries, no secret among them.
  test "the conflict of Forager's fixture, and one credential's two apply items, read as a code Qory Apiary does not know",
       ctx do
    path = "test/fixtures/forager-contract/link/link-refusal-credential-conflict.json"
    assert path in Apiary.ContractFixtures.vendored()

    %{"error" => "credential_conflict", "names" => names, "from" => "gateway"} =
      Jason.decode!(File.read!(Path.join(@root, path)))

    for names <- [names, ["secret-1"]] do
      {_run, dispatch_run, _work_item} =
        refused!(ctx, %{"code" => "credential_conflict", "names" => names})

      assert StartRefusal.of(dispatch_run) == nil, inspect(names)
    end
  end

  test "the schema takes the three codes with no status, and refuses a value in place of a code" do
    for code <- ~w(wall_required internal credential_conflict) do
      assert ForagerSchemas.validate(@schema, %{"code" => code}) == :ok, code
    end

    assert {:error, _} = ForagerSchemas.validate(@schema, %{"code" => "not_a_forager_code"})
    assert {:error, _} = ForagerSchemas.validate(@schema, %{"code" => "internal", "names" => []})
  end
end
