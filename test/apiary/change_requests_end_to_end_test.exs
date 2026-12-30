defmodule Apiary.ChangeRequestsEndToEndTest do
  # A person's pull request taken in, end to end, with no stub (1207 (c)): an adapter signs
  # its reports (`POST /v1/changes-seen`) and events (`POST /v1/work-item-events`); a
  # gateway claims, attaches and ends each run and signs every run API request, as qory
  # sends them; members act through the public entry points of Take in, Link, Start a run
  # and the gate. The process file is a `qory.process/v2` document with the processes of the
  # harness's `modules/software-factory/process.yaml` at commit a80d83f4 (branch
  # cp4-port), saved: Deliver with its five stages, tracks and `start_stage`, Resolve
  # conflicts and Analyze feedback.
  #
  #   1. A person's pull request `#41` is taken in. Its start run, of Analyze feedback,
  #      picks Verify on its verdict. Verify's run tests `#41`, and a member approves the
  #      work item into Release.
  #   2. A second pull request `#42`, linked by a member, conflicts, and a person comments
  #      "@qory resolve conflicts" on it: nothing starts, and the work item's Thread
  #      offers Start a run on `#42`.
  #   3. The member's Start a run queues one run of Resolve conflicts that names `#42`.
  #      It pushes the fix to `#42`'s branch; a later conflict of `#42` starts nothing.
  #   4. A fork's pull request `#43`, with no `write_path`, is refused at Take in.
  #   5. A new version of the file is saved while a start run waits: a claim takes the run,
  #      in the version it was queued on, and the stage it picks starts.
  #
  # Apiary may never change a person's pull request between draft and ready (1207, point
  # 8). It could do so only through a `change_request` entry in the adapter's feed, whose
  # `handed_over` the adapter applies. Cases 1 and 3 check that no such entry is written:
  # after the approval into Release, the stage that hands over, and after the push to
  # `#42`.
  #
  # The harness walk is not under test: each run's walk is written resolved (`@walk`).
  # Not async: the store's folder and the modules the stage runner and the run API call
  # are the application's settings.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkflowEndToEnd

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Adapters.Feed
  alias Apiary.ChangeRequests.{ChangeRequest, Links}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Runs.RunCredentials
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:workflow_model, :factory]
  @moduletag :tmp_dir

  # The processes and stages of the software factory's file (harness a80d83f4).
  @deliver "pr_7whv0xsbsg"
  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"
  @conflicts "pr_8htn51amwd"
  @feedback "pr_sh3kxwa7kb"

  @collection "R_1001"
  @base String.duplicate("b", 40)
  @fixed String.duplicate("f", 40)

  # A run's harness walk as its job writes it once it read the target's harness file: the
  # level of each workflow these runs start, and the workflows that record no verdict
  # (`judges: false`), as the software stack of that harness declares them
  # (stacks/software/qory-stack.yaml at a80d83f4).
  @walk [
    origin: :file,
    target_version: String.duplicate("0a", 20),
    access_level: :write,
    workflow_levels: %{
      "analyze-feedback" => :write,
      "resolve-conflicts" => :write,
      "verify-implementation" => :write_no_push,
      "review-verification" => :read,
      "record-demos" => :write_no_push
    },
    non_judging_workflows: ["implement-plan", "implement-fast-track", "verify-implementation"]
  ]

  # How a run of the adapter's collections may push, for the claim's credentials.
  @apply [
    %{
      "hosts" => ["code.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    }
  ]

  setup %{tmp_dir: tmp_dir} do
    put_env(:artifacts_dir, Path.join(tmp_dir, "store"))
    put_env(Apiary.Stages.Artifacts, Apiary.Artifacts)
    put_env(ApiaryWeb.Contract.RunApi.Boundary, [])

    unique = System.unique_integer([:positive])

    %{scope: scope} =
      sign_up_fixture(%{email: "dana-#{unique}@example.com", organisation_name: "Acme #{unique}"})

    # The adapter of the pull requests: connected, with a key that signs its posts, the
    # event kinds of the integrations contract, and pull requests a run may push to.
    %{adapter: adapter, access_key: key, pair: pair} =
      Apiary.NodesFixtures.connectable_adapter_fixture()

    adapter = Apiary.NodesFixtures.describe_source(adapter, "example-source-events.json")

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter.id),
        set: [
          source_apply: @apply,
          targets: true,
          change_kinds: ["pull-request"],
          change_nouns: %{
            "pull-request" => %{"one" => "pull request", "other" => "pull requests"}
          }
        ]
      )

    {connection, _nonce} = Apiary.NodesFixtures.connection_fixture(scope, adapter, :connected)

    Apiary.WorkItemsFixtures.source_collection_fixture(scope, connection, %{
      external_ref: @collection,
      title: "acme/shop",
      target_collection_external_ref: @collection,
      target_system: "code.example.com",
      target_path: "acme/shop"
    })

    {:ok, version} = Processes.save(scope, scope.workspace, document())
    delivers!(scope, version)

    %{
      scope: scope,
      place: Apiary.DispatchedRunsFixtures.handover_place_fixture(scope),
      adapter: Repo.get!(Node, adapter.id),
      adapter_key: {key, pair.secret}
    }
  end

  ## The tests

  test "1. a person's pull request is taken in, verified, and approved into Release", ctx do
    ctx = at_release!(ctx)

    # The approval moved the work item into Release, which hands over: `#41` gets no
    # entry, so its draft state stays the person's.
    no_change_entry!(ctx)
  end

  test "the work item closes once the pull request it was taken in from is merged", ctx do
    ctx = at_release!(ctx)
    event!(ctx, "#41", "change.accepted", "open", "k-merged")

    assert %WorkItem{state: :closed, stage_state: :done, closed_by_id: nil} =
             reload(ctx.work_item)

    no_change_entry!(ctx)
  end

  test "2. a comment on a linked pull request shows on the work item and starts nothing",
       ctx do
    ctx = ctx |> at_release!() |> commented!()

    assert [%Fact{kind: "change.conflicted"}, %Fact{kind: "change.review_commented"}] =
             Repo.all(
               from f in Fact,
                 where: f.change_request_id == ^ctx.second.id,
                 order_by: f.reported_at
             )

    assert Enum.all?(runs(ctx.work_item), &(&1.state == :ended))

    # The Thread shows the comment on `#42`, with Start a run.
    conn = log_in_user(build_conn(), ctx.scope.user)

    path =
      ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work/#{ctx.work_item.number}/thread"

    {:ok, view, _html} = live(conn, path)
    box = "#work-item-thread-oc-#{ctx.comment.id}"
    assert has_element?(view, "#{box} .q-wi-box-h", "acme/shop")
    assert has_element?(view, "#{box}-start", "Start a run on #42")

    assert Stages.named_offer(reload(ctx.work_item), ctx.second) == {:ok, "resolve-conflicts"}
  end

  test "3. Start a run on the comment resolves the conflict of the linked pull request once",
       ctx do
    ctx = ctx |> at_release!() |> commented!()
    %{scope: scope, second: second} = ctx

    {:ok, _work_item} =
      WorkItems.named_round(scope, reload(ctx.work_item), ctx.comment.id, expect_stage: @release)

    queued = waiting(ctx)
    assert %DispatchRun{list_entry_id: @conflicts} = queued
    assert queued.named_change_request_id == second.id

    run = claim!(ctx, @walk)

    assert %Fact{acted_by_id: user_id, acted_dispatch_run_id: acted_run} =
             Repo.reload!(ctx.comment)

    assert {user_id, acted_run} == {scope.user.id, queued.id}

    # The run may write to `#41`, the work item's source, and to `#42`, named for it.
    assert [
             %{"ref" => "#41", "write_path" => "add-gift-cards", "why" => "source"},
             %{"ref" => "#42", "write_path" => "fix-tax", "why" => "named"}
           ] = documents(run)["change_requests"]

    # qory's merge of `#42`'s base stops on conflicts: resolve-conflicts runs.
    folder = RunCredentials.folder_name(%{collection: @collection, ref: "#42"})

    assert %{"next" => "session", "session" => 1, "workflow" => "resolve-conflicts"} =
             next!(ctx, run, %{
               "session" => 0,
               "state" => nil,
               "reason" => nil,
               "base" => "current",
               "base_version" => @base,
               "change_requests" => [
                 %{"name" => folder, "base" => "conflicted", "base_version" => @base}
               ]
             })

    # The session pushes the fix to `#42`'s branch, and the merge before the run ends is
    # clean.
    pushed!(ctx, run, "fix-tax", @fixed)
    verdict!(ctx, run, %{"verdict" => "passed"})

    assert next!(ctx, run, %{
             "session" => 1,
             "state" => "succeeded",
             "reason" => nil,
             "base" => "current",
             "base_version" => @base,
             "change_requests" => [
               %{
                 "name" => folder,
                 "draft_version" => @fixed,
                 "base" => "merged",
                 "base_version" => @base
               }
             ]
           }) == %{"next" => "end"}

    # The named run handled `#42`'s conflict.
    assert %Fact{handled_at: %DateTime{}} = conflict(second)

    # The push to `#42` gets no entry, so its draft state stays the person's.
    no_change_entry!(ctx)

    event!(ctx, "#42", "change.conflicted", "cleared", "k-conflict")
    assert %Fact{state: :cleared} = conflict(second)
    end_run!(ctx, run)
    no_change_entry!(ctx)
    assert_place(reload(ctx.work_item), @release, :at_gate, 1)

    # A later conflict of the linked `#42` starts nothing, after the named run as before
    # it.
    event!(ctx, "#42", "change.conflicted", "open", "k-conflict-2")
    assert Enum.all?(runs(ctx.work_item), &(&1.state == :ended))
    assert newest_run(ctx.work_item).id == queued.id
  end

  test "4. a fork's pull request is refused at Take in with its reason", ctx do
    %{scope: scope} = ctx
    row = seen!(ctx, "#43", %{"title" => "Show prices with tax"})
    assert row.write_path == nil

    assert WorkItems.take_in_change_request(scope, row.public_id) == {:error, :unwritable}
    assert Repo.aggregate(WorkItem, :count) == 0
    assert Repo.aggregate(DispatchRun, :count) == 0

    conn = log_in_user(build_conn(), scope.user)
    path = ~p"/#{scope.organisation}/#{scope.workspace}/change-requests/#{row.public_id}/take-in"
    {:ok, view, _html} = live(conn, path)
    assert has_element?(view, "#take-in-refused", "Can't take in")
    assert has_element?(view, "#take-in-refused", "Qory can't change this pull request.")
  end

  test "5. a start run that waits while a new version is saved is claimed, and picks the stage",
       ctx do
    row = seen!(ctx, "#44", %{"title" => "Round the tax", "write_path" => "round-tax"})
    {:ok, taken} = WorkItems.take_in_change_request(ctx.scope, row.public_id)
    ctx = Map.put(ctx, :work_item, reload(taken))
    assert [%DispatchRun{state: :waiting, stage_id: nil} = start] = runs(ctx.work_item)

    named = ["processes", Access.filter(&(&1["id"] == @feedback)), "name"]

    {:ok, version} =
      Processes.save(ctx.scope, ctx.scope.workspace, put_in(document(), named, "Read feedback"))

    run = claim!(ctx, @walk)
    assert run.dispatch_run_id == start.id
    assert Repo.reload!(start).process_version_id == start.process_version_id

    assert %{"session" => 1, "workflow" => "analyze-feedback"} =
             next!(ctx, run, %{"session" => 0, "state" => nil, "reason" => nil})

    stage = %{"id" => @verify, "reason" => "The change is written; it needs testing."}
    verdict!(ctx, run, %{"verdict" => "passed", "stage" => stage})

    assert next!(ctx, run, %{"session" => 1, "state" => "succeeded", "reason" => nil}) ==
             %{"next" => "end"}

    end_run!(ctx, run)
    assert_place(reload(ctx.work_item), @verify, :running, 1)

    # Verify's run goes on in the new version, as a claim renews it.
    assert %DispatchRun{state: :waiting, stage_id: @verify} = verify = newest_run(ctx.work_item)
    :ok = Stages.renew_run(verify.id)
    _run = claim!(ctx, Keyword.put(@walk, :access_level, :write_no_push))
    assert %DispatchRun{state: :handed_over} = verify = Repo.reload!(verify)
    assert verify.process_version_id == version.id
  end

  ## The way to Release

  # `#41` taken in; its start run picks Verify; Verify's run passes; a member approves:
  # the work item is at Release's gate.
  defp at_release!(ctx) do
    %{scope: scope} = ctx

    row =
      seen!(ctx, "#41", %{
        "title" => "Add gift cards to the checkout",
        "write_path" => "add-gift-cards",
        "base_ref" => "main",
        "body" => "A gift card pays part of the order.",
        "body_format" => "markdown"
      })

    # Take in makes a work item in no stage, its change description, and the start run.
    {:ok, taken} = WorkItems.take_in_change_request(scope, row.public_id)
    work_item = reload(taken)
    ctx = Map.merge(ctx, %{work_item: work_item, source: row})

    assert %WorkItem{stage_id: nil, start_stage_id: nil} = work_item
    assert work_item.source_change_request_id == row.id
    assert %{number: 1} = description = Artifacts.newest(work_item, "change-description")

    assert stored_text(description) ==
             "# Add gift cards to the checkout\n\nA gift card pays part of the order."

    assert [%DispatchRun{state: :waiting, stage_id: nil, list_entry_id: @feedback}] =
             runs(work_item)

    # The start run merges nothing (`base_held`), and may write to `#41`.
    run = claim!(ctx, @walk)
    documents = documents(run)
    assert documents["base_held"] == true

    # The run is one of Analyze feedback, which a note starts.
    assert documents["unfinished_held"] == true

    assert [
             %{
               "collection" => @collection,
               "ref" => "#41",
               "write_path" => "add-gift-cards",
               "base_ref" => "main",
               "why" => "source"
             }
           ] = documents["change_requests"]

    assert %{"session" => 1, "workflow" => "analyze-feedback", "base_held" => true} =
             next!(ctx, run, %{"session" => 0, "state" => nil, "reason" => nil})

    reason = "The change is written; it needs testing."

    verdict!(ctx, run, %{
      "verdict" => "passed",
      "stage" => %{"id" => @verify, "reason" => reason}
    })

    # qory made no merge, so the request has no `base`.
    assert next!(ctx, run, %{"session" => 1, "state" => "succeeded", "reason" => nil}) ==
             %{"next" => "end"}

    end_run!(ctx, run)

    # The verdict's stage moves the work item to Verify, skips each stage before it, and
    # queues Verify's run.
    work_item = reload(work_item)

    assert %WorkItem{stage_id: @verify, start_stage_id: @verify, start_reason: ^reason} =
             work_item

    assert [{@explore, "started_later"}, {@shape, "started_later"}, {@build, "started_later"}] =
             for(skip <- Stages.stage_skips(work_item), do: {skip.stage_id, skip.reason})

    assert %DispatchRun{state: :waiting, stage_id: @verify} = newest_run(work_item)

    # Verify's run tests `#41` from its change description. Its walk resolves the level
    # of verify-implementation, write-no-push.
    run = claim!(ctx, Keyword.put(@walk, :access_level, :write_no_push))

    assert [%{"ref" => "#41", "write_path" => "add-gift-cards", "why" => "source"}] =
             documents(run)["change_requests"]

    index = json_response(read!(ctx, run, "/artifacts"), 200)
    assert Enum.any?(index["artifacts"], &(&1["type"] == "change-description"))

    assert %{"session" => 1, "workflow" => "verify-implementation"} = first_session!(ctx, run)
    # verify-implementation records no verdict (`judges: false`).
    verification!(ctx, run)

    assert %{"session" => 2, "workflow" => "review-verification"} =
             next!(ctx, run, ended(1))

    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(2)) == %{"next" => "end"}
    end_run!(ctx, run)

    work_item = reload(work_item)
    assert_place(work_item, @verify, :at_gate, 1)

    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)
    work_item = reload(work_item)
    assert_place(work_item, @release, :at_gate, 1)

    Map.put(ctx, :work_item, work_item)
  end

  # `#42` seen and linked by a member; the adapter reports its conflict and a person's
  # comment on it.
  defp commented!(ctx) do
    second = seen!(ctx, "#42", %{"title" => "Round the tax", "write_path" => "fix-tax"})
    {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, second)

    event!(ctx, "#42", "change.conflicted", "open", "k-conflict")

    event!(ctx, "#42", "change.review_commented", "open", "C_42", %{
      "comment" => %{
        "author_name" => "Riley Example",
        "text" => "@qory resolve conflicts",
        "url" => "https://code.example.com/acme/shop/pull/42#comment-1"
      }
    })

    comment = Repo.get_by!(Fact, change_request_id: second.id, kind: "change.review_commented")
    Map.merge(ctx, %{second: second, comment: comment})
  end

  # The file of the software factory (harness a80d83f4, modules/software-factory/
  # process.yaml): Deliver, Resolve conflicts and Analyze feedback, with their stages'
  # inputs, outputs, sequences and gates. The texts are left out.
  defp document do
    person = %{"kind" => "person", "approvers" => "members"}
    none = %{"kind" => "none"}
    not_fast = %{"track" => "fast-track"}
    to_build = %{"stage" => @build, "limit" => 2}

    deliver = %{
      "id" => @deliver,
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "start_stage" => %{
        "picked_by" => @feedback,
        "from" => [@shape, @build, @verify],
        "default" => @verify
      },
      "stages" => [
        %{
          "id" => @explore,
          "name" => "Explore",
          "inputs" => [],
          "sequence" => [
            %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "analyze-request"}]}}
          ],
          "outputs" => [output("proposal", true)],
          "gate" => Map.put(person, "tracks", ["standard", "fast-track"])
        },
        %{
          "id" => @shape,
          "name" => "Shape",
          "inputs" => [output("proposal", false)],
          "sequence" => [%{"workflow" => "write-specification"}],
          "outputs" => [
            output("spec", true),
            output("acceptance-criteria", true),
            output("proposal", false),
            output("decision-record", false),
            output("mockup", false),
            output("demo-scenarios", false)
          ],
          "gate" => person,
          "unless" => not_fast
        },
        %{
          "id" => @build,
          "name" => "Build",
          "shared_run" => true,
          "inputs" => [
            output("proposal", true),
            "spec" |> output(true) |> Map.put("unless", not_fast),
            "acceptance-criteria" |> output(true) |> Map.put("unless", not_fast),
            output("demo-scenarios", false)
          ],
          "sequence" => [
            loop([%{"workflow" => "plan-implementation"}], "unless", not_fast),
            loop(
              [%{"workflow" => "write-acceptance-checks", "return" => to_build}],
              "unless",
              not_fast
            ),
            loop(
              [
                %{"workflow" => "implement-plan"},
                %{"workflow" => "review-implementation", "return" => to_build}
              ],
              "unless",
              not_fast
            ),
            loop(
              [%{"workflow" => "implement-fast-track"}, %{"workflow" => "review-fast-track"}],
              "when",
              not_fast
            )
          ],
          "outputs" => [
            output("pull-request", true),
            output("questions", false),
            output("build-report", true),
            output("build-plan", false),
            output("acceptance-lock", false),
            output("build-ledger", false),
            output("demo-script", false),
            output("screenshot", false),
            output("feedback", false)
          ],
          "gate" => none
        },
        %{
          "id" => @verify,
          "name" => "Verify",
          "shared_run" => true,
          "inputs" => [
            output("pull-request", true),
            "spec" |> output(true) |> Map.put("unless", not_fast),
            "acceptance-criteria" |> output(true) |> Map.put("unless", not_fast),
            output("acceptance-lock", false),
            output("build-ledger", false),
            output("build-plan", false),
            output("demo-scenarios", false),
            output("demo-script", false)
          ],
          "sequence" => [
            %{
              "workflow" => "record-demos",
              "return" => to_build,
              "when" => %{"input" => "demo-scenarios"}
            },
            %{"workflow" => "verify-implementation", "unless" => not_fast},
            %{"workflow" => "review-verification", "return" => to_build, "unless" => not_fast}
          ],
          "outputs" => [
            "verification" |> output(true) |> Map.put("unless", not_fast),
            output("demo-evidence", false),
            output("demo-video", false),
            output("screenshot", false),
            output("walkthrough", false)
          ],
          "gate" => person
        },
        %{
          "id" => @release,
          "name" => "Release",
          "hands_over" => true,
          "inputs" => [],
          "sequence" => [],
          "outputs" => [],
          "gate" => person
        }
      ]
    }

    %{
      "schema" => "qory.process/v2",
      "machine" => "default",
      "chain_limit" => 5,
      "tracks" => [
        %{"id" => "standard", "name" => "Standard", "description" => "Spec, build and review."},
        %{"id" => "fast-track", "name" => "Fast track", "description" => "A small change."}
      ],
      "processes" => [
        deliver,
        %{
          "id" => @conflicts,
          "name" => "Resolve conflicts",
          "start" => %{"event" => "change.conflicted", "member" => true},
          "round_limit" => 2,
          "stages" => [
            %{
              "id" => "st_7j81k6kkdz",
              "name" => "Resolve conflicts",
              "shared_run" => true,
              "inputs" => [
                output("proposal", false),
                output("acceptance-criteria", false),
                output("build-plan", false),
                output("acceptance-lock", false)
              ],
              "sequence" => [%{"workflow" => "resolve-conflicts"}],
              "outputs" => [output("questions", false)],
              "gate" => none
            }
          ]
        },
        %{
          "id" => @feedback,
          "name" => "Analyze feedback",
          "start" => %{
            "feedback" => "new",
            "member" => true,
            "when" => %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
          },
          "round_limit" => 2,
          "stages" => [
            %{
              "id" => "st_zr4p98sye1",
              "name" => "Analyze feedback",
              "shared_run" => true,
              "inputs" => [
                output("proposal", false),
                output("spec", false),
                output("acceptance-criteria", false),
                output("demo-scenarios", false)
              ],
              "sequence" => [%{"workflow" => "analyze-feedback"}],
              "outputs" => [
                output("feedback", false),
                output("questions", false),
                output("build-ledger", false)
              ],
              "gate" => none
            }
          ],
          "then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}
        }
      ]
    }
  end

  defp output(type, required), do: %{"type" => type, "required" => required}

  defp loop(body, condition, value),
    do: %{"loop" => %{"rounds" => 2, "body" => body}, condition => value}

  ## The adapter

  # The adapter's signed report of the pull request `ref` of the collection, as it sees
  # it, `change` merged in; the row it made.
  defp seen!(ctx, ref, change) do
    number = String.trim_leading(ref, "#")

    body = %{
      "version" => 1,
      "time" => time(),
      "collection_ref" => @collection,
      "changes" => [
        Map.merge(
          %{
            "ref" => ref,
            "url" => "https://code.example.com/acme/shop/pull/#{number}",
            "change_kind" => "pull-request",
            "links" => [],
            "urls" => [],
            "texts" => []
          },
          change
        )
      ]
    }

    adapter_post!(ctx, "/v1/changes-seen", body)
    Repo.get_by!(ChangeRequest, adapter_id: ctx.adapter.id, external_ref: ref)
  end

  # The adapter's signed event of `kind` in `state` about the pull request `ref`.
  defp event!(ctx, ref, kind, state, key, extra \\ %{}) do
    body =
      Map.merge(
        %{
          "version" => 1,
          "time" => time(),
          "kind" => kind,
          "key" => key,
          "state" => state,
          "summary" => "The pull request needs work.",
          "change_ref" => %{"collection" => @collection, "ref" => ref}
        },
        extra
      )

    adapter_post!(ctx, "/v1/work-item-events", body)
  end

  defp adapter_post!(ctx, target, body) do
    {key, seed} = ctx.adapter_key

    conn =
      signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
        target: target,
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204, conn.resp_body
  end

  # Each post one second later than the one before.
  defp time do
    second = Process.get(:post_second, 0)
    Process.put(:post_second, second + 1)

    DateTime.utc_now()
    |> DateTime.add(second, :second)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  # The adapter's feed has no `change_request` entry, and no version went to a pull
  # request the work item has: nothing could change a pull request between draft and
  # ready, or hand it over.
  defp no_change_entry!(ctx) do
    assert for(%{kind: "change_request"} = entry <- Feed.entries(ctx.adapter), do: entry) == []

    ids = for row <- [ctx[:source], ctx[:second]], row != nil, do: row.id

    assert Repo.all(
             from v in Apiary.Artifacts.Version, where: v.change_request_id in ^ids, select: v.id
           ) == []
  end

  # `row`'s `change.conflicted` record.
  defp conflict(row), do: Repo.get_by!(Fact, change_request_id: row.id, kind: "change.conflicted")

  # The text of the version's first file, as the store keeps it.
  defp stored_text(version) do
    case Artifacts.open_file(hd(version.files)) do
      {:ok, path} when is_binary(path) -> File.read!(path)
      {:ok, stream} -> stream |> Enum.to_list() |> IO.iodata_to_binary()
    end
  end

  ## The run API (`Apiary.WorkflowEndToEnd`)

  # The request before the first session, on a base that is current.
  defp first_session!(ctx, run),
    do:
      next!(ctx, run, %{
        "session" => 0,
        "state" => nil,
        "reason" => nil,
        "base" => "current",
        "base_version" => @base
      })

  # Verify's verification of a work item with no acceptance criteria: no criterion, and no
  # `criteria_version`.
  defp verification!(ctx, run) do
    content = %{
      "target_version" => @base,
      "matrix" => [],
      "failed_scenarios" => [],
      "model_families" => ["Example"]
    }

    body = push_body("verification", "verification.json", content)
    pushed = json_response(write!(ctx, run, "/artifacts", body), 201)
    assert %{"type" => "verification"} = pushed["artifact"]
  end

  # qory's report that the run pushed `commit` to `write_path` of the collection.
  defp pushed!(ctx, run, write_path, commit) do
    body = %{
      "repositories" => [
        %{
          "system" => "code.example.com",
          "path" => "acme/shop",
          "collection" => @collection,
          "write_path" => write_path,
          "commit" => commit
        }
      ]
    }

    assert write!(ctx, run, "/pushed-commits", body).status == 204
  end
end
