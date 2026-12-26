defmodule Apiary.ProcessesTest do
  # A workspace's process: the default document and its schema, the checks of a save, the
  # differences between versions, the placement check, and the versions a save, a trial,
  # making a trial current and dropping one leave, with their entries in the audit trail.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures

  import Apiary.WorkItemsFixtures,
    only: [work_item_fixture: 1, ticket_connection_fixture: 1, backlog_ticket_fixture: 2]

  alias Apiary.{Deletion, Organisations, Processes, Stacks, Stages, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.Qory
  alias Apiary.Organisations.Workspace
  alias Apiary.Processes.Version
  alias Apiary.Stacks.{Sources, Stack}
  alias Apiary.WorkItems.WorkItem

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"

  defp default, do: Processes.default_document("software")

  # `workspace` as one from no Qory template stands: with no stack recorded.
  defp no_stack!(workspace) do
    {1, _rows} =
      Repo.update_all(from(w in Workspace, where: w.id == ^workspace.id), set: [qory_stack: nil])

    Repo.reload!(workspace)
  end

  # A harness repository chosen for the workspace `workspace_id`, or shared with every
  # workspace of the organisation for nil.
  defp repository_harness!(scope, workspace_id) do
    Repo.insert!(%Stack{
      organisation_id: scope.workspace.organisation_id,
      workspace_id: workspace_id,
      choice: :repository,
      version_kind: :commit,
      version_name: String.duplicate("c3", 20),
      harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: core\n"
    })
  end

  # The default document whose Build stage shares one run: `first`, then a loop of
  # `body`.
  defp shared_save(first, body) do
    edit(fn
      %{"id" => @build} = stage ->
        Map.merge(stage, %{
          "shared_run" => true,
          "sequence" => [first, %{"loop" => %{"rounds" => 3, "body" => body}}]
        })

      stage ->
        stage
    end)
  end

  # The default with each stage changed by `fun`, given the stage.
  defp edit(document \\ default(), fun),
    do: %{document | "stages" => Enum.map(document["stages"], fun)}

  defp rename(document \\ default(), id, name),
    do: edit(document, &if(&1["id"] == id, do: %{&1 | "name" => name}, else: &1))

  defp without(document, id),
    do: %{document | "stages" => Enum.reject(document["stages"], &(&1["id"] == id))}

  # A run of the work item's take in 1, its attempt `attempt`, waiting for a claim, under
  # `version`, written directly.
  defp run!(work_item, attempt, version) do
    %DispatchRun{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      process_version_id: version.id
    }
    |> DispatchRun.queue_changeset(%{
      work_item_id: work_item.id,
      step: "workflow",
      take_in: 1,
      attempt: attempt,
      of: 3,
      queued_at: DateTime.utc_now()
    })
    |> Repo.insert!()
  end

  # Another version of `like`'s workspace, with its document, written directly.
  defp version!(%Version{} = like, number, status) do
    Repo.insert!(%Version{
      organisation_id: like.organisation_id,
      workspace_id: like.workspace_id,
      public_id: Apiary.PublicId.generate("pv"),
      number: number,
      status: status,
      document: like.document
    })
  end

  defp errors(document) do
    assert {:error, errors} = Processes.validate(document)
    Enum.map(errors, &{&1.path, &1.error})
  end

  defp entries(organisation_id) do
    Repo.all(
      from e in Entry,
        where: e.organisation_id == ^organisation_id and e.action == "process.edit",
        order_by: [asc: e.inserted_at, asc: e.id]
    )
  end

  describe "the default process" do
    test "is valid against its own schema" do
      assert Processes.validate(default()) == :ok
    end

    test "is Explore, one run of explore-a-ticket, then Shape, Build, Verify and Release, each with a person's gate" do
      assert Enum.map(default()["stages"], & &1["name"]) ==
               ["Explore", "Shape", "Build", "Verify", "Release"]

      [explore | rest] = default()["stages"]
      assert explore["id"] == @explore

      assert explore["sequence"] == [%{"workflow" => "explore-a-ticket"}]

      assert explore["outputs"] == [%{"type" => "proposal", "required" => true}]

      for stage <- rest do
        assert %{"sequence" => [], "inputs" => [], "outputs" => []} = stage
      end

      for stage <- default()["stages"] do
        assert stage["gate"] == %{"kind" => "person", "approvers" => "members"}
        assert stage["id"] =~ ~r/\Ast_[0-9a-hjkmnp-tv-z]{10}\z/
      end
    end

    test "is the process of the template at main's commit, as the stored files have it" do
      assert default() == Qory.template(Qory.current(), "software-factory").process
    end

    test "places only workflows the template's stack lists, so its stages do not wait on a harness update" do
      placed = Enum.flat_map(default()["stages"], &Processes.workflows/1)

      assert placed != []
      assert placed -- Processes.qory_workflows(Qory.current(), "software-factory") == []
    end

    # A take in starts the first workflow of the first stage (`Apiary.Stages.first_workflow/1`).
    # A harness update that renames Explore's workflow, or that drops it from the stack
    # while the template still places it, fails here.
    test "starts the Explore workflow at take in, which the template's stack lists" do
      %{scope: scope} = sign_up_fixture()

      assert Stages.first_workflow(Processes.current(scope.workspace)) == "explore-a-ticket"
      assert "explore-a-ticket" in Qory.workflows(Qory.current(), "software")
    end

    test "is the software type's for a domain without a default, and the template names the type" do
      assert Processes.default_document("example") == default()
      assert Processes.default_document(Apiary.Lingo.Domain.Software) == default()

      assert Processes.template(Apiary.Lingo.Domain.Software) ==
               %{"type" => "qory.software", "version" => 1}
    end
  end

  describe "validate/1" do
    test "refuses another schema, no stages, and a stage without its gate" do
      assert {"#/schema", :schema} in errors(%{default() | "schema" => "qory.process/v3"})
      assert errors(%{default() | "stages" => []}) != []
      assert errors(edit(&Map.delete(&1, "gate"))) != []
      assert errors(:not_a_map) == [{"#", :schema}]
    end

    test "refuses a loop inside a loop, rounds outside 1 to 10, and an empty loop" do
      nested = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}}

      for loop <- [
            %{"rounds" => 2, "body" => [nested]},
            %{"rounds" => 0, "body" => [%{"workflow" => "fix"}]},
            %{"rounds" => 11, "body" => [%{"workflow" => "fix"}]},
            %{"rounds" => 2, "body" => []}
          ] do
        assert errors(rename(@shape, "Shape") |> put_sequence(@shape, [%{"loop" => loop}])) != []
      end
    end

    test "takes a workflow entry with a machine and read access, and a reported check" do
      document =
        default()
        |> put_sequence(@shape, [
          %{"workflow" => "write-specs", "machine" => "large"},
          %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "review", "access" => "read"}]}}
        ])
        |> edit(fn
          %{"id" => @shape} = stage ->
            Map.put(stage, "outputs", [
              %{"type" => "submission", "required" => true, "check" => %{"reported" => "opened"}}
            ])

          stage ->
            stage
        end)

      assert Processes.validate(document) == :ok
      assert errors(put_sequence(default(), @shape, [%{"workflow" => "Write Specs"}])) != []

      assert errors(put_sequence(default(), @shape, [%{"workflow" => "x", "access" => "write"}])) !=
               []
    end

    test "takes a workflow entry with write-no-push access, a writable checkout that has no push credential" do
      document =
        put_sequence(default(), @shape, [%{"workflow" => "x", "access" => "write-no-push"}])

      assert Processes.validate(document) == :ok

      assert errors(put_sequence(default(), @shape, [%{"workflow" => "x", "access" => "push"}])) !=
               []
    end

    test "takes a when condition on an output of an earlier stage, on an entry and an output" do
      shaped =
        default()
        |> put_sequence(@shape, [
          %{"workflow" => "write-specs", "when" => %{"input" => "proposal"}},
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [%{"workflow" => "review", "when" => %{"input" => "proposal"}}]
            }
          }
        ])
        |> edit(fn
          %{"id" => @shape} = stage ->
            Map.put(stage, "outputs", [
              %{"type" => "mockup", "required" => true, "when" => %{"input" => "proposal"}}
            ])

          stage ->
            stage
        end)

      assert Processes.validate(shaped) == :ok
    end

    test "refuses a condition whose input is no output of an earlier stage (:condition_input)" do
      on = &%{"workflow" => &1, "when" => %{"input" => &2}}

      # The first stage has no earlier stage.
      assert errors(put_sequence(default(), @explore, [on.("explore-a-ticket", "proposal")])) ==
               [{"#/stages/0/sequence/0/when/input", :condition_input}]

      assert {:error, [%{detail: "demo-scenarios"}]} =
               Processes.validate(
                 put_sequence(default(), @shape, [on.("write-specs", "demo-scenarios")])
               )

      in_loop = %{"loop" => %{"rounds" => 2, "body" => [on.("review", "demo-scenarios")]}}

      assert errors(put_sequence(default(), @shape, [in_loop])) ==
               [{"#/stages/1/sequence/0/loop/body/0/when/input", :condition_input}]

      output = %{"type" => "mockup", "required" => true, "when" => %{"input" => "mockup"}}

      assert errors(edit(&if(&1["id"] == @shape, do: Map.put(&1, "outputs", [output]), else: &1))) ==
               [{"#/stages/1/outputs/0/when/input", :condition_input}]
    end

    test "takes an output type with a letter first, and refuses another form at the schema" do
      with_output = fn type ->
        output = %{"type" => type, "required" => true}
        edit(&if(&1["id"] == @shape, do: Map.put(&1, "outputs", [output]), else: &1))
      end

      for type <- ["demo-findings", "a1"] do
        assert Processes.validate(with_output.(type)) == :ok, type
      end

      for type <- ["2fa-check", "a--b", "a-", "a" <> String.duplicate("b", 64)] do
        assert {"#/stages/1/outputs/0/type", :schema} in errors(with_output.(type)), type
      end
    end

    test "refuses an output of a type that Qory Apiary alone writes, and takes it as an input" do
      with_types = fn key, types ->
        items = for type <- types, do: %{"type" => type, "required" => true}
        edit(&if(&1["id"] == @shape, do: Map.put(&1, key, items), else: &1))
      end

      document = with_types.("outputs", ~w(mockup change-description))
      assert {:error, [error]} = Processes.validate(document)

      assert error == %{
               path: "#/stages/1/outputs/1/type",
               error: :output_not_allowed,
               detail: "change-description"
             }

      assert ApiaryWeb.StagesLive.Words.refusal(error, document) ==
               "Remove the output change-description from Shape: only Qory Apiary writes it."

      input = with_types.("inputs", ~w(change-description))
      assert Processes.validate(input) == :ok
      types = ~w(proposal change-description)
      assert Processes.placement_check(input, ["explore-a-ticket"], types) == []
    end

    test "refuses a when key other than one input condition" do
      for condition <- [
            %{},
            %{"input" => "proposal", "value" => "short"},
            [%{"input" => "proposal"}],
            %{"input" => "Proposal"}
          ] do
        entry = %{"workflow" => "write-specs", "when" => condition}
        assert errors(put_sequence(default(), @shape, [entry])) != []
      end
    end

    test "takes changed: true on a workflow entry, in when and unless, in a loop's body too" do
      changed = %{"input" => "proposal", "changed" => true}

      document =
        put_sequence(default(), @shape, [
          %{"workflow" => "write-specs", "when" => changed},
          %{"workflow" => "review", "unless" => changed},
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [
                %{"workflow" => "fix", "when" => changed},
                %{"workflow" => "check", "unless" => changed}
              ]
            }
          }
        ])

      assert Processes.validate(document) == :ok
    end

    test "takes feedback: new on a workflow entry, in when and unless, in a loop's body too, the first stage's too" do
      feedback = %{"feedback" => "new"}

      document =
        put_sequence(default(), @shape, [
          %{"workflow" => "triage-review", "when" => feedback},
          %{"workflow" => "review", "unless" => feedback},
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [%{"workflow" => "fix", "when" => feedback}, %{"workflow" => "check"}]
            }
          }
        ])

      assert Processes.validate(document) == :ok

      [first | _rest] = default()["stages"]

      on_first =
        put_sequence(default(), first["id"], [
          %{"workflow" => "explore-a-ticket", "when" => feedback}
        ])

      assert Processes.validate(on_first) == :ok
    end

    test "refuses feedback: new on a stage, a loop, an input and an output, and any other value" do
      feedback = %{"feedback" => "new"}

      for key <- ["when", "unless"] do
        on_stage = edit(&if(&1["id"] == @shape, do: Map.put(&1, key, feedback), else: &1))

        assert errors(on_stage) ==
                 [{"#/stages/1/#{key}/feedback", :condition_feedback_entry_only}]

        loop = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}, key => feedback}

        assert errors(put_sequence(default(), @shape, [loop])) ==
                 [{"#/stages/1/sequence/0/#{key}/feedback", :condition_feedback_entry_only}]

        input = %{"type" => "proposal", "required" => true, key => feedback}

        assert errors(edit(&if(&1["id"] == @shape, do: Map.put(&1, "inputs", [input]), else: &1))) ==
                 [{"#/stages/1/inputs/0/#{key}/feedback", :condition_feedback_entry_only}]

        output = %{"type" => "mockup", "required" => true, key => feedback}

        assert errors(
                 edit(&if(&1["id"] == @shape, do: Map.put(&1, "outputs", [output]), else: &1))
               ) ==
                 [{"#/stages/1/outputs/0/#{key}/feedback", :condition_feedback_entry_only}]

        for value <- ["old", true, nil] do
          entry = %{"workflow" => "triage-review", key => %{"feedback" => value}}

          assert {"#/stages/1/sequence/0", :schema} in errors(
                   put_sequence(default(), @shape, [entry])
                 )
        end

        both = %{
          "workflow" => "triage-review",
          key => %{"feedback" => "new", "input" => "proposal"}
        }

        assert {"#/stages/1/sequence/0", :schema} in errors(
                 put_sequence(default(), @shape, [both])
               )
      end
    end

    test "refuses changed: true on a stage, a loop, an input and an output (:condition_changed_entry_only)" do
      changed = %{"input" => "proposal", "changed" => true}

      for key <- ["when", "unless"] do
        on_stage = edit(&if(&1["id"] == @shape, do: Map.put(&1, key, changed), else: &1))
        assert errors(on_stage) == [{"#/stages/1/#{key}/changed", :condition_changed_entry_only}]

        loop = %{
          "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]},
          key => changed
        }

        assert errors(put_sequence(default(), @shape, [loop])) ==
                 [{"#/stages/1/sequence/0/#{key}/changed", :condition_changed_entry_only}]

        input = %{"type" => "proposal", "required" => true, key => changed}

        assert errors(edit(&if(&1["id"] == @shape, do: Map.put(&1, "inputs", [input]), else: &1))) ==
                 [{"#/stages/1/inputs/0/#{key}/changed", :condition_changed_entry_only}]

        output = %{"type" => "mockup", "required" => true, key => changed}

        assert errors(
                 edit(&if(&1["id"] == @shape, do: Map.put(&1, "outputs", [output]), else: &1))
               ) ==
                 [{"#/stages/1/outputs/0/#{key}/changed", :condition_changed_entry_only}]
      end
    end

    test "a workflow key on a stage, an input or an output does not make it an entry" do
      changed = %{"input" => "proposal", "changed" => true}

      on_stage =
        edit(
          &if(&1["id"] == @shape,
            do: Map.merge(&1, %{"workflow" => "x", "when" => changed}),
            else: &1
          )
        )

      assert errors(on_stage) == [{"#/stages/1/when/changed", :condition_changed_entry_only}]

      output = %{"type" => "mockup", "required" => true, "workflow" => "x", "when" => changed}

      assert errors(edit(&if(&1["id"] == @shape, do: Map.put(&1, "outputs", [output]), else: &1))) ==
               [{"#/stages/1/outputs/0/when/changed", :condition_changed_entry_only}]
    end

    test "refuses changed: true on an unknown type and a non-entry with both errors, the type first" do
      on = %{"input" => "demo-scenarios", "changed" => true}
      loop = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}, "when" => on}

      assert errors(put_sequence(default(), @shape, [loop])) == [
               {"#/stages/1/sequence/0/when/input", :condition_input},
               {"#/stages/1/sequence/0/when/changed", :condition_changed_entry_only}
             ]
    end

    test "refuses a changed key that is not true, and one beside no input" do
      for value <- [false, "true", nil, 1] do
        for key <- ["when", "unless"] do
          entry = %{
            "workflow" => "write-specs",
            key => %{"input" => "proposal", "changed" => value}
          }

          assert {"#/stages/1/sequence/0", :schema} in errors(
                   put_sequence(default(), @shape, [entry])
                 )
        end
      end

      for condition <- [
            %{"changed" => true},
            %{"track" => "standard", "changed" => true},
            %{"input" => "proposal", "changed" => true, "value" => "short"}
          ] do
        entry = %{"workflow" => "write-specs", "when" => condition}
        assert errors(put_sequence(default(), @shape, [entry])) != []
      end
    end

    test "refuses changed: true on an input that no earlier stage outputs (:condition_input)" do
      changed = &%{"workflow" => &1, "when" => %{"input" => &2, "changed" => true}}

      assert errors(put_sequence(default(), @explore, [changed.("explore-a-ticket", "proposal")])) ==
               [{"#/stages/0/sequence/0/when/input", :condition_input}]

      assert errors(put_sequence(default(), @shape, [changed.("write-specs", "demo-scenarios")])) ==
               [{"#/stages/1/sequence/0/when/input", :condition_input}]

      unless_changed = %{
        "workflow" => "write-specs",
        "unless" => %{"input" => "demo-scenarios", "changed" => true}
      }

      assert errors(put_sequence(default(), @shape, [unless_changed])) ==
               [{"#/stages/1/sequence/0/unless/input", :condition_input}]
    end

    test "takes a document with no tracks, as before" do
      refute Map.has_key?(default(), "tracks")
      assert Processes.validate(default()) == :ok
    end

    test "takes tracks, a gate that offers them, and track and input conditions after that gate" do
      on_fast = %{"track" => "fast-track"}

      document =
        tracked()
        |> put_sequence(@shape, [
          %{"workflow" => "write-specs", "when" => on_fast},
          %{"workflow" => "review", "unless" => on_fast},
          %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix", "when" => on_fast}]}},
          %{
            "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]},
            "unless" => %{"track" => "standard"}
          }
        ])
        |> edit(fn
          %{"id" => @shape} = stage ->
            stage
            |> Map.put("when", on_fast)
            |> Map.put("inputs", [
              %{"type" => "proposal", "required" => true, "when" => on_fast},
              %{"type" => "proposal", "required" => false, "unless" => %{"input" => "proposal"}}
            ])

          stage ->
            stage
        end)

      assert Processes.validate(document) == :ok
    end

    test "refuses a track id that has another form, or a track without a name" do
      for {track, path} <- [
            {%{"id" => "Fast", "name" => "Fast track"}, "#/tracks/0/id"},
            {%{"id" => "fast_track", "name" => "Fast track"}, "#/tracks/0/id"},
            {%{"id" => "-fast", "name" => "Fast track"}, "#/tracks/0/id"},
            {%{"id" => "fast-", "name" => "Fast track"}, "#/tracks/0/id"},
            {%{"id" => String.duplicate("a", 41), "name" => "Fast track"}, "#/tracks/0/id"},
            # An empty name breaks minLength and the pattern: two errors at its place.
            {%{"id" => "fast-track", "name" => ""}, ["#/tracks/0/name", "#/tracks/0/name"]},
            {%{
               "id" => "fast-track",
               "name" => "Fast",
               "description" => String.duplicate("a", 501)
             }, "#/tracks/0/description"},
            {%{"name" => "Fast track"}, "#/tracks/0"}
          ] do
        assert errors(Map.put(default(), "tracks", [track])) == expected(path)
      end

      eleven = for n <- 1..11, do: %{"id" => "track-#{n}", "name" => "Track #{n}"}
      assert errors(Map.put(default(), "tracks", eleven)) == chain("#/tracks")
    end

    test "refuses a track id twice (:duplicate_track_id)" do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"},
        %{"id" => "standard", "name" => "Standard again"}
      ]

      assert errors(Map.put(default(), "tracks", tracks)) ==
               [{"#/tracks/2/id", :duplicate_track_id}]
    end

    test "refuses a gate that offers a track the document does not declare (:gate_track)" do
      document = with_gate_tracks(tracked(), @explore, ["standard", "express"])

      assert errors(document) == [{"#/stages/0/gate/tracks/1", :gate_track}]
      assert {:error, [%{detail: "express"}]} = Processes.validate(document)

      assert errors(Map.delete(document, "tracks")) ==
               [
                 {"#/stages/0/gate/tracks/0", :gate_track},
                 {"#/stages/0/gate/tracks/1", :gate_track}
               ]
    end

    test "refuses a track twice in a gate, and tracks on a gate of kind none" do
      assert errors(with_gate_tracks(tracked(), @explore, ["standard", "standard"])) ==
               chain("#/stages/0/gate/tracks")

      none =
        edit(tracked(), fn
          %{"id" => @explore} = stage ->
            %{stage | "gate" => %{"kind" => "none", "tracks" => ["standard"]}}

          stage ->
            stage
        end)

      assert errors(none) == [{"#/stages/0/gate/tracks", :gate_none_tracks}]

      empty =
        edit(tracked(), fn
          %{"id" => @explore} = stage -> %{stage | "gate" => %{"kind" => "none", "tracks" => []}}
          stage -> stage
        end)

      assert Processes.validate(empty) == :ok
    end

    test "refuses a track condition that no earlier gate offers (:condition_track)" do
      on = &%{"workflow" => &1, "when" => %{"track" => &2}}

      # The gate of the stage itself comes after its sequence.
      assert errors(put_sequence(tracked(), @explore, [on.("explore-a-ticket", "standard")])) ==
               [{"#/stages/0/sequence/0/when/track", :condition_track}]

      # A track the document declares but no gate offers.
      declared = Map.update!(tracked(), "tracks", &(&1 ++ [%{"id" => "slow", "name" => "Slow"}]))

      assert errors(put_sequence(declared, @shape, [on.("write-specs", "slow")])) ==
               [{"#/stages/1/sequence/0/when/track", :condition_track}]

      # A track the document does not declare.
      assert {:error, [%{detail: "express", error: :condition_track}]} =
               Processes.validate(
                 put_sequence(tracked(), @shape, [on.("write-specs", "express")])
               )

      # An earlier stage that offers a track makes it possible; a later one does not.
      later =
        tracked()
        |> with_gate_tracks(@explore, [])
        |> with_gate_tracks(@shape, ["standard"])
        |> put_sequence(@shape, [on.("write-specs", "standard")])

      assert errors(later) == [{"#/stages/1/sequence/0/when/track", :condition_track}]
    end

    test "refuses a condition on the first stage, a loop, an input and a stage, by input or by track" do
      first = fn condition ->
        edit(&if(&1["id"] == @explore, do: Map.put(&1, "when", condition), else: &1))
      end

      assert errors(first.(%{"input" => "proposal"})) == [
               {"#/stages/0/when/input", :condition_input}
             ]

      assert errors(first.(%{"track" => "standard"})) == [
               {"#/stages/0/when/track", :condition_track}
             ]

      assert errors(
               edit(
                 &if(&1["id"] == @explore,
                   do: Map.put(&1, "unless", %{"input" => "proposal"}),
                   else: &1
                 )
               )
             ) == [{"#/stages/0/unless/input", :condition_input}]

      loop = %{
        "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]},
        "unless" => %{"input" => "demo-scenarios"}
      }

      assert errors(put_sequence(default(), @shape, [loop])) ==
               [{"#/stages/1/sequence/0/unless/input", :condition_input}]

      input = %{
        "type" => "proposal",
        "required" => true,
        "when" => %{"input" => "demo-scenarios"}
      }

      assert errors(edit(&if(&1["id"] == @shape, do: Map.put(&1, "inputs", [input]), else: &1))) ==
               [{"#/stages/1/inputs/0/when/input", :condition_input}]

      unless_entry = %{"workflow" => "write-specs", "unless" => %{"input" => "demo-scenarios"}}

      assert errors(put_sequence(default(), @shape, [unless_entry])) ==
               [{"#/stages/1/sequence/0/unless/input", :condition_input}]
    end

    test "refuses a condition with both keys, another key, or a value of another kind" do
      for condition <- [
            %{"input" => "proposal", "track" => "standard"},
            %{"track" => "standard", "value" => "x"},
            %{"track" => "Standard"},
            %{},
            [%{"track" => "standard"}]
          ] do
        for key <- ["when", "unless"] do
          entry = %{"workflow" => "write-specs", key => condition}

          assert errors(put_sequence(tracked(), @shape, [entry])) ==
                   chain("#/stages/1/sequence/0")
        end
      end
    end

    test "refuses an item with both when and unless (:condition_both), on each kind of item" do
      both = %{"when" => %{"track" => "standard"}, "unless" => %{"track" => "fast-track"}}
      on_shape = &edit(tracked(), fn s -> if(s["id"] == @shape, do: &1.(s), else: s) end)

      assert errors(on_shape.(&Map.merge(&1, both))) == [{"#/stages/1", :condition_both}]

      entry = Map.merge(%{"workflow" => "write-specs"}, both)

      assert errors(put_sequence(tracked(), @shape, [entry])) == [
               {"#/stages/1/sequence/0", :condition_both}
             ]

      loop = Map.merge(%{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}}, both)

      assert errors(put_sequence(tracked(), @shape, [loop])) == [
               {"#/stages/1/sequence/0", :condition_both}
             ]

      body = %{"loop" => %{"rounds" => 2, "body" => [entry]}}

      assert errors(put_sequence(tracked(), @shape, [body])) ==
               [{"#/stages/1/sequence/0/loop/body/0", :condition_both}]

      input = Map.merge(%{"type" => "proposal", "required" => true}, both)

      assert errors(on_shape.(&Map.put(&1, "inputs", [input]))) ==
               [{"#/stages/1/inputs/0", :condition_both}]

      # One condition of each key is valid.
      assert Processes.validate(
               put_sequence(tracked(), @shape, [
                 %{entry | "workflow" => "x"} |> Map.delete("when")
               ])
             ) == :ok
    end

    test "takes when and unless with a track or an input on an output, with the checks of any condition" do
      output = &(%{"type" => "mockup", "required" => true} |> Map.merge(&1))

      document =
        tracked()
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"}
        ])
        |> with_gate_tracks(@explore, ["standard", "fast-track"])

      put =
        &edit(document, fn s ->
          if(s["id"] == @shape, do: Map.put(s, "outputs", [&1]), else: s)
        end)

      for condition <- [
            %{"when" => %{"track" => "standard"}},
            %{"unless" => %{"track" => "fast-track"}},
            %{"when" => %{"input" => "proposal"}},
            %{"unless" => %{"input" => "proposal"}}
          ] do
        assert Processes.validate(put.(output.(condition))) == :ok
      end

      assert errors(put.(output.(%{"unless" => %{"track" => "slow"}}))) ==
               [{"#/stages/1/outputs/0/unless/track", :condition_track}]

      assert errors(put.(output.(%{"when" => %{"track" => "slow"}}))) ==
               [{"#/stages/1/outputs/0/when/track", :condition_track}]

      assert errors(put.(output.(%{"unless" => %{"input" => "mockup"}}))) ==
               [{"#/stages/1/outputs/0/unless/input", :condition_input}]

      both = %{"when" => %{"track" => "standard"}, "unless" => %{"track" => "fast-track"}}
      assert errors(put.(output.(both))) == [{"#/stages/1/outputs/0", :condition_both}]

      two_tests = %{"unless" => %{"track" => "fast-track", "input" => "proposal"}}
      assert errors(put.(output.(two_tests))) != []
    end

    test "takes first_attempt on a workflow entry outside a loop, and refuses it in a loop body" do
      entry = %{"workflow" => "make-a-small-change", "first_attempt" => true}

      assert Processes.validate(put_sequence(default(), @shape, [entry])) == :ok

      assert errors(put_sequence(default(), @shape, [%{entry | "first_attempt" => "yes"}])) ==
               chain("#/stages/1/sequence/0")

      for value <- [true, false] do
        body = %{"loop" => %{"rounds" => 2, "body" => [%{entry | "first_attempt" => value}]}}

        assert errors(put_sequence(default(), @shape, [body])) == chain("#/stages/1/sequence/0")
      end

      plain = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}}
      assert Processes.validate(put_sequence(default(), @shape, [plain])) == :ok
    end

    test "takes full_suite false on a workflow entry, in a loop body too, and refuses any other value" do
      entry = %{"workflow" => "write-acceptance-checks", "full_suite" => false}
      loop = fn entry -> %{"loop" => %{"rounds" => 2, "body" => [entry]}} end

      assert Processes.validate(put_sequence(default(), @shape, [entry])) == :ok
      assert Processes.validate(put_sequence(default(), @shape, [loop.(entry)])) == :ok

      for value <- [true, "no"] do
        assert errors(put_sequence(default(), @shape, [%{entry | "full_suite" => value}])) ==
                 chain("#/stages/1/sequence/0")

        assert errors(put_sequence(default(), @shape, [loop.(%{entry | "full_suite" => value})])) ==
                 chain("#/stages/1/sequence/0")
      end
    end

    test "refuses a key of an input or a loop entry that the schema does not list" do
      input = %{"type" => "proposal", "required" => true, "value" => "x"}

      assert {"#/stages/1/inputs/0/value", :schema} in errors(
               edit(&if(&1["id"] == @shape, do: Map.put(&1, "inputs", [input]), else: &1))
             )

      loop = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}, "rounds" => 3}

      assert {"#/stages/1/sequence/0", :schema} in errors(put_sequence(default(), @shape, [loop]))

      both = %{
        "workflow" => "fix",
        "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}
      }

      assert errors(put_sequence(default(), @shape, [both])) == chain("#/stages/1/sequence/0")
    end

    test "refuses a stage id or a stage name twice, names compared trimmed and without case" do
      [explore, shape | rest] = default()["stages"]

      assert errors(%{default() | "stages" => [explore, %{shape | "id" => @explore} | rest]}) ==
               [{"#/stages/1/id", :duplicate_stage_id}]

      assert errors(%{default() | "stages" => [explore, %{shape | "name" => " explore "} | rest]}) ==
               [{"#/stages/1/name", :duplicate_stage_name}]
    end

    test "takes a stage with or without a description of at most 500 characters" do
      described = &if(&1["id"] == @shape, do: Map.put(&1, "description", &2), else: &1)

      assert Enum.all?(default()["stages"], &(not Map.has_key?(&1, "description")))
      assert Processes.validate(default()) == :ok

      with_line_break = edit(&described.(&1, "Turn the ticket into a plan.\nKeep it short."))
      assert Processes.validate(with_line_break) == :ok

      assert Processes.validate(edit(&described.(&1, String.duplicate("é", 500)))) == :ok

      assert {"#/stages/1/description", :schema} in errors(
               edit(&described.(&1, String.duplicate("a", 501)))
             )

      assert {"#/stages/1/description", :schema} in errors(edit(&described.(&1, 42)))
    end

    test "description/1: line breaks as LF, and at most 500 code points of whole graphemes" do
      assert Processes.description("Plan.\r\nCheck.\rSend.") == "Plan.\nCheck.\nSend."
      assert Processes.description(String.duplicate("a", 501)) == String.duplicate("a", 500)

      # "é" as "e" and a combining accent: one grapheme, two code points.
      accent = "e\u0301"
      text = Processes.description(String.duplicate(accent, 300))
      assert text == String.duplicate(accent, 250)
      assert length(String.codepoints(text)) == 500
      assert String.length(text) == 250
      assert Processes.validate(edit(&Map.put(&1, "description", text))) == :ok

      # A text of 301 graphemes and 601 code points: the cut keeps 499, as one more
      # grapheme would go over the schema's maxLength of 500.
      assert Processes.description("a" <> String.duplicate(accent, 300)) ==
               "a" <> String.duplicate(accent, 249)
    end

    test "description/1 reads no grapheme after the limit" do
      text = String.duplicate("a", 1_000_000)

      {cut, reductions} =
        Task.async(fn ->
          {:reductions, before} = Process.info(self(), :reductions)
          cut = Processes.description(text)
          {:reductions, later} = Process.info(self(), :reductions)
          {cut, later - before}
        end)
        |> Task.await()

      assert cut == String.duplicate("a", 500)

      # A cut that reads all 1,000,000 graphemes takes over 4,000,000 reductions.
      assert reductions < 100_000
    end

    test "a description has no line break or space at the start or the end; inner breaks stay" do
      assert Processes.description("\r\n \nPlan.\r\n\r\nCheck.\n \r") == "Plan.\n\nCheck."

      assert Processes.description(" \n" <> String.duplicate("a", 500) <> "b") ==
               String.duplicate("a", 500)

      assert Processes.description(String.duplicate("a", 499) <> "\nb") ==
               String.duplicate("a", 499)

      stage = %{"id" => "st_0000000000", "description" => "\r\nPlan.\r\nCheck.\r\n"}

      assert Processes.with_description_line_breaks(%{"stages" => [stage]}) ==
               %{"stages" => [%{stage | "description" => "Plan.\nCheck."}]}

      # A blank description has no key, as the stage form saves it.
      blank = %{stage | "description" => " \r\n\n "}

      assert Processes.with_description_line_breaks(%{"stages" => [blank]}) ==
               %{"stages" => [Map.delete(stage, "description")]}
    end

    test "has no time limit on a workflow entry: a workflow's limit is in the time limits" do
      schema =
        :apiary
        |> Application.app_dir("priv/schemas/process/v1.schema.json")
        |> File.read!()

      keys = Map.keys(Jason.decode!(schema)["$defs"]["workflow_entry"]["properties"])

      assert "workflow" in keys
      refute Enum.any?(keys, &(&1 =~ ~r/limit|time/))
      refute schema =~ "time_limit"
    end

    test "keeps fields the schema does not list" do
      document =
        default()
        |> Map.put("layout", %{"zoom" => 2})
        |> edit(&Map.put(&1, "colour", "amber"))

      assert Processes.validate(document) == :ok
    end

    test "refuses a document over the limits before the schema reads it" do
      assert errors(Map.put(default(), "notes", List.duplicate("a", 65))) == [{"#", :too_large}]
    end
  end

  # The default with the tracks Standard and Fast track, and Explore's gate offering both.
  defp tracked do
    document =
      Map.put(default(), "tracks", [
        %{"id" => "standard", "name" => "Standard", "description" => "Every stage runs."},
        %{"id" => "fast-track", "name" => "Fast track"}
      ])

    with_gate_tracks(document, @explore, ["standard", "fast-track"])
  end

  defp with_gate_tracks(document, id, tracks),
    do:
      edit(document, fn
        %{"id" => ^id, "gate" => gate} = stage ->
          %{stage | "gate" => Map.put(gate, "tracks", tracks)}

        stage ->
          stage
      end)

  # JSV reports a schema refusal at each place from the document down to the value:
  # `chain("#/tracks/0/id")` is `#`, `#/tracks`, `#/tracks/0` and `#/tracks/0/id`.
  defp chain(path) do
    [first | rest] = String.split(path, "/")

    rest
    |> Enum.scan(first, &(&2 <> "/" <> &1))
    |> then(&[first | &1])
    |> Enum.map(&{&1, :schema})
  end

  # `chain/1` of a place, then each place in the list after it once more: JSV reports two
  # errors at a value that breaks two keywords.
  defp expected([path | more]), do: chain(path) ++ Enum.map(more, &{&1, :schema})
  defp expected(path), do: chain(path)

  defp put_sequence(document, id, sequence),
    do: edit(document, &if(&1["id"] == id, do: %{&1 | "sequence" => sequence}, else: &1))

  test "process_id/1 is pr_ and 10 Crockford base32 characters, the same for a workspace" do
    workspace_id = Ecto.UUID.generate()
    id = Processes.process_id(workspace_id)
    assert id =~ ~r/\Apr_[0-9a-hjkmnp-tv-z]{10}\z/
    assert Processes.process_id(workspace_id) == id
    assert Processes.process_id(Ecto.UUID.generate()) != id
  end

  test "new_stage_id/0 mints st_ and 10 Crockford base32 characters, fresh each time" do
    ids = for _ <- 1..50, do: Processes.new_stage_id()
    assert Enum.all?(ids, &(&1 =~ ~r/\Ast_[0-9a-hjkmnp-tv-z]{10}\z/))
    assert Enum.uniq(ids) == ids
  end

  test "new_process_id/0 mints pr_ and 10 Crockford base32 characters, fresh each time" do
    ids = for _ <- 1..50, do: Processes.new_process_id()
    assert Enum.all?(ids, &(&1 =~ ~r/\Apr_[0-9a-hjkmnp-tv-z]{10}\z/))
    assert Enum.uniq(ids) == ids
  end

  test "stage/2 finds a stage by its id, and nil for none" do
    assert %{"name" => "Shape"} = Processes.stage(default(), @shape)
    assert Processes.stage(default(), "st_0000000000") == nil
    assert Processes.stage(default(), nil) == nil
  end

  describe "a v2 document" do
    @deliver "pr_0000000001"
    @fix "pr_0000000002"
    @fix_stage "st_00000000f1"

    # The default's stages as the process Deliver, which starts at take in, and a process
    # Fix with one stage, which an event and a member start and whose result moves Deliver
    # back to Build.
    defp v2 do
      %{
        "schema" => "qory.process/v2",
        "machine" => "default",
        "chain_limit" => 3,
        "processes" => [
          %{
            "id" => @deliver,
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "start_stage" => %{
              "picked_by" => @fix,
              "from" => [@shape, @build],
              "default" => @build
            },
            "stages" => default()["stages"]
          },
          %{
            "id" => @fix,
            "name" => "Fix",
            "start" => %{"event" => "change.checks_failed", "member" => true},
            "round_limit" => 2,
            "stages" => [
              %{
                "id" => @fix_stage,
                "name" => "Fix",
                "shared_run" => true,
                "sequence" => [%{"workflow" => "fix-failed-checks"}],
                "gate" => %{"kind" => "none"}
              }
            ],
            "then" => %{"passed" => %{"process" => @deliver, "stage" => @build}}
          }
        ]
      }
    end

    test "refuses full_suite true on an entry of a loop body" do
      body = [%{"workflow" => "write-acceptance-checks", "full_suite" => true}]

      document =
        update_in(v2(), ["processes", Access.at(1), "stages", Access.at(0), "sequence"], fn _ ->
          [%{"loop" => %{"rounds" => 2, "body" => body}}]
        end)

      assert {:error, errors} = Processes.validate(document)

      assert {"#/processes/1/stages/0/sequence/0", :schema} in Enum.map(
               errors,
               &{&1.path, &1.error}
             )
    end

    test "reads its processes in rank order, and a v1 document as one process at take in" do
      assert [%{"id" => @deliver}, %{"id" => @fix}] = Processes.processes(v2())
      assert length(Processes.stages(v2())) == length(default()["stages"]) + 1
      assert Processes.stage(v2(), @fix_stage)["name"] == "Fix"
      assert Processes.process_of(v2(), @fix_stage)["id"] == @fix
      assert Processes.process_of(v2(), @build)["id"] == @deliver
      assert Processes.shared_run?(Processes.stage(v2(), @fix_stage))

      assert [%{"start" => %{"take_in" => true}, "stages" => stages}] =
               Processes.processes(default())

      assert stages == default()["stages"]
      refute Map.has_key?(hd(Processes.processes(default())), "id")
    end

    test "passes the schema and the stage rules" do
      assert Processes.validate(v2()) == :ok
    end

    test "is refused where qory's schema refuses it, with no rule of its own" do
      bad_id = put_in(v2(), ["processes", Access.at(1), "id"], "pr_1")
      assert {"#/processes/1/id", :schema} in errors(bad_id)

      work_stage = Map.put(v2(), "work_stage", @build)
      assert errors(work_stage) != []

      no_start = update_in(v2(), ["processes", Access.at(0)], &Map.delete(&1, "start"))
      assert errors(no_start) != []

      # Ids that name no process or stage of the file are for qory's check alone.
      unknown =
        put_in(v2(), ["processes", Access.at(1), "then", "passed"], %{
          "process" => "pr_0000000009",
          "stage" => "st_0000000009"
        })

      assert Processes.validate(unknown) == :ok
    end

    test "checks each process's stages by the rules of a v1 document, at their place" do
      no_gate =
        update_in(
          v2(),
          ["processes", Access.at(1), "stages", Access.at(0)],
          &Map.delete(&1, "gate")
        )

      assert Enum.any?(errors(no_gate), &match?({"#/processes/1/stages/0" <> _, :schema}, &1))
    end

    test "hands a work item over from a stage of its own process only" do
      marked = fn document, process, stage_id ->
        update_in(document, ["processes", Access.at(process), "stages"], fn stages ->
          Enum.map(
            stages,
            &if(&1["id"] == stage_id, do: Map.put(&1, "hands_over", true), else: &1)
          )
        end)
      end

      at_build = marked.(v2(), 0, @build)
      assert Processes.handed_over?(at_build, @build)
      refute Processes.handed_over?(at_build, @shape)
      refute Processes.handed_over?(at_build, @fix_stage)

      at_fix = marked.(v2(), 1, @fix_stage)
      assert Processes.handed_over?(at_fix, @fix_stage)
      refute Processes.handed_over?(at_fix, @build)
    end

    test "lists an input that no earlier stage of its own process outputs" do
      fix_first =
        v2()
        |> update_in(["processes"], &Enum.reverse/1)
        |> update_in(["processes", Access.at(0), "stages", Access.at(0)], fn stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "proposal", "required" => false}],
            "outputs" => [%{"type" => "walkthrough", "required" => false}]
          })
        end)
        |> update_in(["processes", Access.at(1), "stages"], fn stages ->
          Enum.map(stages, fn
            %{"id" => @shape} = stage ->
              Map.put(stage, "inputs", [%{"type" => "walkthrough", "required" => false}])

            stage ->
              stage
          end)
        end)

      declared = ["explore-a-ticket", "fix-failed-checks"]

      assert Processes.placement_check(fix_first, declared, ~w(proposal walkthrough)) == [
               {:input_not_output, @fix_stage, "proposal"},
               {:input_not_output, @shape, "walkthrough"}
             ]
    end

    test "gives a run the id of the process that has its stage" do
      %{scope: scope} = sign_up_fixture()
      version = %{Processes.current(scope.workspace) | document: v2()}

      assert Processes.process_id(version, @fix_stage) == @fix
      assert Processes.process_id(version, @build) == @deliver
      assert Processes.process_id(version, "st_0000000009") == nil

      v1 = %{version | document: default()}
      assert Processes.process_id(v1, @build) == Processes.process_id(scope.workspace.id)
    end
  end

  describe "a stage with shared_run" do
    # One stage whose workflows run as sessions of one run: two entries, then a loop of two.
    defp shared(entries \\ %{}, document \\ %{}) do
      at = fn key -> Map.get(entries, key, %{}) end

      stage = %{
        "id" => "st_b0000000r1",
        "name" => "Build",
        "shared_run" => true,
        "sequence" => [
          Map.merge(%{"workflow" => "plan-the-build"}, at.(0)),
          Map.merge(%{"workflow" => "write-acceptance-checks"}, at.(1)),
          %{
            "loop" => %{
              "rounds" => 3,
              "body" => [
                Map.merge(%{"workflow" => "implement-changes"}, at.(2)),
                Map.merge(%{"workflow" => "review-changes"}, at.(3))
              ]
            }
          }
        ],
        "gate" => %{"kind" => "none"}
      }

      Map.merge(%{"schema" => "qory.process/v1", "stages" => [stage]}, document)
    end

    defp shared_errors(document) do
      assert {:error, errors} = Processes.validate(document)
      Enum.map(errors, &{&1.path, &1.error, &1.detail})
    end

    test "is false by default, and a boolean" do
      [stage] = shared()["stages"]
      assert Processes.shared_run?(stage)
      refute Processes.shared_run?(Map.delete(stage, "shared_run"))
      refute Processes.shared_run?(%{stage | "shared_run" => false})

      assert {"#/stages/0/shared_run", :schema} in errors(%{
               shared()
               | "stages" => [%{stage | "shared_run" => "yes"}]
             })
    end

    test "accepts entries with one access level and machine type, loop included" do
      same = %{"access" => "write-no-push", "machine" => "large"}

      assert Processes.validate(shared()) == :ok
      assert Processes.validate(shared(%{0 => same, 1 => same, 2 => same, 3 => same})) == :ok

      # The document's machine type is the machine type of an entry that sets none.
      assert Processes.validate(shared(%{1 => %{"machine" => "large"}}, %{"machine" => "large"})) ==
               :ok
    end

    test "accepts read entries beside write entries, as the Build loop has them" do
      read = %{"access" => "read"}

      # implement-changes writes and review-changes reads, in the loop.
      assert Processes.validate(shared(%{3 => read})) == :ok
      assert Processes.validate(shared(%{0 => read, 3 => read})) == :ok

      # The level its harness declares makes review-changes read.
      assert Processes.validate(shared(), %{"review-changes" => :read}) == :ok
    end

    test "accepts read entries beside write-no-push entries, in a loop and outside" do
      read = %{"access" => "read"}
      no_push = %{"access" => "write-no-push"}

      # Outside the loop: plan-the-build reads, the others write without a push.
      assert Processes.validate(shared(%{0 => read, 1 => no_push, 2 => no_push, 3 => no_push})) ==
               :ok

      # In the loop: review-changes reads after implement-changes.
      assert Processes.validate(shared(%{0 => no_push, 1 => no_push, 2 => no_push, 3 => read})) ==
               :ok

      # The level its harness declares makes review-changes read.
      assert Processes.validate(
               shared(%{0 => no_push, 1 => no_push, 2 => no_push}),
               %{"review-changes" => :read}
             ) == :ok
    end

    test "takes the lower of an entry's access and its process's, those in a loop included" do
      %{"stages" => stages} = shared(%{0 => %{"access" => "read"}, 3 => %{"access" => "read"}})

      file = fn access ->
        process = %{"id" => "pr_7whv0xsbsg", "name" => "Fix", "start" => %{"member" => true}}
        process = Map.merge(process, %{"access" => access, "stages" => stages})
        %{"schema" => "qory.process/v2", "machine" => "default", "processes" => [process]}
      end

      levels = fn access ->
        assert Processes.validate(file.(access)) == :ok

        [plan, checks, %{"loop" => %{"body" => body}}] =
          Processes.run_stage(file.(access), "st_b0000000r1")["sequence"]

        Enum.map([plan, checks | body], & &1["access"])
      end

      assert levels.("write") == ["read", nil, nil, "read"]
      assert levels.("write-no-push") == ["read", "write-no-push", "write-no-push", "read"]
      assert levels.("read") == ["read", "read", "read", "read"]

      # A harness that sets one of them write-no-push beside write refuses the stage
      # unless the process's access makes them one level.
      harness = %{"write-acceptance-checks" => :write_no_push}
      assert Processes.validate(file.("write-no-push"), harness) == :ok

      assert {:error, [%{error: :shared_run_differs}]} =
               Processes.validate(file.("write"), harness)
    end

    # The first two cases guard against a rule that lets every mix share one run; the
    # last fails under a rule that refuses read beside write.
    test "fails on any other mix of access levels, at the first entry that makes it" do
      read = %{"access" => "read"}
      no_push = %{"access" => "write-no-push"}

      # write-no-push beside write.
      assert shared_errors(shared(%{3 => no_push})) ==
               [{"#/stages/0/sequence/2/loop/body/1", :shared_run_differs, :access}]

      assert shared_errors(shared(%{0 => no_push})) ==
               [{"#/stages/0/sequence/1", :shared_run_differs, :access}]

      # All three: read beside write fits, until write-no-push.
      assert shared_errors(shared(%{1 => read, 3 => no_push})) ==
               [{"#/stages/0/sequence/2/loop/body/1", :shared_run_differs, :access}]
    end

    test "fails on entries that differ in machine type, the document's included" do
      assert shared_errors(shared(%{2 => %{"machine" => "large"}})) ==
               [{"#/stages/0/sequence/2/loop/body/0", :shared_run_differs, :machine}]

      # `default` is the instance's default type, not the document's.
      assert shared_errors(shared(%{1 => %{"machine" => "default"}}, %{"machine" => "large"})) ==
               [{"#/stages/0/sequence/1", :shared_run_differs, :machine}]
    end

    test "compares each entry's access lowered by the level its harness declares" do
      levels = %{
        "plan-the-build" => :write_no_push,
        "write-acceptance-checks" => :write,
        "implement-changes" => :write,
        "review-changes" => :write
      }

      # plan-the-build runs with write-no-push access, as its harness sets: the others
      # write.
      {:error, [error]} = Processes.validate(shared(), levels)

      assert {error.path, error.detail} ==
               {"#/stages/0/sequence/1", {:access, "plan-the-build", "write-no-push", "write"}}

      assert ApiaryWeb.StagesLive.Words.refusal(error, shared()) ==
               "Move plan-the-build to a separate stage in Workspace settings › Workflows, or ask whoever keeps the harness to give it write access. plan-the-build runs with write-no-push access, because its harness sets write-no-push."

      # The entries' access lowers the others to write-no-push: no workflow pushes.
      no_push = %{"access" => "write-no-push"}

      assert Processes.validate(shared(%{1 => no_push, 2 => no_push, 3 => no_push}), levels) ==
               :ok

      # A workflow whose harness sets write runs with its entry's lower access.
      {:error, [error]} =
        Processes.validate(shared(%{3 => %{"access" => "write-no-push"}}), %{})

      assert error.detail == :access

      # read, write and write-no-push: the harness setting review-changes to write lets
      # the stage share one run, so the refusal advises write.
      {:error, [error]} =
        Processes.validate(shared(%{0 => %{"access" => "read"}}), %{
          "review-changes" => :write_no_push
        })

      assert {error.path, error.detail} ==
               {"#/stages/0/sequence/2/loop/body/1",
                {:access, "review-changes", "write-no-push", "write"}}

      # read, write-no-push and write, where plan-the-build reads by its harness: read
      # beside write-no-push fits until implement-changes writes, and no level of
      # plan-the-build lets the stage share one run, so the refusal advises no level.
      {:error, [error]} =
        Processes.validate(shared(%{1 => %{"access" => "write-no-push"}}), %{
          "plan-the-build" => :read
        })

      assert {error.path, error.detail} == {"#/stages/0/sequence/2/loop/body/0", :access}

      # A level of no entry's workflow changes nothing.
      assert Processes.validate(shared(), %{"explore-a-ticket" => :read}) == :ok
    end

    test "compares no other member of an entry, such as one the schema does not list" do
      assert Processes.validate(shared(%{1 => %{"image" => "base"}})) == :ok
    end

    test "gives one error for each of the two, and a sentence with the fix first" do
      differs = %{"access" => "write-no-push", "machine" => "large"}
      document = shared(%{3 => differs})

      assert shared_errors(document) == [
               {"#/stages/0/sequence/2/loop/body/1", :shared_run_differs, :access},
               {"#/stages/0/sequence/2/loop/body/1", :shared_run_differs, :machine}
             ]

      {:error, errors} = Processes.validate(document)

      assert Enum.map(errors, &ApiaryWeb.StagesLive.Words.refusal(&1, document)) == [
               "Give the workflows in Build one access level, or read beside one other level. They run one after the other on one machine.",
               "Give every workflow in Build the same machine type. The workflows of Build run one after the other on one machine."
             ]
    end

    test "accepts a stage without it whose entries differ" do
      differs = %{"access" => "read", "machine" => "large"}
      [stage] = shared(%{3 => differs})["stages"]

      assert Processes.validate(%{shared() | "stages" => [Map.delete(stage, "shared_run")]}) ==
               :ok

      assert Processes.validate(%{shared() | "stages" => [%{stage | "shared_run" => false}]}) ==
               :ok
    end
  end

  describe "diff/2" do
    test "lists every stage added before version 1, with its position" do
      assert [{:stage_added, @explore, %{name: "Explore", position: 0}} | _] =
               changes = Processes.diff(nil, default())

      assert length(changes) == 5
    end

    test "lists nothing for the same document" do
      assert Processes.diff(default(), default()) == []
    end

    test "lists a rename, an added stage and a removed stage" do
      added = %{
        "id" => "st_0123456789",
        "name" => "Review",
        "sequence" => [],
        "gate" => %{"kind" => "none"}
      }

      newer = rename(@shape, "Plan") |> without("st_m1mqbeywdg")
      newer = %{newer | "stages" => newer["stages"] ++ [added]}

      assert Processes.diff(default(), newer) == [
               {:stage_renamed, @shape, %{from: "Shape", to: "Plan"}},
               {:stage_added, "st_0123456789", %{name: "Review", position: 4}},
               {:stage_removed, "st_m1mqbeywdg", %{name: "Verify"}}
             ]
    end

    test "lists a move as the one stage that moved, not every stage it passed" do
      [explore, shape, build, verify, release] = default()["stages"]
      newer = %{default() | "stages" => [explore, shape, verify, release, build]}

      assert Processes.diff(default(), newer) ==
               [{:stage_moved, "st_6ns22c4pav", %{from: 2, to: 4}}]
    end

    test "lists a changed sequence, inputs, outputs, gate and machine" do
      sequence = [%{"workflow" => "write-specs"}]

      newer =
        default()
        |> Map.put("machine", "large")
        |> put_sequence(@shape, sequence)
        |> edit(fn
          %{"id" => @shape} = stage ->
            %{
              stage
              | "inputs" => [%{"type" => "proposal", "required" => true}],
                "outputs" => [%{"type" => "walkthrough", "required" => false}],
                "gate" => %{"kind" => "none"}
            }

          stage ->
            stage
        end)

      assert [
               {:machine_changed, nil, %{from: "default", to: "large"}},
               {:sequence_changed, @shape, %{from: [], to: ^sequence}},
               {:inputs_changed, @shape, _},
               {:outputs_changed, @shape, _},
               {:gate_changed, @shape, %{to: %{"kind" => "none"}}}
             ] = Processes.diff(default(), newer)
    end

    test "lists a changed description, added and removed, with the text before and after" do
      described =
        edit(&if(&1["id"] == @shape, do: Map.put(&1, "description", "Plan it."), else: &1))

      assert Processes.diff(default(), described) ==
               [{:description_changed, @shape, %{from: nil, to: "Plan it."}}]

      changed =
        edit(described, &if(&1["id"] == @shape, do: %{&1 | "description" => "Plan."}, else: &1))

      assert Processes.diff(described, changed) ==
               [{:description_changed, @shape, %{from: "Plan it.", to: "Plan."}}]

      assert Processes.diff(described, default()) ==
               [{:description_changed, @shape, %{from: "Plan it.", to: nil}}]
    end
  end

  describe "a workflow entry's name" do
    test "is saved at 1 to 60 characters, and refused at 61 or at none, in an entry or a loop" do
      with_name = &put_sequence(default(), @shape, [%{"workflow" => "write-specs", "name" => &1}])

      assert :ok = Processes.validate(with_name.(String.duplicate("n", 60)))

      for name <- [String.duplicate("n", 61), "", "   "] do
        assert {"#/stages/1/sequence/0", :schema} in errors(with_name.(name))
      end

      body = [%{"workflow" => "fix", "name" => String.duplicate("n", 61)}]
      looped = put_sequence(default(), @shape, [%{"loop" => %{"rounds" => 2, "body" => body}}])
      assert {"#/stages/1/sequence/0", :schema} in errors(looped)
    end

    test "has a refusal that says what to write, for a long name and for one of only spaces" do
      line = "Give a workflow in Shape a name of 1 to 60 characters, or remove its name."

      for name <- [String.duplicate("n", 61), "   "] do
        document =
          put_sequence(default(), @shape, [%{"workflow" => "write-specs", "name" => name}])

        assert {:error, found} = Processes.validate(document)
        assert line in Enum.map(found, &ApiaryWeb.StagesLive.Words.refusal(&1, document))
      end
    end
  end

  describe "diff/2 of processes" do
    test "has a change of a process's access, added and removed" do
      process = %{"id" => "pr_7whv0xsbsg", "name" => "Fix", "stages" => []}
      file = &%{"schema" => "qory.process/v2", "processes" => [&1]}
      {open, read} = {file.(process), file.(Map.put(process, "access", "read"))}
      changed = [{:process_start_changed, nil, %{id: "pr_7whv0xsbsg", name: "Fix"}}]

      assert Processes.diff(open, read) == changed
      assert Processes.diff(read, open) == changed
      assert Processes.diff(read, read) == []
    end
  end

  describe "diff/2 of tracks and conditions" do
    @fast %{"track" => "fast-track"}
    @tracks [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast"}
    ]

    test "lists a change of the tracks once, and none for the first version or none against []" do
      tracked = Map.put(default(), "tracks", @tracks)
      renamed = Map.put(default(), "tracks", [%{"id" => "standard", "name" => "Normal"}])

      assert Processes.diff(default(), tracked) ==
               [{:tracks_changed, nil, %{from: nil, to: @tracks}}]

      assert Processes.diff(tracked, renamed) ==
               [
                 {:tracks_changed, nil,
                  %{from: @tracks, to: [%{"id" => "standard", "name" => "Normal"}]}}
               ]

      assert Processes.diff(tracked, tracked) == []
      assert Processes.diff(default(), Map.put(default(), "tracks", [])) == []
      assert [{:stage_added, _id, _detail} | _rest] = Processes.diff(nil, tracked)
      refute Enum.any?(Processes.diff(nil, tracked), &match?({:tracks_changed, _, _}, &1))
    end

    test "lists a condition of the stage, and one of an input, a loop or an entry as that change" do
      conditioned =
        edit(fn
          %{"id" => @shape} = stage ->
            Map.put(stage, "unless", @fast)

          %{"id" => "st_6ns22c4pav"} = stage ->
            stage
            |> Map.put("inputs", [%{"type" => "proposal", "required" => true, "when" => @fast}])
            |> Map.put("sequence", [
              %{"workflow" => "write-specs", "unless" => @fast},
              %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix"}]}, "when" => @fast}
            ])

          stage ->
            stage
        end)

      # The conditions inside the stage's inputs and sequence are in those changes only.
      assert [
               {:condition_changed, @shape, %{from: %{}, to: %{"unless" => @fast}}},
               {:sequence_changed, "st_6ns22c4pav", _},
               {:inputs_changed, "st_6ns22c4pav", _}
             ] = Processes.diff(default(), conditioned)

      moved =
        edit(conditioned, fn
          %{"id" => "st_6ns22c4pav"} = stage ->
            %{stage | "sequence" => [%{"workflow" => "write-specs", "when" => @fast}]}

          stage ->
            stage
        end)

      assert [{:sequence_changed, "st_6ns22c4pav", _}] = Processes.diff(conditioned, moved)

      swapped =
        edit(conditioned, fn
          %{"id" => @shape} = stage ->
            stage |> Map.delete("unless") |> Map.put("when", @fast)

          stage ->
            stage
        end)

      assert [{:condition_changed, @shape, %{from: %{"unless" => @fast}, to: %{"when" => @fast}}}] =
               Processes.diff(conditioned, swapped)

      assert {:condition_changed, @shape, %{from: %{"when" => @fast}, to: %{}}} =
               hd(Processes.diff(swapped, default()))
    end

    test "lists a change of only the gate's tracks as a changed gate" do
      offering = fn tracks ->
        edit(fn
          %{"id" => "st_r79kph11eg", "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", tracks)}

          stage ->
            stage
        end)
      end

      assert [{:gate_changed, "st_r79kph11eg", %{to: %{"tracks" => ["fast-track"]}}}] =
               Processes.diff(default(), offering.(["fast-track"]))

      assert [{:gate_changed, "st_r79kph11eg", _}] =
               Processes.diff(offering.(["fast-track"]), offering.(["standard", "fast-track"]))
    end

    test "lists no condition for a change that touches none" do
      renamed = rename(@shape, "Plan")

      assert Processes.diff(default(), renamed) == [
               {:stage_renamed, @shape, %{from: "Shape", to: "Plan"}}
             ]
    end
  end

  describe "placement_check/3" do
    @types ~w(proposal walkthrough change acceptance-criteria)

    test "lists nothing for the default process, with explore-a-ticket declared" do
      assert Processes.placement_check(default(), ["explore-a-ticket"], @types) == []
    end

    test "lists a workflow the harness does not declare, once per stage" do
      document =
        put_sequence(default(), @shape, [
          %{"workflow" => "write-specs"},
          %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "write-specs"}]}}
        ])

      assert Processes.placement_check(document, ["explore-a-ticket"], @types) ==
               [{:missing_workflow, @shape, "write-specs"}]

      assert Processes.placement_check(document, [], @types) == [
               {:missing_workflow, @explore, "explore-a-ticket"},
               {:missing_workflow, @shape, "write-specs"}
             ]
    end

    test "lists a type the workspace does not have, and an input no earlier stage outputs" do
      document =
        edit(fn
          %{"id" => @shape} = stage ->
            %{
              stage
              | "inputs" => [
                  %{"type" => "proposal", "required" => true},
                  %{"type" => "acceptance-criteria", "required" => false}
                ],
                "outputs" => [%{"type" => "spec-sheet", "required" => true}]
            }

          stage ->
            stage
        end)

      assert Processes.placement_check(document, ["explore-a-ticket"], @types) == [
               {:missing_type, @shape, "spec-sheet"},
               {:input_not_output, @shape, "acceptance-criteria"}
             ]
    end

    test "lists no finding for a required output of a stage whose workflow is declared" do
      document =
        default()
        |> put_sequence(@shape, [%{"workflow" => "write-specs"}])
        |> edit(fn
          %{"id" => @shape} = stage ->
            %{stage | "outputs" => [%{"type" => "walkthrough", "required" => true}]}

          stage ->
            stage
        end)

      declared = [%{name: "explore-a-ticket"}, %{name: "write-specs"}]

      assert Processes.placement_check(document, declared, @types) == []
    end
  end

  describe "the first version" do
    test "a new organisation's workspace has version 1, its type's default, with no author" do
      %{scope: scope} = sign_up_fixture()

      assert [version] = Processes.list_versions(scope.workspace)

      assert %Version{number: 1, status: :current, author_id: nil, based_on_id: nil} = version
      assert version.document == default()

      assert %{"source" => "qory", "type" => "qory.software", "version" => 1} =
               version.template

      assert version.public_id =~ ~r/\Apv_[0-9a-hjkmnp-tv-z]{16}\z/
      assert Processes.current(scope.workspace).id == version.id
    end

    test "a workspace made of a kind has version 1 too" do
      attrs = %{email: Apiary.AccountsFixtures.unique_user_email(), organisation_name: "Acme"}

      {:ok, %{user: user}} =
        Organisations.sign_up_user(attrs, nil, open: true, workspace: false)

      scope = Organisations.load_scope(Apiary.Accounts.Scope.for_user(user))

      assert {:ok, workspace} =
               Organisations.create_workspace_of_kind(scope, Apiary.Lingo.Domain.Software, :first)

      assert [%Version{number: 1, status: :current, author_id: nil}] =
               Processes.list_versions(workspace)
    end

    test "a workspace with no version gets version 1 when it is first read" do
      %{scope: scope} = sign_up_fixture()
      workspace = workspace_fixture(scope.organisation)
      assert Processes.list_versions(workspace) == []

      version = Processes.current(workspace)
      assert %Version{number: 1, status: :current, author_id: nil} = version
      assert Processes.current(workspace).id == version.id
      assert Processes.list_versions(workspace) == [version]
    end

    test "get_version!/1 finds a version by its id and by its public id" do
      %{scope: scope} = sign_up_fixture()
      version = Processes.current(scope.workspace)

      assert Processes.get_version!(version.id).id == version.id
      assert Processes.get_version!(version.public_id).id == version.id
      assert_raise Ecto.NoResultsError, fn -> Processes.get_version!(Ecto.UUID.generate()) end
    end

    test "version_for/1 is the trial of the work item's newest run, else the workspace's current version" do
      %{scope: scope} = sign_up_fixture()
      work_item = work_item_fixture(scope)
      current = Processes.current(scope.workspace)

      assert Processes.version_for(work_item).id == current.id

      trial = version!(current, 2, :trial)
      run!(work_item, 1, trial)
      assert Processes.version_for(work_item).id == trial.id

      run!(work_item, 2, version!(current, 3, :past))
      assert Processes.version_for(work_item).id == current.id
    end
  end

  describe "the workflows a workspace declares" do
    test "are explore-a-ticket and the workflow saved on the Harness page, with its access" do
      %{scope: scope} = sign_up_fixture()
      assert Processes.declared_workflows(scope.workspace) == ["explore-a-ticket"]

      {:ok, _row} =
        Stacks.put_stack(
          scope,
          {:workspace, scope.workspace, "implement"},
          "extends: {git: https://code.example.com/team/stacks, ref: main}\n",
          access: :write
        )

      assert Processes.declared_workflows(scope.workspace) == ["explore-a-ticket", "implement"]

      assert Processes.workflow_declaration(scope.workspace, "implement") ==
               %{name: "implement", access: :write, reads: nil}

      assert Processes.workflow_declaration(scope.workspace, "explore-a-ticket") ==
               %{name: "explore-a-ticket", access: nil, reads: nil}

      assert Processes.workflow_declaration(scope.workspace, "capture-demo") == nil
    end

    test "add the names of the last read of the workspace's harness source, which replaces the one before" do
      %{scope: scope} = sign_up_fixture()
      other = workspace_fixture(scope.organisation, "Other site")
      assert Processes.declared_snapshot(scope.workspace) == nil

      assert Processes.record_declared(scope.workspace, ["review", "implement", "review"]) == :ok

      assert %{names: ["implement", "review"], read_at: %DateTime{} = first_read} =
               Processes.declared_snapshot(scope.workspace)

      assert Processes.declared_workflows(scope.workspace) ==
               ["explore-a-ticket", "implement", "review"]

      assert Processes.workflow_declaration(scope.workspace, "review") ==
               %{name: "review", access: nil, reads: nil}

      # `workspace_fixture/2` records no stack, so `other` composes `core`, which lists none.
      assert Processes.declared_snapshot(other) == nil
      assert Processes.declared_workflows(other) == []

      :ok = Processes.record_declared(scope.workspace, ["capture-demo"])

      assert %{names: ["capture-demo"], read_at: read_at} =
               Processes.declared_snapshot(scope.workspace)

      assert DateTime.compare(read_at, first_read) in [:gt, :eq]
      assert Processes.declared_workflows(scope.workspace) == ["capture-demo", "explore-a-ticket"]
      assert Processes.workflow_declaration(scope.workspace, "review") == nil
    end

    test "keep the access level each workflow declares, which a list of names gives as read" do
      %{scope: scope} = sign_up_fixture()
      repository_harness!(scope, scope.workspace.id)

      levels = %{"capture-demos" => :write_no_push, "implement" => :write, "review" => :read}
      assert Processes.record_declared(scope.workspace, levels) == :ok

      assert %{names: ["capture-demos", "implement", "review"], access: ^levels} =
               Processes.declared_snapshot(scope.workspace)

      assert Processes.declared_access(scope.workspace) == levels

      :ok = Processes.record_declared(scope.workspace, ["review", "plan"])

      assert %{names: ["plan", "review"], access: %{"plan" => :read, "review" => :read}} =
               Processes.declared_snapshot(scope.workspace)
    end

    test "keep the name each workflow gives, and none for a workflow that gives none" do
      %{scope: scope} = sign_up_fixture()
      repository_harness!(scope, scope.workspace.id)

      declared = %{
        "implement" => %{access: :write, name: "Implement plan"},
        "review" => %{access: :read, name: nil}
      }

      assert Processes.record_declared(scope.workspace, declared) == :ok

      assert %{
               names: ["implement", "review"],
               access: %{"implement" => :write, "review" => :read},
               workflow_names: %{"implement" => "Implement plan"}
             } = Processes.declared_snapshot(scope.workspace)

      assert Apiary.Stages.workflow_names(scope.workspace) == %{"implement" => "Implement plan"}

      # A read that no longer lists a workflow drops its name.
      :ok = Processes.record_declared(scope.workspace, ["review"])
      assert Apiary.Stages.workflow_names(scope.workspace) == %{}
    end

    test "a snapshot kept before the levels were has no level for its names" do
      %{scope: scope} = sign_up_fixture()
      repository_harness!(scope, scope.workspace.id)
      :ok = Processes.record_declared(scope.workspace, %{"implement" => :write})

      {1, _rows} =
        Repo.update_all(
          from(w in "workspaces", where: w.id == type(^scope.workspace.id, :binary_id)),
          set: [declared_access: nil]
        )

      assert %{names: ["implement"], access: access} =
               Processes.declared_snapshot(scope.workspace)

      assert access == %{}
      assert Processes.declared_workflows(scope.workspace) == ["implement"]
      assert Processes.declared_access(scope.workspace) == %{}
    end

    test "on the Qory harness have the levels of the stack's files, over the snapshot's" do
      %{scope: scope} = sign_up_fixture()
      :ok = Processes.record_declared(scope.workspace, %{"explore-a-ticket" => :write})

      assert Processes.declared_access(scope.workspace) == %{"explore-a-ticket" => :read}

      assert Sources.chosen_declared(scope, scope.workspace) ==
               {:ok, %{"explore-a-ticket" => %{access: :read, name: "Analyze request"}}}
    end

    test "on the Qory harness have the names of the stack's files, over the snapshot's" do
      %{scope: scope} = sign_up_fixture()

      :ok =
        Processes.record_declared(scope.workspace, %{
          "explore-a-ticket" => %{access: :read, name: "Old name"},
          "gone" => %{access: :read, name: "Gone"}
        })

      names = Apiary.Stages.workflow_names(scope.workspace)
      assert names == %{"explore-a-ticket" => "Analyze request", "gone" => "Gone"}
      assert Apiary.Stages.workflow_name(names, "explore-a-ticket") == "Analyze request"
      # A workflow the harness no longer lists keeps its id.
      assert Apiary.Stages.workflow_name(names, "unlisted") == "unlisted"
    end

    test "on the Qory harness come from the stack the workspace recorded, not the definition's" do
      %{scope: scope} = sign_up_fixture()

      assert Qory.default_stack() == "core"
      assert Qory.workflows(Qory.current(), "core") == []

      assert Processes.qory_workflows(Qory.current(), "software-factory") ==
               Qory.workflows(Qory.current(), "software")

      assert Processes.declared_workflows(scope.workspace) ==
               Processes.qory_workflows(Qory.current(), "software-factory")

      assert {:ok, ["explore-a-ticket"]} = Sources.chosen_workflows(scope, scope.workspace)
    end

    test "qory_workflows/1 is the workspace's stack: a nil stack composes core, which lists none" do
      %{scope: scope} = sign_up_fixture()
      workspace = no_stack!(scope.workspace)

      assert %{choice: :qory, stack: "core", saved: false} = chosen = Sources.chosen(workspace)
      assert Processes.qory_workflows(chosen) == []
      assert Processes.qory_workflows(Qory.current(), "software-factory") == ["explore-a-ticket"]
      assert Processes.declared_workflows(workspace) == []
      assert Processes.workflow_declaration(workspace, "explore-a-ticket") == nil
      assert Sources.chosen_workflows(scope, workspace) == {:ok, []}
    end

    @tag needs: :factory
    test "qory_workflows/1 is the stack of a harness the organisation shares, which its runs compose" do
      %{scope: scope} = sign_up_fixture()

      # Shared from a workspace on `software`: a workspace of the stack `core` runs on it.
      assert {:ok, _row} = Sources.choose(scope, :qory, shared: true)
      workspace = no_stack!(scope.workspace)

      assert %{choice: :qory, stack: "software", shared: true} = Sources.chosen(workspace)
      assert Processes.declared_workflows(workspace) == ["explore-a-ticket"]
      assert Sources.chosen_workflows(scope, workspace) == {:ok, ["explore-a-ticket"]}
    end

    test "qory_workflows/1 is empty for a stack the copy does not have" do
      assert Processes.qory_workflows(%{choice: :qory, stack: "web"}) == []
      assert Processes.qory_workflows(%{choice: :qory, stack: nil}) == []
    end

    test "on a harness repository are its snapshot, without the Qory harness's names" do
      %{scope: scope} = sign_up_fixture()
      repository_harness!(scope, scope.workspace.id)

      assert Processes.declared_workflows(scope.workspace) == []
      assert Processes.workflow_declaration(scope.workspace, "explore-a-ticket") == nil

      :ok = Processes.record_declared(scope.workspace, ["review"])

      assert Processes.declared_workflows(scope.workspace) == ["review"]
      assert Processes.workflow_declaration(scope.workspace, "explore-a-ticket") == nil

      :ok = Processes.record_declared(scope.workspace, ["explore-a-ticket", "review"])

      assert Processes.declared_workflows(scope.workspace) == ["explore-a-ticket", "review"]
    end

    test "on a harness repository the organisation shares are its snapshot too" do
      %{scope: scope} = sign_up_fixture()
      repository_harness!(scope, nil)

      assert Processes.declared_workflows(scope.workspace) == []
    end

    test "on the Qory harness chosen by a row are the names of the row's stack, which its runs compose" do
      %{scope: scope} = sign_up_fixture()

      row =
        Repo.insert!(%Stack{
          organisation_id: scope.workspace.organisation_id,
          workspace_id: scope.workspace.id,
          choice: :qory,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: https://github.com/qoryai/harness\n  stack: software\n"
        })

      assert Sources.chosen(scope.workspace).saved
      assert Processes.declared_workflows(scope.workspace) == ["explore-a-ticket"]

      row
      |> Ecto.Changeset.change(
        harness: "extends:\n  git: https://github.com/qoryai/harness\n  stack: core\n"
      )
      |> Repo.update!()

      assert Processes.declared_workflows(scope.workspace) == []
    end
  end

  describe "a change, with the feature on" do
    @describetag needs: :workflow_model

    setup do
      %{scope: scope} = sign_up_fixture()
      %{scope: scope, first: Processes.current(scope.workspace)}
    end

    test "a save of a v2 document keeps every process in rank order, with its id", %{
      scope: scope
    } do
      stages = Processes.current(scope.workspace).document["stages"]

      document = %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{
            "id" => "pr_0000000002",
            "name" => "Fix",
            "start" => %{"member" => true},
            "stages" => [%{"name" => "Fix", "sequence" => [], "gate" => %{"kind" => "none"}}]
          },
          %{
            "id" => "pr_0000000001",
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => stages
          }
        ]
      }

      assert {:ok, version} = Processes.save(scope, scope.workspace, document)
      assert [fix, deliver] = version.document["processes"]
      assert fix["id"] == "pr_0000000002"
      assert [%{"id" => "st_" <> _}] = fix["stages"]
      assert deliver["id"] == "pr_0000000001"

      # A process with no id is refused: the harness and the canvas write each id.
      no_id = update_in(document, ["processes", Access.at(0)], &Map.delete(&1, "id"))
      assert {:error, [_ | _]} = Processes.save(scope, scope.workspace, no_id)
    end

    test "a save is the new current version, and the one before is past", %{
      scope: scope,
      first: first
    } do
      assert {:ok, version} = Processes.save(scope, scope.workspace, rename(@shape, "Plan"))

      assert %Version{number: 2, status: :current, based_on_id: based_on, template: nil} = version
      assert based_on == first.id
      assert version.author_id == scope.user.id
      assert Repo.reload!(first).status == :past
      assert Processes.current(scope.workspace).id == version.id
      assert Enum.map(Processes.list_versions(scope.workspace), & &1.number) == [2, 1]

      assert [entry] = entries(scope.organisation.id)
      assert {entry.subject_kind, entry.subject_id} == {"workspace", scope.workspace.id}

      assert entry.details == %{
               "change" => "save",
               "version_id" => version.public_id,
               "number" => 2,
               "based_on" => 1
             }
    end

    test "a save of a stage with shared_run whose loop writes in implement-changes and reads in review-changes succeeds",
         %{scope: scope} do
      document =
        shared_save(%{"workflow" => "plan-the-build"}, [
          %{"workflow" => "implement-changes"},
          %{"workflow" => "review-changes", "access" => "read"}
        ])

      assert {:ok, %{number: 2}} = Processes.save(scope, scope.workspace, document)
    end

    test "a save of a stage with shared_run that mixes write-no-push with write fails",
         %{scope: scope} do
      # An entry with no `access` writes.
      for {first, second} <- [
            {%{}, %{"access" => "write-no-push"}},
            {%{"access" => "write-no-push"}, %{}}
          ] do
        document =
          shared_save(Map.put(first, "workflow", "plan-the-build"), [
            Map.put(second, "workflow", "implement-changes"),
            Map.put(second, "workflow", "review-changes")
          ])

        assert {:error, [%{error: :shared_run_differs, detail: :access} = error]} =
                 Processes.save(scope, scope.workspace, document)

        assert error.path == "#/stages/2/sequence/1/loop/body/0"
      end

      assert Enum.map(Processes.list_versions(scope.workspace), & &1.number) == [1]
    end

    test "a save of a stage with shared_run whose harness levels differ fails", %{scope: scope} do
      repository_harness!(scope, scope.workspace.id)

      :ok =
        Processes.record_declared(scope.workspace, %{
          "plan-the-build" => :write,
          "write-acceptance-checks" => :write_no_push
        })

      shared = fn second ->
        edit(fn
          %{"id" => @shape} = stage ->
            Map.merge(stage, %{
              "shared_run" => true,
              "sequence" => [%{"workflow" => "plan-the-build"}, second]
            })

          stage ->
            stage
        end)
      end

      assert {:error,
              [
                %{
                  error: :shared_run_differs,
                  detail: {:access, "write-acceptance-checks", "write-no-push", "write"}
                }
              ]} =
               Processes.save(
                 scope,
                 scope.workspace,
                 shared.(%{"workflow" => "write-acceptance-checks"})
               )

      assert Enum.map(Processes.list_versions(scope.workspace), & &1.number) == [1]

      # The first entry's access lowers it to the second's level: neither pushes.
      document =
        edit(shared.(%{"workflow" => "write-acceptance-checks"}), fn
          %{"id" => @shape, "sequence" => [first, second]} = stage ->
            %{stage | "sequence" => [Map.put(first, "access", "write-no-push"), second]}

          stage ->
            stage
        end)

      assert {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    test "a save keeps the fields the schema does not list, and gives a new stage its id", %{
      scope: scope
    } do
      new = %{"name" => "Review", "sequence" => [], "gate" => %{"kind" => "none"}}
      document = Map.put(default(), "layout", %{"zoom" => 2})
      document = %{document | "stages" => document["stages"] ++ [new]}

      assert {:ok, version} = Processes.save(scope, scope.workspace, document)
      assert version.document["layout"] == %{"zoom" => 2}
      assert [_, _, _, _, _, %{"id" => id, "name" => "Review"}] = version.document["stages"]
      assert id =~ ~r/\Ast_[0-9a-hjkmnp-tv-z]{10}\z/
    end

    test "a save keeps a stage's description, and the next save without it removes it", %{
      scope: scope
    } do
      text = "Turn the ticket into a plan.\nA member approves the plan."
      described = edit(&if(&1["id"] == @shape, do: Map.put(&1, "description", text), else: &1))

      assert {:ok, version} = Processes.save(scope, scope.workspace, described)
      assert Processes.stage(Processes.get_version!(version.id), @shape)["description"] == text

      assert {:ok, next} = Processes.save(scope, scope.workspace, default(), based_on: version)
      refute Map.has_key?(Processes.stage(Processes.get_version!(next.id), @shape), "description")

      assert {:error, errors} =
               Processes.save(
                 scope,
                 scope.workspace,
                 edit(
                   &if(&1["id"] == @shape,
                     do: Map.put(&1, "description", String.duplicate("a", 501)),
                     else: &1
                   )
                 )
               )

      assert %{path: "#/stages/1/description", error: :schema, detail: :maxLength} in errors
    end

    test "a save keeps a machine type key the instance does not have, in every place", %{
      scope: scope
    } do
      document =
        default()
        |> Map.put("machine", "huge")
        |> put_sequence(@shape, [
          %{"workflow" => "write-specs", "machine" => "large"},
          %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "review", "machine" => "gpu"}]}}
        ])

      assert {:ok, version} = Processes.save(scope, scope.workspace, document)
      assert version.document["machine"] == "huge"
      assert Processes.current(scope.workspace).document == version.document

      # `default` and an entry with no machine type need no type of that name.
      assert {:ok, _} =
               Processes.save(scope, scope.workspace, Map.put(default(), "machine", "default"),
                 based_on: version
               )
    end

    test "the schema refuses a machine type that no type may be named" do
      for name <- ["Large", "1large", "large_x", "", String.duplicate("a", 65)] do
        assert {"#/machine", :schema} in errors(Map.put(default(), "machine", name)), name
      end

      assert Processes.validate(Map.put(default(), "machine", String.duplicate("a", 64))) == :ok
    end

    test "a save keeps a workflow the harness does not declare", %{scope: scope} do
      document = put_sequence(default(), @shape, [%{"workflow" => "write-specs"}])
      assert {:ok, version} = Processes.save(scope, scope.workspace, document)

      assert Processes.placement_check(version, Processes.declared_workflows(scope.workspace), [
               "proposal"
             ]) ==
               [{:missing_workflow, @shape, "write-specs"}]
    end

    test "a save refuses an invalid document and an unchanged one, and leaves no version", %{
      scope: scope
    } do
      assert {:error, [%{error: :schema} | _]} =
               Processes.save(scope, scope.workspace, %{default() | "stages" => []})

      assert {:error, [%{error: :unchanged}]} = Processes.save(scope, scope.workspace, default())
      assert length(Processes.list_versions(scope.workspace)) == 1
      assert entries(scope.organisation.id) == []
    end

    test "a member may not save, nor anyone of another organisation", %{scope: scope} do
      %{scope: member} = member_fixture(scope, :member)

      assert Processes.save(member, member.workspace, rename(@shape, "Plan")) ==
               {:error, :forbidden}

      %{scope: other} = sign_up_fixture()

      assert Processes.save(other, scope.workspace, rename(@shape, "Plan")) ==
               {:error, :not_found}

      assert length(Processes.list_versions(scope.workspace)) == 1
    end

    test "a workspace has at most one current version", %{scope: scope, first: first} do
      for name <- ~w(Plan Design Specify) do
        {:ok, _} = Processes.save(scope, scope.workspace, rename(@shape, name))
      end

      {:ok, _trial} = Processes.save(scope, scope.workspace, rename(@shape, "Try"), trial: true)

      statuses = Enum.map(Processes.list_versions(scope.workspace), & &1.status)
      assert Enum.count(statuses, &(&1 == :current)) == 1

      assert_raise Ecto.ConstraintError, fn ->
        version!(first, 9, :current)
      end
    end

    test "a trial lives beside the current version until it is made current", %{
      scope: scope,
      first: first
    } do
      work_item = work_item_fixture(scope)
      other = work_item_fixture(scope)

      assert {:ok, trial} =
               Processes.save(scope, scope.workspace, rename(@shape, "Plan"), trial: true)

      assert trial.status == :trial
      assert Processes.current(scope.workspace).id == first.id

      run!(work_item, 1, trial)
      assert Processes.version_for(work_item).id == trial.id
      assert Processes.version_for(other).id == first.id

      assert {:ok, current} = Processes.make_current(scope, trial)
      assert current.status == :current
      assert Repo.reload!(first).status == :past
      assert Processes.version_for(work_item).id == trial.id
      assert Processes.version_for(other).id == trial.id
      assert Processes.make_current(scope, current) == {:error, :not_trial}

      assert Enum.map(entries(scope.organisation.id), & &1.details["change"]) ==
               ["save_trial", "make_current"]

      assert List.last(entries(scope.organisation.id)).details["replaced"] == 1
    end

    test "a work item of a dropped trial is in the current version", %{
      scope: scope,
      first: first
    } do
      work_item = work_item_fixture(scope)
      {:ok, trial} = Processes.save(scope, scope.workspace, rename(@shape, "Plan"), trial: true)
      run!(work_item, 1, trial)
      assert Processes.version_for(work_item).id == trial.id

      assert {:ok, dropped} = Processes.drop_trial(scope, trial)
      assert dropped.status == :dropped
      assert Processes.version_for(work_item).id == first.id
      assert Processes.drop_trial(scope, dropped) == {:error, :not_trial}

      assert %{"change" => "drop_trial"} =
               List.last(entries(scope.organisation.id)).details
    end

    test "a work item in a stage that only a dropped trial has waits to be moved", %{
      scope: scope
    } do
      review = %{
        "id" => "st_0123456789",
        "name" => "Review",
        "sequence" => [],
        "gate" => %{"kind" => "none"}
      }

      document = %{default() | "stages" => default()["stages"] ++ [review]}
      {:ok, trial} = Processes.save(scope, scope.workspace, document, trial: true)

      work_item =
        Repo.update!(
          Ecto.Changeset.change(work_item_fixture(scope),
            stage_id: "st_0123456789",
            stage_state: :at_gate
          )
        )

      Apiary.StagesFixtures.place_row!(work_item)

      run!(work_item, 1, trial)
      assert %{state: :at_gate, removed: false} = Stages.status(work_item)

      assert {:ok, _dropped} = Processes.drop_trial(scope, trial)
      assert Apiary.Stages.at_row(Repo.reload!(work_item)).stage_id == "st_0123456789"

      assert %{state: :waiting_inputs, removed: true, stage: %{name: "Review"}} =
               Stages.status(work_item)
    end

    test "a save moves the work item's run that waits for a claim, and no claimed run", %{
      scope: scope,
      first: first
    } do
      work_item =
        Repo.update!(
          Ecto.Changeset.change(work_item_fixture(scope),
            stage_id: @explore,
            stage_state: :running,
            stage_round: 1,
            stage_entry: 0,
            stage_workflow: "explore-a-ticket"
          )
        )

      Apiary.StagesFixtures.place_row!(work_item)
      claimed = run!(work_item, 1, first)
      waiting = run!(work_item, 2, first)

      Repo.update_all(from(r in DispatchRun, where: r.id in ^[claimed.id, waiting.id]),
        set: [stage_id: @explore, stage_entry: 0, round: 1, workflow: "explore-a-ticket"]
      )

      Repo.update_all(from(r in DispatchRun, where: r.id == ^claimed.id), set: [state: :claimed])

      {:ok, version} = Processes.save(scope, scope.workspace, rename(@shape, "Plan"))

      assert %DispatchRun{state: :waiting} = moved = Repo.reload!(waiting)
      assert moved.process_version_id == version.id
      assert Repo.reload!(claimed).process_version_id == first.id
    end

    test "a work item taken in again in another workspace leaves its place, and the first workspace's purge succeeds",
         %{scope: scope, first: first} do
      connection = ticket_connection_fixture(scope)
      ticket = backlog_ticket_fixture(scope, connection: connection)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)

      work_item
      |> Ecto.Changeset.change(
        stage_id: @explore,
        stage_state: :running,
        stage_round: 1,
        stage_entry: 0,
        loop_entry: 0
      )
      |> Repo.update!()
      |> Apiary.StagesFixtures.place_row!()

      {:ok, _undone} = WorkItems.undo(scope, Apiary.Stages.at_row(Repo.reload!(work_item)))
      elsewhere = workspace_scope(scope.user, workspace_fixture(scope.organisation, "Other site"))
      ticket |> Ecto.Changeset.change(disconnected_at: DateTime.utc_now()) |> Repo.update!()

      record =
        backlog_ticket_fixture(elsewhere,
          connection: connection,
          external_ref: ticket.external_ref
        )

      assert {:ok, again} = WorkItems.take_in_again(elsewhere, record.public_id)
      assert again.workspace_id == elsewhere.workspace.id

      assert {again.stage_id, again.stage_state, again.stage_round, again.stage_entry,
              again.loop_entry, again.stage_workflow} == {nil, nil, nil, nil, nil, nil}

      assert Processes.version_for(again).workspace_id == elsewhere.workspace.id

      # A run in the other workspace that still links to the first workspace's version
      # loses the link at the purge.
      [run] =
        Repo.all(from r in DispatchRun, where: r.work_item_id == ^again.id and r.take_in == 2)

      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [process_version_id: first.id, stage_id: @explore]
      )

      workspace = scope.workspace
      {:ok, _marked} = Deletion.delete_workspace(scope, workspace.id, workspace.slug)

      Repo.update_all(from(w in Workspace, where: w.id == ^workspace.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      assert {:ok, :purged} =
               Deletion.purge_workspace(
                 Scope.for_instance(scope.organisation, Repo.get!(Workspace, workspace.id))
               )

      assert Repo.get(Version, first.id) == nil
      assert %DispatchRun{process_version_id: nil, stage_id: @explore} = Repo.reload!(run)
      assert %WorkItem{workspace_id: moved_to} = Repo.reload!(again)
      assert moved_to == elsewhere.workspace.id
    end

    test "a member may not make a trial current, nor drop it", %{scope: scope} do
      {:ok, trial} = Processes.save(scope, scope.workspace, rename(@shape, "Plan"), trial: true)
      %{scope: member} = member_fixture(scope, :member)

      assert Processes.make_current(member, trial) == {:error, :forbidden}
      assert Processes.drop_trial(member, trial) == {:error, :forbidden}
      assert Repo.reload!(trial).status == :trial
    end
  end

  describe "the schema of type settings" do
    @describetag needs: :workflow_model

    # A schema under which `{"full_suite": true}` is valid and `{"full_suite": false}` is not.
    @true_only %{"type" => "object", "properties" => %{"full_suite" => %{"const" => true}}}
    @boolean %{"type" => "object", "properties" => %{"full_suite" => %{"type" => "boolean"}}}
    @refused [
      %{
        path: "#",
        error: :type_settings_schema,
        detail: {%{"full_suite" => false}, "value should be true"}
      }
    ]

    setup do
      %{scope: scope} = sign_up_fixture()
      %{scope: scope}
    end

    # The versions of the scope's workspace made from a harness repository whose process
    # registers `schema`, nil for none, as its record keeps it.
    defp repository_record!(scope, schema) do
      record =
        Processes.with_type_settings(
          %{"source" => "repository", "commit" => String.duplicate("a", 40)},
          %{type_settings: schema}
        )

      {_count, _rows} =
        Repo.update_all(
          from(v in Version, where: v.workspace_id == ^scope.workspace.id),
          set: [template: record]
        )

      record
    end

    test "check_type_settings/2 checks each value of the domain's runs, and passes no schema" do
      assert Processes.check_type_settings(Apiary.Lingo.Domain.Software, @true_only) ==
               {:error, @refused}

      assert Processes.check_type_settings(Apiary.Lingo.Domain.Software, @boolean) == :ok
      assert Processes.check_type_settings(Apiary.Lingo.Domain.Software, nil) == :ok
      assert Processes.check_type_settings(Apiary.Lingo.Domain.Example, @true_only) == :ok

      assert Processes.check_type_settings(Apiary.Lingo.Domain.Software, %{"$ref" => "#/none"}) ==
               {:error,
                [
                  %{
                    path: "#",
                    error: :type_settings_schema,
                    detail: {%{"full_suite" => true}, "the JSON Schema cannot be read"}
                  }
                ]}
    end

    test "schema_words/1 is the failing place's message, or the artifact check's words" do
      assert Processes.schema_words({:schema, %{path: "#", error: "value should be true"}}) ==
               "value should be true"

      assert Processes.schema_words(:limits) ==
               "the document has more values, or longer ones, than allowed"

      assert Processes.schema_words(:budget) ==
               "the check of the document took more time or memory than allowed"

      assert Processes.schema_words(:unbuildable) == "the JSON Schema cannot be read"
    end

    test "the refusal starts with the fix and shows the value as JSON" do
      assert ApiaryWeb.StagesLive.Words.refusal(hd(@refused), nil) ==
               "Change type_settings.json_schema in process.yaml so that it accepts " <>
                 ~s({"full_suite": false}. The schema fails it: value should be true.)
    end

    test "type_settings_schema/1 reads the Qory commit's files, or the repository record", %{
      scope: scope
    } do
      qory = Processes.harness_template(Processes.current(scope.workspace))

      assert Processes.type_settings_schema(qory) == %{
               "type" => "object",
               "required" => ["full_suite"],
               "properties" => %{"full_suite" => %{"type" => "boolean"}}
             }

      assert Processes.type_settings_schema(repository_record!(scope, @true_only)) == @true_only
      assert Processes.type_settings_schema(repository_record!(scope, nil)) == nil
      assert Processes.type_settings_schema(nil) == nil

      # A Qory commit whose files are not kept: no template, so no schema.
      unkept = %{"source" => "qory", "commit" => String.duplicate("0", 40)}
      assert Qory.template(unkept["commit"], "software-factory") == nil
      assert Processes.type_settings_schema(unkept) == nil
    end

    test "save/4 of a version whose harness registers a schema that fails a value is refused", %{
      scope: scope
    } do
      repository_record!(scope, @true_only)

      assert Processes.save(scope, scope.workspace, rename(@shape, "Plan")) == {:error, @refused}
      assert [%Version{number: 1}] = Processes.list_versions(scope.workspace)
    end

    test "save/4 of the document unchanged is unchanged before the schema of type settings", %{
      scope: scope
    } do
      repository_record!(scope, @true_only)
      document = Processes.current(scope.workspace).document

      assert Processes.save(scope, scope.workspace, document) ==
               {:error, [%{path: "#", error: :unchanged, detail: nil}]}
    end

    test "save/4 saves with a schema under which every value is valid, or with no schema", %{
      scope: scope
    } do
      repository_record!(scope, @boolean)

      assert {:ok, %Version{number: 2}} =
               Processes.save(scope, scope.workspace, rename(@shape, "Plan"))

      repository_record!(scope, nil)

      assert {:ok, %Version{number: 3}} =
               Processes.save(scope, scope.workspace, rename(@shape, "Shape"))
    end

    test "save/4 in a workspace of the example domain saves with any schema", %{scope: scope} do
      scope = with_domain(scope, "example")
      repository_record!(scope, @true_only)

      assert {:ok, %Version{number: 2}} =
               Processes.save(scope, scope.workspace, rename(@shape, "Plan"))
    end
  end

  describe "the types for agents in a version's harness record" do
    test "the record keeps an entry with audience alone, and agent_types/1 reads only agents" do
      listed = [
        %{"name" => "mockup"},
        %{"name" => "screenshot", "audience" => "people"},
        %{"name" => "build-plan", "audience" => "agents"},
        %{"name" => "reply-draft", "base_view" => "document", "audience" => "agents"}
      ]

      record = Processes.with_type_entries(%{"commit" => "c"}, %{artifact_types: listed})

      assert record["artifact_types"] == tl(listed)
      assert Processes.agent_types(record) == MapSet.new(["build-plan", "reply-draft"])
    end

    test "agent_types/1 is empty for a record with no audience, with no entries, and for nil" do
      no_audience = %{"artifact_types" => [%{"name" => "mockup", "base_view" => "structured"}]}

      for record <- [no_audience, %{"commit" => "c"}, nil] do
        assert Processes.agent_types(record) == MapSet.new()
      end
    end
  end
end
