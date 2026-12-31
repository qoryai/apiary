defmodule Apiary.Dispatches.WireTest do
  # The bodies a node pool's starter posts, read as the provisioner contract has them:
  # every request fixture vendored from the commit in
  # `test/fixtures/contract/provisioner/v1/.contract-ref`, valid and invalid, and each
  # field refused in turn, with members twice and integers written with a fraction;
  # members the schema does not define, ignored; and `must_understand`.
  use ExUnit.Case, async: true

  alias Apiary.Dispatches.Wire
  alias Apiary.MustUnderstandPointers, as: Pointers

  @vendored Path.expand("../../fixtures/contract", __DIR__)
  @contract Path.join(@vendored, "provisioner/v1")
  @fixtures Path.join(@contract, "fixtures")
  @base "https://qory.dev/contracts/"

  # The vendored schemas, by their URL under the contracts' base: the provisioner
  # contract's, the run contract's documents and next-session call under `run/v1/`, and
  # the integration contract's they refer to under `integration/v1/`; and Forager's,
  # which the documents' `run_settings` and the next-session call refer to, from
  # Forager's contract directory (`Apiary.ContractFixtures.contract_dir/0`), so a test
  # that builds a run schema is tagged `:contract`. Nothing is fetched.
  defmodule Resolver do
    @moduledoc false
    @behaviour JSV.Resolver

    @base "https://qory.dev/contracts/"

    @impl JSV.Resolver
    def resolve(@base <> path, roots) do
      Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
        file = Path.expand(path, root)

        with true <- String.starts_with?(file, root <> "/"),
             {:ok, body} <- File.read(file),
             {:ok, schema} <- Jason.decode(body) do
          {:ok, schema}
        else
          _ -> nil
        end
      end)
    end

    def resolve(url, _roots), do: {:error, {:not_vendored, url}}
  end

  # The schema a fixture is held to: its directory's, or, for one under `invalid/` or
  # `closed/`, the schema its name starts with, the longest that matches.
  @schemas ~w(claim-answer claim dispatched release machine-log machine-end refusal)

  defp schema_of("invalid/" <> name),
    do: Enum.find(@schemas, &String.starts_with?(name, &1 <> "-"))

  defp schema_of("closed/" <> name),
    do: Enum.find(@schemas, &String.starts_with?(name, &1 <> "-"))

  defp schema_of(path), do: path |> Path.split() |> hd()

  defp validator(schema, contract \\ "provisioner/v1") do
    JSV.build!(%{"$ref" => @base <> "#{contract}/#{schema}.schema.json"},
      resolver: {Resolver, [@vendored | forager()]},
      formats: true
    )
  end

  # The directory of Forager's contracts, when its contract directory is there.
  defp forager do
    case Apiary.ContractFixtures.contract_dir() do
      nil -> []
      dir -> [Path.expand("../..", dir)]
    end
  end

  defp valid?(schema, document), do: match?({:ok, _}, JSV.validate(document, validator(schema)))

  # The request bodies and their readers; the answers' fixtures are Qory Apiary's
  # to write, not to read.
  @readers %{
    "claim" => &Wire.claim/1,
    "dispatched" => &Wire.dispatched/1,
    "release" => &Wire.release/1,
    "machine-log" => &Wire.machine_log/1,
    "machine-end" => &Wire.machine_end/1
  }
  # Each reader's kind, as `Wire.reads/1` takes it.
  @kinds %{
    "claim" => :claim,
    "dispatched" => :dispatched,
    "release" => :release,
    "machine-log" => :machine_log,
    "machine-end" => :machine_end
  }

  defp fixture(path), do: @fixtures |> Path.join(path) |> File.read!()

  defp read(reader, raw) when is_binary(raw) do
    with {:ok, body} <- Wire.decode(raw), do: reader.(body)
  end

  defp read(reader, body), do: read(reader, Jason.encode!(body))

  defp claim(body), do: read(&Wire.claim/1, body)
  defp dispatched(body), do: read(&Wire.dispatched/1, body)
  defp release(body), do: read(&Wire.release/1, body)
  defp machine_log(body), do: read(&Wire.machine_log/1, body)
  defp machine_end(body), do: read(&Wire.machine_end/1, body)

  @claim %{"version" => 1, "time" => "2026-10-15T12:00:00Z", "wait_seconds" => 10}
  @external %{
    "type" => "example-ci",
    "ref" => "run-8812",
    "url" => "https://ci.example.com/acme/shop/runs/8812"
  }
  @dispatched %{"version" => 1, "time" => "2026-10-15T12:00:20Z", "external" => @external}
  @release %{
    "version" => 1,
    "time" => "2026-10-15T12:02:00Z",
    "reason" => "The job could not start."
  }
  # The vendored contracts are at one integrations commit, @integrations_ref: the
  # provisioner, run, explore, integration and diagnostics contracts. The run contract's
  # documents.schema.json in lib/apiary/stacks/, which the harness save reads, is at it too.
  # At f00e38ad:
  # - The provisioner, run and integration contracts are open: a reader ignores a member
  #   that a schema does not define unless must_understand lists it. The fixtures with
  #   such a member are under `closed/`.
  # - A provisioner claim answer allows max_lifetime_minutes up to 10080.
  # - In the integration contract, an apply item has `methods`, and the contract states
  #   what a request with a method outside them gets. A resolve result has `path`.
  #   test/apiary/contract_copies_test.exs checks the integration copies, and the run
  #   schemas read its definitions.
  # - In the run contract, the base of a target is the commit where the work branch of
  #   the take in was cut from the target's history. A findings post may have bases and
  #   no events, and one with neither is refused on `bases`. The snapshot has
  #   work_item.take_in, and the contract states the work item of a next session.
  # - The run documents define deliver, read_targets, shared_run, type_settings, and
  #   time_limit_minutes from 1 to 1440. Every run of the step workflow has run_settings,
  #   whose tiers are light, balanced and thinking.
  # - A workflow of a stack that a harness section defines has before_session, judges,
  #   review_group, runs_locked_checks, plan and tier; time_limit is not one of its
  #   members.
  # - The run contract has the findings calls, the next-session request, its answer with
  #   model_provider_credential_name and a later session's runtime, and its refusals. A
  #   run's outcome has its end codes, next_session_failed and outputs_invalid among them.
  # - The diagnostics contract writes a target as {collection, address?}: the ref of one
  #   of the adapter's collections and, when the place has one, its system and path. It
  #   writes a run's machine type, as its type and name.
  # At 203f06be:
  # - The run documents have no step prebuild: step is workflow alone. A run that builds
  #   its target's environment image has `build`, with environment_ref,
  #   image_destination, one of environment_destination and environment_image, and
  #   largest_prebuilt_image_bytes when the image has a size limit; it needs target. Qory
  #   Apiary lists /build in must_understand whenever it sends build, which the
  #   schema does not check. The outcome's build end codes speak of the build in the run.
  # At a3ece79f:
  # - The outcome has four end codes of a failed build that name the side of its cause:
  #   build_config_missing, build_config_refused and build_commands_failed on the
  #   repository's side, build_platform_failed on Qory's. prebuild_failed is the code of
  #   builds recorded before them.
  # At 53e976cc:
  # - Text only. An environment_ref of a git repository is the object id of its
  #   .devcontainer tree or .devcontainer.json blob; an environment image is one per
  #   workspace and CPU architecture, and environment_image is the workspace's.
  # At 4878906e:
  # - Text only. environment_destination and environment_image both say when the build
  #   uses neither: the environment definition alone does not determine the environment
  #   image, or the definition at the fetched commit is not the one environment_ref names.
  # At 50f713b5:
  # - In the diagnostics contract, the log's text is at most 4 MiB, where it was 1 MiB.
  # At bbb853a0 (#119), for the diagnostics contract only:
  # - A run's state may be paused, in the run diagnostics and in a row of the run list.
  # At be004786 (#123), for the diagnostics contract only:
  # - The run diagnostics list the model keys a run was given, as run.model_keys: each
  #   key's credential name and whether it is the default, and, where the reader reads
  #   them, its provider's name and its label. An item keeps the provider's name after
  #   its key is deleted.
  # At 25f0a6ae (3beac928, #112, #113 and #114):
  # - qory sends the next-session request with session 0, state and reason null, before
  #   session 1 of every run with shared_run, which Qory Apiary sets for every run
  #   of a work item that has a change request. The request may have draft_version, base
  #   and base_version; a request that reports base merged with a base_version replaces
  #   the stored base of the findings.
  # - The integration contract has the work item events of an adapter
  #   (work-item-events.schema.json), the source role's event_kinds, and handed_over on a
  #   change_request entry.
  # - The run documents and the next-session answer may have base_held, which holds the
  #   merge of the base into the change request. Qory Apiary sets it in the documents of
  #   a run that continues a paused session of its stage.
  # - The source role of a description may have change_nouns, the integration's words for
  #   a change request of each of its change_kinds.
  # At e97975d5 (#115 and #116), where the run contract's files are those at 25f0a6ae:
  # - A work item event of an adapter may name its change request with change_ref, a
  #   collection and the adapter's ref of the change there, in place of
  #   change_request_id with target. The events have four more kinds: change.accepted,
  #   change.closed, change.handed_over and change.checks_running. Qory Apiary has no
  #   endpoint for work item events.
  # - Text only, for a change_request entry: previous.address is the newest address the
  #   adapter reported for the change request, and an entry with no previous starts a
  #   new change request.
  # At ca71b8a8 (#117 and #118):
  # - A work item event may have the kind ticket.change_linked, with url, the address of a
  #   change request that the ticket's system links to the work item. Apiary.Facts keeps
  #   it, and Apiary.ChangeRequests.Matching links the change request by it.
  # - The source role of a description may have keys_unique. A start stores it, and
  #   Apiary.ChangeRequests.Matching reads it.
  # - The integration contract has POST /v1/changes-seen (changes-seen.schema.json), with
  #   write_path on a change, the rules that link a change request to a work item, and
  #   the table of key match cases under fixtures/key-match/. Apiary.ChangeRequests.Seen
  #   keeps the change requests, Apiary.ChangeRequests.Matching applies the rules, and
  #   Apiary.ChangeRequests.KeyMatchTest runs the cases.
  # - change.review_commented is also for a change request that no run opened. Apiary.Facts
  #   keeps the event on the change request that an adapter reported.
  # - The run documents may have change_requests, the change requests that a run may
  #   write to, which shared_run and session 0 then also cover. Qory Apiary lists the
  #   change request that a member named for a run, and the one its work item was taken in
  #   from (Apiary.Dispatches.WritableChanges).
  # At 4302104b (#120, #121, #122 and #124):
  # - A change of changes-seen may have base_ref, the ref that the change request merges
  #   into, and author_name, created_at, body and body_format, who opened it, when, and its
  #   text. A change request of the run documents may have base_ref, which Qory Apiary
  #   writes for a run that names a change request (Apiary.Dispatches.WritableChanges).
  # - The next-session request may have change_requests, the change requests of the run in
  #   other folders, and a base of the findings may have name, the change request that it is
  #   the base of. Qory Apiary reads both: a merge that a next-session request reports
  #   replaces the stored base of its folder (Apiary.Findings.replace_bases/3).
  # At 0cf8ca0d (#125):
  # - A run of a work item at the work stage of its process or a later one has shared_run
  #   true.
  # - A run that lists change requests checks them out at any access level, and writes to
  #   them only with access write.
  # At ff670b81 (#126):
  # - A collection of source-collections may have default_ref, the ref that its changes
  #   merge into by default. Apiary.Adapters.Collection keeps it, and a run never pushes
  #   to it (Apiary.Dispatches.WritableChanges).
  # At bebeebd9 (#127):
  # - A workflow of the run's harness may have name.
  # At 5a67880f and b7d3ab19, on integrations main (#128 and #129):
  # - The run documents have process, the process and the stage the run is for, started_by
  #   with trigger, and write_place, the place that a run of a work item writes. The
  #   trigger may be event, feedback, process or member.
  # - A run with access write has shared_run true, as has every run whose change_requests
  #   lists one, an Explore run included.
  # - A change request item may have why grouped, with no ref.
  # - A finding's stage is the stage id, and the refusal open_blocking_findings names the
  #   stage by its id and its name.
  # At ac8e168e (#130):
  # - The examples name the workflows verify-implementation, review-implementation and
  #   implement-plan, and a finding's actor name is the agent or the workflow of the
  #   session.
  # At 4e69d3c9 (#131 and #132):
  # - The machine log's truncated is also true where the machine adapter's log answer had
  #   truncated true, and the diagnostics say so too.
  # - shared_run is set for a run with access write at a stage.
  # At 850c9b80 (#133):
  # - Two workflows of the run's harness may have the same name.
  # At 1792b009 (#134 to #136):
  # - A run's end has outputs, the outputs that failed qory's check, only with the reason
  #   outputs_invalid.
  # - The explore inputs require `destinations`, 1 to 250 places of the run's workspace,
  #   and are open, as the run contract is: the fixtures with a member that the schema
  #   does not define are under `closed/`. A member's name follows the character rule of
  #   the integration contract's prose line.
  # At b68cda3d (#137), for the diagnostics contract only:
  # - The run diagnostics may have run.qory_version and run.forager_version, the
  #   versions of qory and Forager the run reported, each a string or null.
  # At a711e77e (#138), for the run contract only:
  # - A finding's severity is blocking or non-blocking. A findings post that raises a
  #   finding with the severity needs-approval is refused.
  # At 1c7685f (#139), for the diagnostics contract only:
  # - A step's output in the run diagnostics has no bound of its own: Qory Apiary cuts it,
  #   keeping its last part, only to fit the document.
  # At 7b6ea0a (#140), for the provisioner contract only:
  # - A claim may have prebuild_image, a reference that ends in @sha256: and 64 lower-case
  #   hexadecimal digits, at most 327 characters.
  # At 791052d (#141), for the run contract only:
  # - qory's output check may stop a run after the push: outputs_invalid no longer says
  #   the run stopped before the push.
  # At cda0373b (#142), for the run contract only:
  # - outcome's `outputs` lists only the outputs that do not meet their type, without
  #   "is missing or".
  # At 8399a7cc (#146), for the diagnostics contract only:
  # - The variable list, GET /v1/variables, and its refusal: variables.schema.json and
  #   variables-refusal.schema.json, with their fixtures; and its set and unset,
  #   variable-set.schema.json and variable-unset.schema.json, with theirs.
  # - diagnostics.schema.json: queue.waits_for_variables and queue.continues.
  # At 4653bcbb (#147), for the diagnostics contract only:
  # - diagnostics.schema.json: run.target.scope, the run's target as the scope of
  #   GET /v1/variables.
  # At 93c82cc1 (#148), for the diagnostics contract only:
  # - queue.waits_for_variables lists at most 63 names, where it listed 32.
  # The set and the unset, variable-set.schema.json and variable-unset.schema.json, and
  # their fixtures, copied at 8399a7cc, are the same at 93c82cc1.
  # At 73077d0f (#143), for the run contract only:
  # - A workflow of a stack that a harness section defines may have docker, and no longer
  #   has runs_locked_checks. Its plan starts with a letter.
  # At 791249bc (#144), for the integration contract only:
  # - A description may have product, a model provider's key_help, and an oauth_device's
  #   setting, with their must_understand pointers.
  # At 47a367bc (#145):
  # - The texts say Qory Apiary in place of the control plane. The fixtures under
  #   refused-by-control-plane/ move to refused-by-apiary/.
  # At a1e286d7 (#149), for the run contract only:
  # - The next-session refusal's text names the gateway's apiary_unavailable.
  # At 9582f93c (#150), for the diagnostics contract only:
  # - diagnostics.schema.json: outputs, the versions the run stored, each with its
  #   delivery; and run.target.change_kinds, the kinds of change its adapter lists.
  # At 765be386 (#151), for the run contract only:
  # - documents.schema.json: run_settings.forges, the forges the instance admin added.
  # At 36ff3431 (#152), for the explore contract only:
  # - inputs.schema.json: highlight, Qory Apiary's highlight colour, optional.
  # At 62c93b0c (#153), for the run contract only:
  # - outcome.schema.json: fault, the module that wrote the run's fault and its side,
  #   qory or workspace.
  # At 2fb22909 (#154), for the run contract only:
  # - outcome.schema.json: the description of fault's from, qory's rule for where a
  #   fault's module comes from; the shape is unchanged.
  # At c6b9c27c (#155), no contract changed: the Anthropic and Claude subscription
  #   descriptions have Claude Opus 5.6 and Claude Sonnet 5.6.
  # At 72867f7a (#157), for the run contract only: the descriptions of its findings and of
  #   an outcome's commits; the shapes are unchanged.
  # At 345487e4 (#158), for the integration contract only:
  # - changes.schema.json: verification, the outcome of a change request's verification,
  #   on a change_request entry.
  # At 72606900 (#160), for the integration contract only:
  # - changes.schema.json: a criterion's proof may be empty.
  # At 37a5e5bb (#159), for the integration contract only:
  # - work-item-events.schema.json: failed_checks, the checks that failed with their logs,
  #   on an open change.checks_failed event.
  # At 823db0b3 (#163):
  # - documents.schema.json and next-session-answer.schema.json: session_access, the most
  #   that one session may do on the target, read or write-no-push.
  # - The integration contract's README: the optional setting webhook_url of an adapter.
  # At b2c60418 (#169), for the integration and diagnostics contracts only:
  # - changes.schema.json: no kind watch.
  # - diagnostics.schema.json: the fixer instance_admin also for a build that failed on
  #   Qory's side; the shape is unchanged.
  # - description.schema.json and the README: a reference to the collection itself has no
  #   link, and a pointer to a member that the reader does not read is refused.
  # - The README: the settings of an adapter that runs as a server.
  # At de838bf9 (#170), for the run contract only:
  # - outcome.schema.json: the end codes runtime_install_failed and step_out_of_disk.
  # At 97b64446 (#171 to #173), for the run contract only:
  # - documents.schema.json: unfinished_held, optional. qory pushes no unfinished work of a
  #   run that has it true.
  # At 99e945f7 (#174 to #176), for the run and diagnostics contracts only:
  # - documents.schema.json: a workflow of a stack has reviewers, and not beside review_group.
  # - A run that a member has: a next session with no time_limit_minutes and a refusal with
  #   no from, and diagnostics.schema.json with the member who has the run.
  # At 73ff7606 (#177), no copy changes: the refusal run_active of the member contract, which
  # is not copied, has workspace.
  # At 36090439 (#178), for the integration contract only:
  # - work-item-events.schema.json: the kind change.checks_passed with checks, every check of
  #   a version of a change request.
  # At 21da4e24 (#179 and #180), for the integration and diagnostics contracts only:
  # - connect-pass.schema.json: organisation_name, the organisation's name, optional.
  # - connection-secrets.schema.json and connection-secrets-answer.schema.json: the keys an
  #   adapter stores for one connection.
  # - grants.schema.json: organisation_id, required in each entry.
  # - description.schema.json: the role application_adapter.
  # - events.schema.json: a page of a run's events below the sequence of the query parameter
  #   events_before, with its refusal in runs-refusal.schema.json.
  @integrations_ref "21da4e24bf0343d9c268f899e1f44206d69ac454"
  # At e1182f55 (#182), for the diagnostics contract only, descriptions alone:
  # - runs.schema.json: workflow is the workflow that the run runs now or ran last, and the
  #   query parameter workflow selects the runs that run or ran it, or will start with it.
  # - diagnostics.schema.json: workflow of run stays the workflow that the run starts.
  @diagnostics_ref "e1182f551a83c5533ab801cb82e5a57eabd50330"
  test "the vendored contracts are the commits their refs name" do
    for {dir, ref} <- [
          {"provisioner/v1", @integrations_ref},
          {"run/v1", @integrations_ref},
          {"explore/v1", @integrations_ref},
          {"diagnostics/v1", @diagnostics_ref},
          {"member/v1", @integrations_ref},
          {"integration/v1", @integrations_ref}
        ] do
      assert File.read!(Path.join([@vendored, dir, ".contract-ref"])) == ref <> "\n", dir
    end
  end

  # The run contract's schemas, each with a fixture directory of its name.
  @run_schemas ~w(documents next-session-request next-session-answer next-session-refusal
                  outcome findings findings-post findings-post-answer findings-refusal)

  defp run_schema_of(name) do
    @run_schemas
    |> Enum.filter(&String.starts_with?(name, &1 <> "-"))
    |> Enum.max_by(&String.length/1, fn -> nil end)
  end

  # A run fixture's schema is its directory's name under `fixtures/`, or, under
  # `invalid/`, `check/` and `closed/`, the run schema its file name starts with, the
  # longest that matches. A fixture under `check/` breaks a rule that the schema cannot
  # state (`ApiaryWeb.Contract.DocumentsCheck` for the documents): the schema accepts it.
  # A fixture under `closed/` has a member that the schema does not define: it is valid
  # under the schema, as a reader ignores such a member. The contract's closed copy, which
  # this test does not build, fails it.
  @tag :contract
  test "every run fixture is valid under its schema, or refused under it under invalid/" do
    fixtures = Path.join(@vendored, "run/v1/fixtures")
    count = &(fixtures |> Path.join(&1) |> Path.wildcard() |> length())

    counts = %{
      "documents" => 64,
      "next-session-request" => 16,
      "next-session-answer" => 14,
      "next-session-refusal" => 10,
      "outcome" => 33,
      "findings" => 5,
      "findings-post" => 12,
      "findings-post-answer" => 2,
      "findings-refusal" => 6,
      "invalid" => 358,
      "closed" => 55,
      "check" => 16
    }

    for {dir, n} <- counts, do: assert(count.("#{dir}/*.json") == n, dir)
    assert count.("**/*.json") == counts |> Map.values() |> Enum.sum()

    for path <- Path.wildcard(Path.join(fixtures, "**/*.json")) do
      relative = Path.relative_to(path, fixtures)

      {schema, expected} =
        case Path.split(relative) do
          [folder, name] when folder in ["invalid", "check", "closed"] ->
            {run_schema_of(name), folder != "invalid"}

          [dir, _name] ->
            {dir, true}
        end

      assert schema in @run_schemas, relative
      document = path |> File.read!() |> Jason.decode!()

      assert match?({:ok, _}, JSV.validate(document, validator(schema, "run/v1"))) == expected,
             relative
    end
  end

  test "the run contract that saves a harness document is the copy of its commit" do
    lib = Path.expand("../../../lib/apiary/stacks", __DIR__)

    assert File.read!(Path.join(lib, ".contract-ref")) == @integrations_ref <> "\n"

    assert :crypto.hash(:sha256, File.read!(Path.join(lib, "documents.schema.json")))
           |> Base.encode16(case: :lower) ==
             "41d302194b3f3593768bf8cbc5213db6cc24d071540e071b7bc12b7449a4e1cb"
  end

  @tag :contract
  test "a run's harness binds by kind, then by role, one name per role" do
    documents = Path.join(@vendored, "run/v1/fixtures")
    read = &(documents |> Path.join(&1) |> File.read!() |> Jason.decode!())
    valid? = &match?({:ok, _}, JSV.validate(&1, validator("documents", "run/v1")))

    nested = read.("documents/explore-harness-bind.json")

    assert %{"agents" => %{"writer" => "copywriter"}} = nested["harness"]["harness"]["bind"]

    assert valid?.(nested)

    for name <- ~w(name-slash role-dot) do
      refute valid?.(read.("invalid/documents-harness-bind-#{name}.json")), name
    end
  end

  @tag :contract
  test "a run's harness binds an agents role to a list of 1 or more agents" do
    documents = Path.join(@vendored, "run/v1/fixtures")
    read = &(documents |> Path.join(&1) |> File.read!() |> Jason.decode!())
    valid? = &match?({:ok, _}, JSV.validate(&1, validator("documents", "run/v1")))

    group = read.("documents/explore-harness-bind-list.json")

    assert %{"agents" => %{"reviewers" => ["copy-reviewer", "legal-reviewer"]}} =
             group["harness"]["harness"]["bind"]

    assert valid?.(group)

    for name <- ~w(list-one list-duplicate) do
      assert valid?.(read.("documents/explore-harness-bind-#{name}.json")), name
    end

    for name <- ~w(list-commands list-skills list-empty list-name-slash) do
      refute valid?.(read.("invalid/documents-harness-bind-#{name}.json")), name
    end
  end

  @tag :contract
  test "every fixture is valid under its vendored schema, or invalid under it as its directory says" do
    for path <- Path.wildcard(Path.join(@fixtures, "**/*.json")) do
      relative = Path.relative_to(path, @fixtures)
      schema = schema_of(relative)
      assert schema in @schemas, relative
      expected = not String.starts_with?(relative, "invalid/")
      assert valid?(schema, Jason.decode!(File.read!(path))) == expected, relative
    end
  end

  @tag :contract
  test "a subject's url in a run's documents is https, or http to a loopback address alone" do
    documents = Path.join(@vendored, "run/v1/fixtures")
    read = &(documents |> Path.join(&1) |> File.read!() |> Jason.decode!())
    valid? = &match?({:ok, _}, JSV.validate(&1, validator("documents", "run/v1")))

    loopback = read.("documents/explore-loopback.json")
    assert loopback["subject"]["url"] == "http://127.0.0.1:8080/work-items/wi_8Kx2mQ4vT9"
    assert valid?.(loopback)

    http = read.("invalid/documents-subject-url-http.json")
    assert http["subject"]["url"] == "http://control.example.com/work-items/wi_8Kx2mQ4vT9"
    refute valid?.(http)

    for url <- [
          "http://localhost/work-items/wi_8Kx2mQ4vT9",
          "http://[::1]:4000/work-items/wi_8Kx2mQ4vT9",
          "https://control.example.com/work-items/wi_8Kx2mQ4vT9"
        ] do
      assert valid?.(put_in(loopback, ["subject", "url"], url)), url
    end

    for url <- [
          "http://control.example.com/work-items/wi_8Kx2mQ4vT9",
          "http://127.0.0.2/work-items/wi_8Kx2mQ4vT9",
          "ftp://127.0.0.1/work-items/wi_8Kx2mQ4vT9"
        ] do
      refute valid?.(put_in(loopback, ["subject", "url"], url)), url
    end
  end

  test "every fixture is a request read here, an answer, or a refusal" do
    all =
      @fixtures
      |> Path.join("**/*.json")
      |> Path.wildcard()
      |> Enum.map(&Path.relative_to(&1, @fixtures))

    requests =
      for path <- all,
          [kind, _name] <- [Path.split(path)],
          Map.has_key?(@readers, kind),
          do: path

    invalid_requests =
      for "invalid/" <> name = path <- all, not String.contains?(name, "-answer-"), do: path

    closed_requests =
      for "closed/" <> name = path <- all,
          not String.contains?(name, "-answer-"),
          not String.starts_with?(name, "refusal-"),
          do: path

    answers =
      for path <- all,
          String.starts_with?(path, "claim-answer/") or
            (String.starts_with?(path, ["invalid/", "closed/"]) and
               String.contains?(path, "-answer-")),
          do: path

    refusals =
      for path <- all, String.starts_with?(path, ["refusal/", "closed/refusal-"]), do: path

    assert Enum.sort(requests ++ invalid_requests ++ closed_requests ++ answers ++ refusals) ==
             Enum.sort(all)

    assert length(requests) == 17
    assert length(invalid_requests) == 28
    assert length(closed_requests) == 7
    assert length(answers) == 21
    assert length(refusals) == 4
  end

  test "each refusal fixture is a code, written as Qory Apiary writes a refusal" do
    codes =
      for path <- Path.wildcard(Path.join([@fixtures, "refusal", "*.json"])) do
        assert {:ok, %{"error" => code} = refusal} = Wire.decode(File.read!(path)), path
        assert map_size(refusal) == 1
        assert Regex.match?(~r/\A[a-z_]{1,64}\z/, code)
        assert Jason.decode!(Jason.encode!(%{error: code})) == refusal
        code
      end

    assert Enum.sort(codes) == ["machine_exists", "machine_log_exists", "no_gateway"]
  end

  describe "the contract's fixtures" do
    test "every valid request fixture is read as written" do
      read =
        for {kind, reader} <- @readers,
            path <- Path.wildcard(Path.join([@fixtures, kind, "*.json"])) do
          assert {:ok, _} = read(reader, File.read!(path)), path
          Path.relative_to(path, @fixtures)
        end

      assert Enum.sort(read) == [
               "claim/offers-64.json",
               "claim/offers-at-bounds.json",
               "claim/one-offer.json",
               "claim/one-pool.json",
               "claim/with-offers.json",
               "claim/with-prebuild-image.json",
               "claim/without-pool-id.json",
               "dispatched/longest-machine-type.json",
               "dispatched/with-external.json",
               "dispatched/with-machine-type.json",
               "dispatched/without-external.json",
               "machine-end/delete-failed.json",
               "machine-end/deleting.json",
               "machine-end/gone.json",
               "machine-log/truncated.json",
               "machine-log/whole.json",
               "release/no-capacity.json"
             ]
    end

    test "the claims are read to their values" do
      assert claim(fixture("claim/one-pool.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:00:00Z],
                  pool_id: "np_f1xt0re000000000",
                  wait_seconds: 0,
                  offers: nil,
                  prebuild_image: nil
                }}

      assert {:ok, %{prebuild_image: "registry.example.com/prebuild/base@sha256:" <> digest}} =
               claim(fixture("claim/with-prebuild-image.json"))

      assert String.length(digest) == 64

      assert claim(fixture("claim/without-pool-id.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:00:00Z],
                  pool_id: nil,
                  wait_seconds: 25,
                  offers: nil,
                  prebuild_image: nil
                }}

      assert claim(fixture("claim/with-offers.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:00:00Z],
                  pool_id: "np_f1xt0re000000000",
                  wait_seconds: 0,
                  offers: [
                    %{
                      "vcpus" => 4,
                      "memory_mib" => 16_384,
                      "disk_gib" => 100,
                      "arch" => "amd64",
                      "virtualization" => false
                    },
                    %{
                      "vcpus" => 16,
                      "memory_mib" => 65_536,
                      "disk_gib" => 400,
                      "arch" => "amd64",
                      "virtualization" => true
                    }
                  ],
                  prebuild_image: nil
                }}

      assert {:ok, %{offers: offers}} = claim(fixture("claim/offers-64.json"))
      assert length(offers) == 64
    end

    test "the dispatched and the release are read to their values" do
      assert dispatched(fixture("dispatched/with-external.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:00:20Z],
                  external: %{
                    type: "example-ci",
                    ref: "run-8812",
                    url: "https://ci.example.com/acme/shop/runs/8812"
                  },
                  machine_type: nil
                }}

      assert dispatched(fixture("dispatched/without-external.json")) ==
               {:ok, %{time: ~U[2026-10-15 12:00:20Z], external: nil, machine_type: nil}}

      assert {:ok, %{machine_type: "example-type", external: %{type: "example-ci"}}} =
               dispatched(fixture("dispatched/with-machine-type.json"))

      assert {:ok, %{machine_type: longest, external: nil}} =
               dispatched(fixture("dispatched/longest-machine-type.json"))

      assert byte_size(longest) == 64

      assert release(fixture("release/no-capacity.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:02:00Z],
                  reason: "The machine could not be created: the vendor had no capacity."
                }}
    end

    test "every invalid request fixture is refused" do
      refused =
        for path <- Path.wildcard(Path.join([@fixtures, "invalid", "*.json"])),
            name = Path.basename(path),
            # An answer's fixture is the starter's to refuse.
            not String.contains?(name, "-answer-") do
          kind = Enum.find(Map.keys(@readers), &String.starts_with?(name, &1 <> "-"))
          assert read(Map.fetch!(@readers, kind), File.read!(path)) == :error, name
          name
        end

      assert Enum.sort(refused) == [
               "claim-offers-65.json",
               "claim-offers-arch-riscv64.json",
               "claim-offers-disk-gib-0.json",
               "claim-offers-disk-gib-65537.json",
               "claim-offers-empty.json",
               "claim-offers-memory-mib-511.json",
               "claim-offers-memory-mib-8388609.json",
               "claim-offers-vcpus-0.json",
               "claim-offers-vcpus-1025.json",
               "claim-offers-without-arch.json",
               "claim-pool-id-node.json",
               "claim-prebuild-image-tag.json",
               "claim-prebuild-image-upper-case-hex.json",
               "claim-wait-seconds-26.json",
               "dispatched-external-ref-nul.json",
               "dispatched-external-type-upper-case.json",
               "dispatched-machine-type-65.json",
               "dispatched-machine-type-del.json",
               "dispatched-machine-type-empty.json",
               "dispatched-machine-type-non-ascii.json",
               "dispatched-machine-type-space.json",
               "machine-end-unknown-state.json",
               "machine-end-version-2.json",
               "machine-end-without-state.json",
               "machine-log-log-nul.json",
               "machine-log-version-2.json",
               "machine-log-without-log.json",
               "release-reason-nul.json"
             ]
    end

    # Each closed fixture has a member that its schema does not define. The reader ignores
    # it: the fixture reads as the fixture without that member.
    @tag :contract
    test "every closed request fixture is valid under its schema and read without its undefined member" do
      read =
        for path <- Path.wildcard(Path.join([@fixtures, "closed", "*.json"])),
            name = Path.basename(path),
            # An answer's and a refusal's fixtures are the starter's to read.
            not String.contains?(name, "-answer-"),
            not String.starts_with?(name, "refusal-") do
          kind = Enum.find(Map.keys(@readers), &String.starts_with?(name, &1 <> "-"))
          reader = Map.fetch!(@readers, kind)
          document = path |> File.read!() |> Jason.decode!()
          defined = Pointers.defined(document, Wire.reads(@kinds[kind]))
          assert valid?(schema_of("closed/" <> name), document), name
          assert defined != document, name
          assert {:ok, _} = read(reader, document), name
          assert read(reader, document) == read(reader, defined), name
          name
        end

      assert Enum.sort(read) == [
               "claim-offers-undefined-member.json",
               "claim-undefined-member.json",
               "dispatched-external-undefined-member.json",
               "dispatched-undefined-member.json",
               "machine-end-undefined-member.json",
               "machine-log-undefined-member.json",
               "release-with-retry.json"
             ]
    end
  end

  describe "what every body refuses" do
    test "a body that is no JSON object, or repeats a member at any depth" do
      for {_kind, reader} <- @readers,
          raw <- ["", "null", "[]", "1", ~s("text"), "not json", ~s({"version":1,"version":1})] do
        assert read(reader, raw) == :error, raw
      end

      raw = Jason.encode!(@dispatched)
      nested = String.replace(raw, ~s("type":"example-ci"), ~s("type":"example-ci","type":"x"))
      assert nested != raw
      assert dispatched(nested) == :error
    end

    test "an integer written with a fraction or an exponent" do
      assert claim(String.replace(Jason.encode!(@claim), ~s("version":1), ~s("version":1.0))) ==
               :error

      assert claim(
               String.replace(
                 Jason.encode!(@claim),
                 ~s("wait_seconds":10),
                 ~s("wait_seconds":10.0)
               )
             ) == :error

      assert claim(
               String.replace(
                 Jason.encode!(@claim),
                 ~s("wait_seconds":10),
                 ~s("wait_seconds":1e1)
               )
             ) == :error

      for {body, reader} <- [
            {@dispatched, &Wire.dispatched/1},
            {@release, &Wire.release/1}
          ] do
        raw = String.replace(Jason.encode!(body), ~s("version":1), ~s("version":1.0))
        assert read(reader, raw) == :error, raw
      end
    end

    test "a member the schema does not define is ignored, at any depth" do
      offer = %{
        "vcpus" => 4,
        "memory_mib" => 16_384,
        "disk_gib" => 100,
        "arch" => "amd64",
        "virtualization" => false
      }

      with_offer = Map.put(@claim, "offers", [offer])
      log = %{"version" => 1, "time" => "2026-10-15T12:10:00Z", "log" => "machine created\n"}
      gone = %{"version" => 1, "time" => "2026-10-15T12:10:00Z", "state" => "gone"}

      for {body, changed, reader} <- [
            {@claim, Map.put(@claim, "workspace", "ws_f1xt0re000000000"), &Wire.claim/1},
            {@claim, Map.put(@claim, "Must_Understand", ["/zz"]), &Wire.claim/1},
            {with_offer, put_in(with_offer, ["offers"], [Map.put(offer, "gpus", 1)]),
             &Wire.claim/1},
            {@dispatched, Map.put(@dispatched, "run_id", %{"a" => [1]}), &Wire.dispatched/1},
            {@dispatched, put_in(@dispatched, ["external", "name"], "CI"), &Wire.dispatched/1},
            {@release, Map.put(@release, "retry", true), &Wire.release/1},
            {log, Map.put(log, "gzip", true), &Wire.machine_log/1},
            {gone, Map.put(gone, "reason", "removed"), &Wire.machine_end/1}
          ] do
        assert {:ok, _} = read(reader, body)
        assert read(reader, changed) == read(reader, body), inspect(changed)
      end

      # The offer is stored with the five members of a machine spec alone.
      assert {:ok, %{offers: [^offer]}} =
               claim(put_in(with_offer, ["offers"], [Map.put(offer, "gpus", 1)]))
    end

    test "a version other than 1, or a time not in whole seconds of UTC" do
      for {body, reader} <- [
            {@claim, &Wire.claim/1},
            {@dispatched, &Wire.dispatched/1},
            {@release, &Wire.release/1}
          ],
          change <- [
            &Map.put(&1, "version", 2),
            &Map.put(&1, "version", "1"),
            &Map.delete(&1, "version"),
            &Map.delete(&1, "time"),
            &Map.put(&1, "time", nil),
            &Map.put(&1, "time", "2026-10-15T12:00:00.5Z"),
            &Map.put(&1, "time", "2026-10-15T12:00:00+00:00"),
            &Map.put(&1, "time", "2026-10-15 12:00:00Z"),
            &Map.put(&1, "time", "2026-10-15T12:00:00\u0000"),
            &Map.put(&1, "time", 1_792_065_600)
          ] do
        changed = change.(body)
        assert read(reader, changed) == :error, inspect(changed)
      end
    end
  end

  describe "bounded first" do
    # The bound the adapter wire's test holds a refused body to
    # (`test/apiary/sources/wire_test.exs`), as these bodies are decoded as an adapter's
    # are: @times the time to decode a flat body of 1 MiB, measured just before, plus
    # @floor_ms, and at most @ceiling_ms. While the machine's load stays the same between
    # the two reads, it slows both alike. A decoder whose cost grows with the square of
    # the members takes hundreds of times the flat body's time.
    # The ceiling catches a decoder that grows faster than an array's length, which slows
    # the flat body too: a linear one has taken at most 1.1 s on a shared runner.
    @times 10
    @floor_ms 200
    @ceiling_ms 5000

    defp quick(fun) do
      flat = ~s({"a":[) <> String.duplicate("1,", div(Wire.max_bytes() - 9, 2)) <> "1]}"
      {flat_ms, true} = timed(fn -> match?({:ok, _}, Wire.decode(flat)) end)
      bound_ms = min(@times * flat_ms + @floor_ms, @ceiling_ms)
      {ms, result} = timed(fun)

      assert ms <= bound_ms,
             "took #{ms} ms, over #{bound_ms} ms (the lesser of #{@times} × #{flat_ms} ms " <>
               "for a flat body + #{@floor_ms} ms, and #{@ceiling_ms} ms)"

      result
    end

    # A read in a task that is stopped at the ceiling, as a superlinear one runs for minutes.
    defp timed(fun) do
      task = Task.async(fn -> :timer.tc(fun) end)

      case Task.yield(task, @ceiling_ms) || Task.shutdown(task, :brutal_kill) do
        {:ok, {microseconds, result}} -> {div(microseconds, 1000), result}
        nil -> flunk("took over #{@ceiling_ms} ms")
      end
    end

    test "a raw body one byte over 1 MiB is refused undecoded, at once" do
      assert Wire.max_bytes() == 1024 * 1024
      at_limit = Jason.encode!(@claim) <> String.duplicate(" ", 1024 * 1024)
      at_limit = binary_part(at_limit, 0, 1024 * 1024)
      over = at_limit <> " "

      for {_kind, reader} <- @readers do
        assert quick(fn -> read(reader, over) end) == :error
      end

      assert {:ok, _} = Wire.decode(Jason.encode!(@claim) <> String.duplicate(" ", 1024))
    end

    test "a crafted body of up to 1 MiB is refused quickly, whatever its shape" do
      mib = 1024 * 1024
      depth = div(mib, 2) - 1
      objects = div(mib, 6) - 1

      bodies = [
        String.duplicate("[", depth) <> String.duplicate("]", depth),
        String.duplicate(~s({"a":), objects) <> "1" <> String.duplicate("}", objects),
        "{" <> Enum.map_join(1..80_000, ",", &~s("k#{&1}":1)) <> "}",
        ~s({"version":1,"labels":[) <> Enum.map_join(1..300_000, ",", fn _ -> "1" end) <> "]}",
        ~s({"a":[) <> Enum.map_join(1..60_000, ",", fn _ -> ~s({"b":1,"b":1}) end) <> "]}"
      ]

      for body <- bodies, {kind, reader} <- @readers do
        assert byte_size(body) <= mib
        assert quick(fn -> read(reader, body) end) == :error, kind
      end

      # A reason of 340,000 bytes: the release reads it and refuses it.
      long = Jason.encode!(Map.put(@release, "reason", String.duplicate("\u00e9", 170_000)))
      assert byte_size(long) <= mib
      assert quick(fn -> release(long) end) == :error
    end

    test "an object of 10,000 members the schema does not define is read quickly" do
      many = Map.new(1..10_000, &{"k#{&1}", 1})

      assert {:ok, _} = quick(fn -> claim(Map.merge(@claim, many)) end)

      assert {:ok, _} =
               quick(fn ->
                 dispatched(put_in(@dispatched, ["external"], Map.merge(@external, many)))
               end)

      assert {:ok, _} = quick(fn -> release(Map.merge(@release, many)) end)
      assert quick(fn -> dispatched(put_in(@dispatched, ["external"], many)) end) == :error
    end

    test "a string just over its bound in bytes is refused, and one at it is read" do
      four_bytes = "\u{1F600}"
      assert byte_size(four_bytes) == 4

      at_bound = String.duplicate(four_bytes, 200)
      over = String.duplicate(four_bytes, 201)

      assert {:ok, %{reason: ^at_bound}} = release(Map.put(@release, "reason", at_bound))
      assert quick(fn -> release(Map.put(@release, "reason", over)) end) == :error

      assert {:ok, %{external: %{ref: ^at_bound}}} =
               dispatched(put_in(@dispatched, ["external", "ref"], at_bound))

      assert dispatched(put_in(@dispatched, ["external", "ref"], over)) == :error

      # 200 characters of one byte each are 200 bytes: the count still holds them to 200.
      assert release(Map.put(@release, "reason", String.duplicate("r", 201))) == :error

      assert claim(Map.put(@claim, "pool_id", "np_0123456789abcdef0")) == :error
      assert claim(Map.put(@claim, "time", "2026-10-15T12:00:00Z ")) == :error
      assert claim(Map.put(@claim, "time", String.duplicate("2", 100_000))) == :error

      assert dispatched(put_in(@dispatched, ["external", "type"], String.duplicate("a", 41))) ==
               :error
    end
  end

  describe "a claim" do
    test "takes a wait from 0 to 25 seconds, and a pool's id when given" do
      for wait <- [0, 1, 25] do
        assert {:ok, %{wait_seconds: ^wait}} = claim(Map.put(@claim, "wait_seconds", wait))
      end

      assert {:ok, %{pool_id: "np_0123456789abcdef"}} =
               claim(Map.put(@claim, "pool_id", "np_0123456789abcdef"))
    end

    test "refuses a wait outside 0 to 25, missing or not an integer" do
      for wait <- [-1, 26, "10", nil, true] do
        assert claim(Map.put(@claim, "wait_seconds", wait)) == :error, inspect(wait)
      end

      assert claim(Map.delete(@claim, "wait_seconds")) == :error
    end

    test "refuses a pool id that is not a node pool's" do
      for pool_id <- [
            nil,
            "",
            "np_",
            "np_0123456789ABCDEF",
            "np_0123456789abcdeu",
            "np_0123456789abcdef0",
            "nd_0123456789abcdef",
            "np_0123456789abcdef\n",
            "np_0123456789abcde\u0000",
            1
          ] do
        assert claim(Map.put(@claim, "pool_id", pool_id)) == :error, inspect(pool_id)
      end
    end
  end

  describe "a dispatched" do
    test "refuses an external without type, ref or url, or with one not as the contract has it" do
      for external <- [
            nil,
            [],
            "example-ci",
            Map.delete(@external, "type"),
            Map.delete(@external, "ref"),
            Map.delete(@external, "url"),
            Map.put(@external, "type", "Example-CI"),
            Map.put(@external, "type", "1ci"),
            Map.put(@external, "type", ""),
            Map.put(@external, "type", String.duplicate("a", 41)),
            Map.put(@external, "type", "ci_system"),
            Map.put(@external, "type", "example\u0000ci"),
            Map.put(@external, "ref", ""),
            Map.put(@external, "ref", String.duplicate("r", 201)),
            Map.put(@external, "ref", 8812),
            Map.put(@external, "ref", "run\u00008812"),
            Map.put(@external, "ref", "\u0000"),
            Map.put(@external, "url", "http://ci.example.com/runs/8812"),
            Map.put(@external, "url", "https://user@ci.example.com/runs/8812"),
            Map.put(@external, "url", "https://ci.example.com/runs/\u00008812"),
            Map.put(@external, "url", "https://ci.example.com/" <> String.duplicate("a", 2048))
          ] do
        assert dispatched(Map.put(@dispatched, "external", external)) == :error,
               inspect(external)
      end
    end

    test "takes a job system and a ref at their limits" do
      external = %{
        @external
        | "type" => "a" <> String.duplicate("b- 9", 9) <> "xyz",
          "ref" => String.duplicate("é", 200)
      }

      assert String.length(external["type"]) == 40

      assert dispatched(Map.put(@dispatched, "external", external)) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:00:20Z],
                  external: %{type: external["type"], ref: external["ref"], url: external["url"]},
                  machine_type: nil
                }}
    end

    test "takes a machine type of 1 to 64 printable ASCII characters, kept as sent" do
      for type <- [
            "a",
            "example-type",
            "Standard_D4s_v5",
            "n2-standard-4",
            "!~",
            String.duplicate("x", 64)
          ] do
        assert {:ok, %{machine_type: ^type}} =
                 dispatched(Map.put(@dispatched, "machine_type", type))
      end
    end

    test "refuses a machine type that is not 1 to 64 printable ASCII characters with no space" do
      for type <- [
            "",
            String.duplicate("x", 65),
            "example type",
            "example\ttype",
            "example-type\n",
            "example\u007f",
            "example-typé",
            "example\u0000",
            64,
            nil,
            ["example-type"],
            %{"name" => "example-type"}
          ] do
        assert dispatched(Map.put(@dispatched, "machine_type", type)) == :error, inspect(type)
      end
    end
  end

  describe "a release" do
    test "refuses a reason that is not 1 to 200 characters" do
      for change <- [
            &Map.put(&1, "reason", ""),
            &Map.put(&1, "reason", String.duplicate("r", 201)),
            &Map.put(&1, "reason", nil),
            &Map.put(&1, "reason", 1),
            &Map.put(&1, "reason", "The job\u0000could not start."),
            &Map.put(&1, "reason", "\u0000"),
            &Map.delete(&1, "reason")
          ] do
        changed = change.(@release)
        assert release(changed) == :error, inspect(changed)
      end
    end

    test "refuses a reason or a ref that is not valid UTF-8" do
      invalid = "run-" <> <<0xFF>>

      assert Wire.release(Map.put(@release, "reason", invalid)) == :error
      external = Map.put(@external, "ref", invalid)
      assert Wire.dispatched(Map.put(@dispatched, "external", external)) == :error
    end

    test "counts a reason's characters, not its bytes" do
      reason = String.duplicate("é", 200)

      assert {:ok, %{reason: ^reason}} =
               release(Map.put(@release, "reason", reason))
    end
  end

  # The contract's `machine-log/whole.json`; the changes each test makes are put over it.
  @machine_log @fixtures |> Path.join("machine-log/whole.json") |> File.read!() |> Jason.decode!()

  describe "a machine log" do
    test "is read to its values, truncated false when absent" do
      assert {:ok, %{log: log, truncated: false, time: ~U[2026-10-15 12:10:00Z]}} =
               machine_log(@machine_log)

      assert log == @machine_log["log"]

      assert machine_log(fixture("machine-log/truncated.json")) ==
               {:ok,
                %{
                  time: ~U[2026-10-15 12:10:00Z],
                  log:
                    "2026-10-15T12:09:12Z job ended: exit 0\n2026-10-15T12:09:15Z machine stopped\n",
                  truncated: true
                }}

      assert {:ok, %{truncated: true}} = machine_log(Map.put(@machine_log, "truncated", true))
      assert {:ok, %{truncated: false}} = machine_log(Map.put(@machine_log, "truncated", false))
      assert {:ok, %{log: ""}} = machine_log(Map.put(@machine_log, "log", ""))
    end

    test "takes a log of 786,432 characters and refuses one of 786,433" do
      at_bound = String.duplicate("a", 786_432)
      assert {:ok, %{log: ^at_bound}} = machine_log(Map.put(@machine_log, "log", at_bound))

      assert machine_log(Map.put(@machine_log, "log", String.duplicate("a", 786_433))) ==
               :error

      # 786,432 characters in 786,433 bytes: the bound is in characters.
      wide = String.duplicate("a", 786_431) <> "é"
      assert {String.length(wide), byte_size(wide)} == {786_432, 786_433}
      assert {:ok, %{log: ^wide}} = machine_log(Map.put(@machine_log, "log", wide))
      assert machine_log(Map.put(@machine_log, "log", wide <> "a")) == :error
    end

    test "refuses each body the contract's invalid fixtures have, and every other wrong value" do
      for body <- [
            Map.put(@machine_log, "version", 2),
            Map.delete(@machine_log, "log"),
            Map.put(@machine_log, "log", "machine created\u0000\n"),
            Map.delete(@machine_log, "time"),
            Map.delete(@machine_log, "version"),
            Map.put(@machine_log, "log", nil),
            Map.put(@machine_log, "log", 1),
            Map.put(@machine_log, "truncated", "true"),
            Map.put(@machine_log, "truncated", nil),
            Map.put(@machine_log, "time", "2026-10-15T12:10:00.5Z")
          ] do
        assert machine_log(body) == :error, inspect(body)
      end

      assert machine_log(~s({"version":1,"time":"2026-10-15T12:10:00Z","log":"a","log":"b"})) ==
               :error

      assert machine_log(~s({"version":1.0,"time":"2026-10-15T12:10:00Z","log":"a"})) ==
               :error
    end
  end

  describe "a machine end" do
    test "each state of the contract's fixtures is read to its atom" do
      for {name, state} <- [
            {"deleting", :deleting},
            {"gone", :gone},
            {"delete-failed", :delete_failed}
          ] do
        assert machine_end(fixture("machine-end/#{name}.json")) ==
                 {:ok, %{time: ~U[2026-10-15 12:10:00Z], state: state}}
      end
    end

    test "refuses each body the contract's invalid fixtures have, and every other wrong value" do
      gone = fixture("machine-end/gone.json") |> Jason.decode!()

      for body <- [
            Map.put(gone, "version", 2),
            Map.delete(gone, "state"),
            Map.delete(gone, "time"),
            Map.delete(gone, "version"),
            Map.put(gone, "state", "stopped"),
            Map.put(gone, "state", "GONE"),
            Map.put(gone, "state", nil),
            Map.put(gone, "state", 1),
            Map.put(gone, "state", ["gone"]),
            Map.put(gone, "time", "2026-10-15T12:10:00.5Z")
          ] do
        assert machine_end(body) == :error, inspect(body)
      end

      assert machine_end(
               ~s({"version":1,"time":"2026-10-15T12:10:00Z","state":"gone","state":"gone"})
             ) ==
               :error

      assert machine_end(~s({"version":1.0,"time":"2026-10-15T12:10:00Z","state":"gone"})) ==
               :error
    end
  end

  describe "prebuild_image" do
    @digest String.duplicate("a", 64)
    @claim_body %{"version" => 1, "time" => "2026-10-15T12:00:00Z", "wait_seconds" => 0}

    test "a claim's prebuild image pinned by its digest is read as written" do
      image = "registry.example.test/pools/prebuild@sha256:" <> @digest

      assert {:ok, %{prebuild_image: ^image}} =
               claim(Map.put(@claim_body, "prebuild_image", image))

      longest = String.duplicate("p", 255) <> "@sha256:" <> @digest
      assert String.length(longest) == 327

      assert {:ok, %{prebuild_image: ^longest}} =
               claim(Map.put(@claim_body, "prebuild_image", longest))
    end

    test "a prebuild image without a digest, too long or not text is refused" do
      for image <- [
            "registry.example.test/pools/prebuild:latest",
            "registry.example.test/pools/prebuild@sha256:" <> String.upcase(@digest),
            "registry.example.test/pools/pre\nbuild@sha256:" <> @digest,
            "@sha256:" <> @digest,
            "registry.example.test/pools/prebuild@sha256:" <> @digest <> "\n",
            String.duplicate("p", 256) <> "@sha256:" <> @digest,
            "",
            nil,
            1
          ] do
        assert claim(Map.put(@claim_body, "prebuild_image", image)) == :error, inspect(image)
      end
    end
  end

  describe "must_understand" do
    @bodies %{
      claim: %{
        "version" => 1,
        "time" => "2026-10-15T12:00:00Z",
        "wait_seconds" => 10,
        "offers" => [
          %{
            "vcpus" => 4,
            "memory_mib" => 16_384,
            "disk_gib" => 100,
            "arch" => "amd64",
            "virtualization" => false
          }
        ]
      },
      dispatched: %{
        "version" => 1,
        "time" => "2026-10-15T12:00:20Z",
        "external" => %{
          "type" => "example-ci",
          "ref" => "run-8812",
          "url" => "https://ci.example.com/acme/shop/runs/8812"
        }
      },
      release: %{"version" => 1, "time" => "2026-10-15T12:02:00Z", "reason" => "No capacity."},
      machine_log: %{"version" => 1, "time" => "2026-10-15T12:10:00Z", "log" => "a\n"},
      machine_end: %{"version" => 1, "time" => "2026-10-15T12:10:00Z", "state" => "gone"}
    }
    @reader_of %{
      claim: &Wire.claim/1,
      dispatched: &Wire.dispatched/1,
      release: &Wire.release/1,
      machine_log: &Wire.machine_log/1,
      machine_end: &Wire.machine_end/1
    }

    test "each reader reads every member its schema defines, and no other" do
      for {name, kind} <- @kinds do
        schema = Pointers.schema(Path.join(@contract, name <> ".schema.json"))
        assert Pointers.reads(Wire.reads(kind)) == schema, name
      end
    end

    test "a body that lists only members its reader reads is read as without the list" do
      for {kind, body} <- @bodies, reader = @reader_of[kind] do
        assert {:ok, _} = read(reader, body)

        for pointer <- Wire.reads(kind) do
          listed =
            Map.put(body, "must_understand", [Apiary.Contract.MustUnderstand.write(pointer)])

          assert read(reader, listed) == read(reader, body), inspect({kind, pointer})
        end

        every = Enum.map(Wire.reads(kind), &Apiary.Contract.MustUnderstand.write/1)
        assert read(reader, Map.put(body, "must_understand", every)) == read(reader, body)
      end
    end

    test "a body whose list has a member its reader does not read, or breaks the bounds, is refused" do
      for {kind, body} <- @bodies,
          reader = @reader_of[kind],
          list <- [
            ["/zz"],
            ["/must_understand"],
            ["/time/zz"],
            ["/Time"],
            nil,
            "x",
            "/time",
            Enum.map(1..33, fn _ -> "/time" end) |> Enum.with_index(&"#{&1}#{&2}"),
            ["/time", "/time"],
            ["/" <> String.duplicate("t", 256)],
            ["/time\n"],
            ["/time~2"],
            ["/offers/01"],
            ["/offers/0/gpus"]
          ] do
        assert read(reader, Map.put(body, "must_understand", list)) == :error,
               inspect({kind, list})
      end
    end

    test "33 entries are refused, and 32 of the reader's are read" do
      offers = List.duplicate(hd(@bodies.claim["offers"]), 32)
      claim = Map.put(@bodies.claim, "offers", offers)
      pointers = Enum.map(0..32, &"/offers/#{&1}")

      assert {:ok, _} = claim(Map.put(claim, "must_understand", Enum.take(pointers, 32)))
      assert claim(Map.put(claim, "must_understand", pointers)) == :error
    end
  end
end
