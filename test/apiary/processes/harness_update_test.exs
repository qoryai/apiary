defmodule Apiary.Processes.HarnessUpdateTest do
  # Update from harness: the difference between the current version and the Qory
  # harness's template at the version the workspace follows, its save as a version or a
  # trial, and the switch Keep the process at the latest, which saves a version at each
  # commit the refresh of the Qory harness reads. Not async: the tests serve the Qory
  # harness at other commits, and a refresh reads every workspace.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.HarnessReadsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, MachineTypes, Processes, Repo, Stacks}
  alias Apiary.Audit.Entry
  alias Apiary.Harnesses.{Qory, QoryRefresh}
  alias Apiary.Organisations.Workspace
  alias Apiary.Processes.{HarnessUpdate, TypeTemplate, TypeTemplates, Version}
  alias Apiary.{PublicGitServer, QoryHarnessFixture}
  alias Apiary.Stacks.Stack

  @moduletag needs: :workflow_model
  @moduletag :capture_log

  @process "modules/software-factory/process.yaml"
  @shape "st_p9w5cvh311"
  @repository "https://code.example.com/acme/harness"

  # A workspace made from the Qory template at the fixture's commit, by its owner.
  setup do
    %{scope: scope, workspace: workspace} = sign_up_fixture()
    %{scope: scope, workspace: workspace}
  end

  # The fixture's files with the template's process.yaml changed by `fun`.
  defp files(fun), do: Map.update!(QoryHarnessFixture.files(), @process, fun)

  # The Qory harness's main moved to a commit of `files`, read as the refresh reads it.
  defp main_at!(files) do
    repository = QoryHarnessFixture.serve!(files)
    assert {:ok, commit} = Qory.read({:branch, "main"})
    assert commit == repository.commit
    commit
  end

  # The template with Shape described, and the custom type spec listed.
  defp described do
    files(fn process ->
      process
      |> String.replace("      name: Shape\n", "      name: Shape\n      description: Plan it.\n")
      |> Kernel.<>(
        "  - name: spec\n    base_view: document\n    size_limit: 65536\n    max_files: 1\n"
      )
    end)
  end

  # The fixture's files with `submission` marked `deliver`, sent at `send`, within the size
  # limit of a delivered type.
  defp delivering(send) do
    files(
      &String.replace(
        &1,
        "    size_limit: 1048576\n    max_files: 1\n    # The same",
        "    size_limit: 786432\n    max_files: 1\n    deliver: {send: #{send}}\n    # The same"
      )
    )
  end

  # `files` with the template's submit step set to `type`, sent after the gate.
  defp submitting(files \\ QoryHarnessFixture.files(), type) do
    Map.update!(files, @process, &(&1 <> "submit:\n  type: #{type}\n  send: after_gate\n"))
  end

  # The fixture's files with Build running plan-the-build and write-acceptance-checks as
  # sessions of one run, and the software stack setting their access levels to `plan`
  # and `checks`.
  defp shared_files(plan, checks) do
    QoryHarnessFixture.files()
    |> Map.update!(
      "stacks/software/qory-stack.yaml",
      &String.replace(
        &1,
        "  explore-a-ticket: {name: Analyze request, access: read}\n",
        "  explore-a-ticket: {name: Analyze request, access: read}\n  plan-the-build: {access: #{plan}}\n" <>
          "  write-acceptance-checks: {access: #{checks}}\n"
      )
    )
    |> Map.update!(
      @process,
      &String.replace(
        &1,
        "      name: Build\n      inputs: []\n      sequence: []\n",
        "      name: Build\n      shared_run: true\n      inputs: []\n      sequence:\n" <>
          "        - workflow: plan-the-build\n        - workflow: write-acceptance-checks\n"
      )
    )
  end

  # The adapter calls the stub adapters received (`Apiary.HarnessReadsFixtures`).
  defp calls do
    receive do
      {:harness_call, path, call} -> [{path, call} | calls()]
    after
      0 -> []
    end
  end

  defp versions(workspace),
    do: workspace |> Processes.list_versions() |> Enum.sort_by(& &1.number)

  defp keep(workspace),
    do: Repo.one(from w in Workspace, where: w.id == ^workspace.id, select: w.keep_process_latest)

  defp workspace_row(workspace), do: from(w in Workspace, where: w.id == ^workspace.id)

  defp git!(dir, args) do
    {_out, 0} = System.cmd("git", ["-C", dir | args], stderr_to_stdout: true)
    :ok
  end

  # The workspace on a harness repository at `branch`, served as public with the Qory
  # fixture's files, its version 1 made from the repository's first commit, and its switch
  # turned on: the repository, `%{dir, commit}`.
  defp repository_harness!(workspace, branch, opts \\ []) do
    unique = %{".test-#{System.unique_integer([:positive])}" => ""}
    {files, opts} = Keyword.pop(opts, :files, QoryHarnessFixture.files())
    repository = PublicGitServer.repository!(Map.merge(files, unique), opts)
    PublicGitServer.serve(%{@repository => repository.dir})

    Repo.insert!(%Stack{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      choice: :repository,
      version_kind: :branch,
      version_name: branch,
      harness: "extends:\n  git: #{@repository}\n  ref: #{branch}\n  stack: software\n"
    })

    v1 = Processes.current(workspace)

    Repo.update!(
      Ecto.Changeset.change(v1,
        template: %{
          "source" => "repository",
          "git" => @repository,
          "commit" => repository.commit,
          "module" => "software-factory",
          "stack" => "software",
          "type" => v1.template["type"],
          "version" => nil
        }
      )
    )

    {1, _rows} = Repo.update_all(workspace_row(workspace), set: [keep_process_latest: true])
    repository
  end

  # The workspace's harness choice turned to a harness repository with `files`, served as
  # public, at main, with its process still from the Qory harness: the repository.
  defp repository_choice!(workspace, files) do
    unique = %{".test-#{System.unique_integer([:positive])}" => ""}
    repository = PublicGitServer.repository!(Map.merge(files, unique))
    PublicGitServer.serve(%{@repository => repository.dir})

    Repo.insert!(%Stack{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      choice: :repository,
      version_kind: :branch,
      version_name: "main",
      harness: "extends:\n  git: #{@repository}\n  ref: main\n  stack: software\n"
    })

    repository
  end

  # A person's save of edits: Shape renamed Plan.
  defp edit!(scope, workspace) do
    document = Processes.current(workspace).document

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage -> %{stage | "name" => "Plan"}
        stage -> stage
      end)

    {:ok, version} = Processes.save(scope, workspace, %{document | "stages" => stages})
    version
  end

  describe "read/2" do
    test "compares the current version with main's template: stages, types and stack", ctx do
      v1 = Processes.current(ctx.workspace)

      {1, _rows} =
        Repo.update_all(from(w in Workspace, where: w.id == ^ctx.workspace.id),
          set: [
            shown_standard_types:
              Artifacts.Type.standard_names() -- ["mockup" | Artifacts.Type.always_on()]
          ]
        )

      commit = main_at!(described())

      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert %{
               source: :qory,
               version: {:branch, "main"},
               commit: ^commit,
               stack: nil,
               changes: [{:description_changed, @shape, %{from: nil, to: "Plan it."}}]
             } = update

      assert update.in_use == QoryHarnessFixture.commit()
      assert update.base.id == v1.id

      assert update.added_types == [
               %{"name" => "mockup"},
               %{
                 "name" => "spec",
                 "base_view" => "document",
                 "size_limit" => 65_536,
                 "max_files" => 1
               }
             ]

      # The record keeps the entry of `submission`, defined with a schema, and not that of
      # `spec`, a document type.
      assert {[%{"name" => "submission"}], record} = Map.pop(update.template, "artifact_types")

      assert record == %{
               "source" => "qory",
               "git" => Qory.git(),
               "commit" => commit,
               "module" => "software-factory",
               "stack" => "software",
               "type" => "qory.software",
               "version" => nil,
               "ref_kind" => "branch",
               "ref" => "main"
             }
    end

    test "of a shared stage whose harness sets its workflows different access saves nothing",
         ctx do
      main_at!(shared_files("write", "write-no-push"))

      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert [
               %{
                 error: :shared_run_differs,
                 detail: {:access, "write-acceptance-checks", "write-no-push", "write"}
               } = refused
             ] = update.refused

      assert ApiaryWeb.StagesLive.Words.refusal(refused, update.document) ==
               "Move write-acceptance-checks to a separate stage in Workspace settings › Workflows, or ask whoever keeps the harness to give it write access. write-acceptance-checks runs with write-no-push access, because its harness sets write-no-push."

      assert {:error, [%{error: :shared_run_differs, detail: {:access, _, _, _}}]} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert Enum.map(versions(ctx.workspace), & &1.number) == [1]
    end

    test "of a shared stage whose harness sets read beside write saves", ctx do
      main_at!(shared_files("write", "read"))

      assert {:ok, %{refused: []} = update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "of a shared stage whose harness sets read beside write-no-push saves", ctx do
      main_at!(shared_files("read", "write-no-push"))

      assert {:ok, %{refused: []} = update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "of a shared stage whose harness sets its workflows one access saves", ctx do
      main_at!(shared_files("read", "read"))

      assert {:ok, %{refused: []} = update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "from a harness repository reads the levels at the commit it updates to, not the last read's",
         ctx do
      # The last read of the harness kept equal levels; the commit sets them apart.
      :ok =
        Processes.record_declared(ctx.workspace, %{
          "plan-the-build" => :write,
          "write-acceptance-checks" => :write
        })

      repository_choice!(ctx.workspace, shared_files("write", "write-no-push"))

      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert [%{detail: {:access, "write-acceptance-checks", "write-no-push", "write"}}] =
               update.refused

      assert {:error, [%{error: :shared_run_differs}]} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert Enum.map(versions(ctx.workspace), & &1.number) == [1]
    end

    test "from a harness repository whose commit sets one level saves, whatever the last read kept",
         ctx do
      :ok =
        Processes.record_declared(ctx.workspace, %{
          "plan-the-build" => :write,
          "write-acceptance-checks" => :write_no_push
        })

      repository_choice!(ctx.workspace, shared_files("read", "read"))

      assert {:ok, %{refused: [], levels: levels} = update} =
               HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert %{"plan-the-build" => :read, "write-acceptance-checks" => :read} = levels
      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "from a harness repository whose new commit sets the levels apart saves nothing",
         ctx do
      repository =
        repository_harness!(ctx.workspace, "main", files: shared_files("write", "write"))

      PublicGitServer.commit!(repository.dir, shared_files("write", "write-no-push"))

      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert [%{detail: {:access, "write-acceptance-checks", "write-no-push", "write"}}] =
               update.refused

      assert {:error, [%{error: :shared_run_differs}]} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert Enum.map(versions(ctx.workspace), & &1.number) == [1]
    end

    test "from a harness repository reads the levels of the template's stack only", ctx do
      # A second stack of the harness sets write-acceptance-checks to write-no-push; the
      # template's stack, software, sets both workflows to write.
      authoring =
        "apiVersion: qory.dev/v1alpha1\nname: authoring\nmodules:\n  - name: core\n" <>
          "workflows:\n  write-acceptance-checks: {access: write-no-push}\n"

      files =
        Map.put(shared_files("write", "write"), "stacks/authoring/qory-stack.yaml", authoring)

      repository_choice!(ctx.workspace, files)

      assert {:ok, %{refused: [], levels: levels} = update} =
               HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert levels == %{
               "explore-a-ticket" => :read,
               "plan-the-build" => :write,
               "write-acceptance-checks" => :write
             }

      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "from a harness repository whose level read fails goes on with no levels, and saves",
         ctx do
      # The stack file of the template's stack does not parse: the template reads, the
      # levels do not, and the claim is the check.
      files =
        Map.put(
          shared_files("write", "write-no-push"),
          "stacks/software/qory-stack.yaml",
          "workflows: [\n"
        )

      repository_choice!(ctx.workspace, files)

      assert {:ok, %{levels: levels, refused: []} = update} =
               HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert levels == %{}
      assert {:ok, %{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "lists the stack of the template where it differs from the workspace's", ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))

      assert {:ok, %{stack: %{from: "software", to: "core"}}} =
               HarnessUpdate.read(ctx.scope, ctx.workspace)
    end

    test "is no change at the commit the version came from", ctx do
      assert {:ok, %{changes: [], added_types: [], stack: nil, commit: commit}} =
               HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert commit == QoryHarnessFixture.commit()
    end

    test "a member who is no owner or admin reads nothing", ctx do
      member = member_fixture(ctx.scope).scope
      assert HarnessUpdate.read(member, ctx.workspace) == {:error, :forbidden}
    end

    test "a harness repository updates a process from the Qory harness from its template",
         ctx do
      repository = repository_choice!(ctx.workspace, QoryHarnessFixture.files())

      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert %{source: :repository, git: @repository, in_use: nil, changes: []} = update
      assert update.commit == repository.commit

      assert %{
               "source" => "repository",
               "module" => "software-factory",
               "type" => "qory.software"
             } =
               update.template

      assert {:ok, version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      assert version.template["commit"] == repository.commit
    end

    test "a harness repository with several templates of the workspace's type, or none, has none",
         ctx do
      process = Map.fetch!(QoryHarnessFixture.files(), @process)

      several =
        QoryHarnessFixture.files()
        |> Map.put("modules/other-factory/process.yaml", process)
        |> Map.update!(
          "qory.yaml",
          &String.replace(&1, "harness-authoring]", "harness-authoring, other-factory]")
        )

      repository_choice!(ctx.workspace, several)
      assert HarnessUpdate.read(ctx.scope, ctx.workspace) == {:error, :several_templates}

      Repo.delete_all(from s in Stack, where: s.workspace_id == ^ctx.workspace.id)
      repository_choice!(ctx.workspace, Map.delete(QoryHarnessFixture.files(), @process))
      assert HarnessUpdate.read(ctx.scope, ctx.workspace) == {:error, :no_template}
    end
  end

  describe "read/2 of a template's submit" do
    test "drops it, whatever type it sets", ctx do
      main_at!(submitting("blueprint"))
      assert {:ok, _update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
    end
  end

  describe "read/2 of a stage's outputs" do
    test "refuses a stage that lists a type twice", ctx do
      main_at!(
        files(
          &String.replace(
            &1,
            "      name: Shape\n      inputs: []\n      sequence: []\n      outputs: []\n",
            "      name: Shape\n      inputs: []\n      sequence: []\n" <>
              "      outputs: [{type: mockup}, {type: mockup}]\n"
          )
        )
      )

      assert HarnessUpdate.read(ctx.scope, ctx.workspace) ==
               {:error, {:types, [{:repeated_output, "Shape", "mockup"}]}}
    end
  end

  describe "the schema of type settings" do
    # The template's schema of type settings changed from `full_suite: {type: boolean}`
    # to `replacement`.
    defp type_settings(replacement),
      do: files(&String.replace(&1, "      full_suite: {type: boolean}\n", replacement))

    test "one that fails a value of the runs is refused at the read and at the save", ctx do
      main_at!(type_settings("      full_suite: {const: true}\n"))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      refused = [
        %{
          path: "#",
          error: :type_settings_schema,
          detail: {%{"full_suite" => false}, "value should be true"}
        }
      ]

      assert update.refused == refused
      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, refused}
      assert [%Version{number: 1}] = versions(ctx.workspace)
    end

    test "a harness repository's is in the record, and the read and the save stop on it", ctx do
      schema = %{
        "type" => "object",
        "required" => ["full_suite"],
        "properties" => %{"full_suite" => %{"const" => true}}
      }

      failing = type_settings("      full_suite: {const: true}\n")
      repository_choice!(ctx.workspace, failing)

      refused = [
        %{
          path: "#",
          error: :type_settings_schema,
          detail: {%{"full_suite" => false}, "value should be true"}
        }
      ]

      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert update.source == :repository
      assert update.template["type_settings_schema"] == schema
      assert update.refused == refused
      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, refused}
      assert [%Version{number: 1}] = versions(ctx.workspace)
    end

    test "the switch's update of the Qory harness stops on it, and saves one valid", ctx do
      main_at!(type_settings("      full_suite: {const: true}\n"))
      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})
      assert [%Version{number: 1}] = versions(ctx.workspace)

      commit = main_at!(described())
      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})

      assert [_v1, %Version{number: 2, template: %{"source" => "qory", "commit" => ^commit}}] =
               versions(ctx.workspace)
    end

    test "the switch's update of a harness repository stops on it, and saves one valid", ctx do
      repository = repository_harness!(ctx.workspace, "main")

      PublicGitServer.commit!(repository.dir, type_settings("      full_suite: {const: true}\n"))
      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})
      assert [%Version{number: 1}] = versions(ctx.workspace)

      PublicGitServer.commit!(repository.dir, described())
      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})
      assert [_v1, %Version{number: 2, template: template}] = versions(ctx.workspace)

      assert template["type_settings_schema"] == %{
               "type" => "object",
               "required" => ["full_suite"],
               "properties" => %{"full_suite" => %{"type" => "boolean"}}
             }
    end

    test "one under which every value is valid, and none, saves", ctx do
      main_at!(type_settings("      full_suite: {type: boolean}\n      reason: {type: string}\n"))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert update.refused == []
      assert {:ok, %Version{number: 2}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      main_at!(
        files(
          &String.replace(
            &1,
            ~r/type_settings:\n(  .*\n)+/,
            ""
          )
        )
      )

      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert update.refused == []
      assert {:ok, %Version{number: 3}} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end
  end

  describe "save/4" do
    test "keeps the access of a process of the template", ctx do
      template =
        "../../fixtures/harness/software-factory/process.yaml"
        |> Path.expand(__DIR__)
        |> File.read!()
        |> String.replace("      name: Deliver\n", "      name: Deliver\n      access: read\n")

      main_at!(files(fn _process -> template end))
      assert {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert {:ok, _version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert %{"access" => "read"} =
               ctx.workspace |> Processes.current() |> Processes.take_in_process()
    end

    test "keeps the delivered types of the template in the record", ctx do
      for send <- ["end_of_run", "after_gate"] do
        main_at!(delivering(send))
        {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
        assert {:ok, version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)

        assert [%{"name" => "submission", "deliver" => %{"send" => ^send}}] =
                 version.template["artifact_types"]
      end
    end

    test "keeps the types defined with a schema where no type of the template has deliver",
         ctx do
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert {:ok, version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert [%{"name" => "submission", "base_view" => "structured", "json_schema" => %{}}] =
               version.template["artifact_types"]

      assert Apiary.Processes.delivered_entries(version.template) == []
    end

    test "saves the template as the current version, with its types and its commit", ctx do
      commit = main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert {:ok, %Version{number: 2, status: :current} = version} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert version.template["commit"] == commit
      refute Map.has_key?(version.template, "submit")
      assert version.author_id == ctx.scope.user.id
      assert Processes.stage(version, @shape)["description"] == "Plan it."
      assert Processes.harness_template(version)["commit"] == commit
      assert %{name: "spec", base_view: :document} = Artifacts.type(ctx.workspace, "spec")

      assert [%Entry{details: %{"change" => "save", "harness_commit" => ^commit}}] =
               Repo.all(
                 from e in Entry,
                   where: e.workspace_id == ^ctx.workspace.id and e.action == "process.edit"
               )
    end

    test "shows a hidden standard type the template lists, with an audit entry", ctx do
      {:ok, _type} = Artifacts.switch_type(ctx.scope, ctx.workspace, "mockup", false)
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert %{"name" => "mockup"} in update.added_types

      assert {:ok, _version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      assert "mockup" in Repo.reload!(ctx.workspace).shown_standard_types

      entries =
        Repo.all(
          from e in Entry,
            where: e.workspace_id == ^ctx.workspace.id and e.action == "artifact_type.edit",
            select: {e.details["change"], e.details["type"]}
        )

      assert Enum.sort(entries) == [
               {"create", "spec"},
               {"create", "submission"},
               {"hide", "mockup"},
               {"show", "mockup"}
             ]
    end

    test "shows a hidden standard type listed with audience, and keeps audience in the record",
         ctx do
      {:ok, _type} = Artifacts.switch_type(ctx.scope, ctx.workspace, "mockup", false)

      main_at!(
        files(
          &String.replace(&1, "  - name: mockup\n", "  - name: mockup\n    audience: agents\n")
        )
      )

      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert %{"name" => "mockup", "audience" => "agents"} in update.added_types

      assert {:ok, version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      assert "mockup" in Repo.reload!(ctx.workspace).shown_standard_types
      assert Processes.agent_types(version.template) == MapSet.new(["mockup"])
    end

    test "drops the edits saved on the Workflows page, and turns the switch on again", ctx do
      edit!(ctx.scope, ctx.workspace)
      assert keep(ctx.workspace) == false
      refute HarnessUpdate.keep_latest?(ctx.workspace)

      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert [{:stage_renamed, @shape, %{from: "Plan", to: "Shape"}}] = update.changes

      assert {:ok, version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      assert version.document ==
               Qory.template(QoryHarnessFixture.commit(), "software-factory").process

      assert keep(ctx.workspace) == true
    end

    test "Try first saves a trial, and leaves the current version and the switch", ctx do
      edit!(ctx.scope, ctx.workspace)
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert {:ok, %Version{status: :trial, number: 3}} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      assert Processes.current(ctx.workspace).number == 2
      assert keep(ctx.workspace) == false
    end

    test "Try first adds the artifact types and copies no stack", ctx do
      main_at!(
        described()
        |> Map.update!(
          @process,
          &String.replace(&1, "stack: software\n", "stack: core\n", global: false)
        )
      )

      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert update.stack == %{from: "software", to: "core"}

      assert {:ok, %Version{status: :trial}} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      assert %{name: "spec"} = Artifacts.type(ctx.workspace, "spec")
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "software"
    end

    test "is stale once another version is current", ctx do
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      main_at!(described())
      edit!(ctx.scope, ctx.workspace)

      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, :stale}
      assert length(versions(ctx.workspace)) == 2
    end

    test "fails with choice_changed once the harness choice changed after the read", ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      row =
        Repo.insert!(%Stack{
          organisation_id: ctx.workspace.organisation_id,
          workspace_id: ctx.workspace.id,
          choice: :repository,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: #{@repository}\n  stack: software\n"
        })

      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, :choice_changed}
      assert length(versions(ctx.workspace)) == 1
      assert Repo.reload!(row).harness == row.harness

      # A pin of the same harness is another choice too.
      Repo.delete!(row)
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      Stacks.put_stack(
        ctx.scope,
        {:workspace, ctx.workspace},
        ~s(extends:\n  git: "#{Qory.git()}"\n  ref: "v2.4.0"\n  stack: "software"\n),
        choice: :qory,
        version: {:tag, "v2.4.0"}
      )

      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, :choice_changed}
      assert length(versions(ctx.workspace)) == 1
    end

    test "two saves in a row: the second adds no artifact types", ctx do
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert [%{"name" => "spec"}] = update.added_types
      {:ok, v2} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      assert v2.template["added_types"] == ["spec"]

      commit = main_at!(Map.put(described(), "README.yaml", "a: 1\n"))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert %{added_types: [], changes: [], commit: ^commit} = update

      assert {:ok, %Version{number: 3} = v3} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)

      refute Map.has_key?(v3.template, "added_types")
      assert v3.template["commit"] == commit
    end

    test "the same process at the same commit is unchanged", ctx do
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert {:error, [%{error: :unchanged}]} =
               HarnessUpdate.save(ctx.scope, ctx.workspace, update)
    end

    test "copies the template's stack to the workspace", ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)

      assert {:ok, _version} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      assert Repo.reload!(ctx.workspace).qory_stack == nil
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "core"
    end
  end

  describe "the workflows at the newest commit" do
    # The fixture's files with a second workflow in the stack software.
    defp plan_added do
      Map.update!(described(), "stacks/software/qory-stack.yaml", fn stack ->
        String.replace(
          stack,
          "  explore-a-ticket: {name: Analyze request, access: read}\n",
          "  explore-a-ticket: {name: Analyze request, access: read}\n  plan-a-ticket: {access: read}\n"
        )
      end)
    end

    test "a workflow main adds is listed before Update from harness saves its commit", ctx do
      {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, false)
      commit = main_at!(plan_added())
      assert Qory.workflows(commit, "software") == ["explore-a-ticket", "plan-a-ticket"]

      assert HarnessUpdate.status(ctx.workspace).in_use == QoryHarnessFixture.commit()
      assert Processes.declared_workflows(ctx.workspace) == ["explore-a-ticket", "plan-a-ticket"]

      assert Stacks.Sources.chosen_workflows(ctx.scope, ctx.workspace) ==
               {:ok, ["explore-a-ticket", "plan-a-ticket"]}

      assert Apiary.Stages.first_workflow(Processes.current(ctx.workspace)) == "explore-a-ticket"
    end

    test "a harness repository's branch is read at its newest commit", ctx do
      # The fixture exports the stack authoring, with no file of it: a read of every stack
      # needs one, here a copy of the stack core.
      core = QoryHarnessFixture.files()["stacks/core/qory-stack.yaml"]

      authoring = %{
        "stacks/authoring/qory-stack.yaml" =>
          String.replace(core, "name: core\n", "name: authoring\n", global: false)
      }

      repository =
        repository_harness!(ctx.workspace, "main",
          files: Map.merge(QoryHarnessFixture.files(), authoring)
        )

      {1, _rows} =
        Repo.update_all(workspace_row(ctx.workspace), set: [keep_process_latest: false])

      _commit = PublicGitServer.commit!(repository.dir, Map.merge(plan_added(), authoring))

      assert Stacks.Sources.chosen_workflows(ctx.scope, ctx.workspace) ==
               {:ok, ["explore-a-ticket", "plan-a-ticket"]}

      assert Stacks.Sources.chosen_declared(ctx.scope, ctx.workspace) ==
               {:ok,
                %{
                  "explore-a-ticket" => %{access: :read, name: "Analyze request"},
                  "plan-a-ticket" => %{access: :read, name: nil}
                }}
    end

    test "a pinned harness has the workflows of its pin", ctx do
      {:ok, _row} =
        Stacks.Sources.choose(ctx.scope, {:qory, {:commit, QoryHarnessFixture.commit()}})

      main_at!(plan_added())
      assert Processes.declared_workflows(ctx.workspace) == ["explore-a-ticket"]
    end
  end

  describe "work items" do
    test "in progress take the version of an update, as a new one does", ctx do
      in_progress = work_item_fixture(ctx.scope)
      assert Processes.version_for(in_progress).number == 1

      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()
      assert %Version{number: 2} = v2 = Processes.current(ctx.workspace)

      assert Processes.version_for(Repo.reload!(in_progress)).id == v2.id
      assert Processes.version_for(work_item_fixture(ctx.scope)).id == v2.id
    end
  end

  describe "the switch" do
    test "is on for the Qory harness and a harness repository, and absent when pinned",
         ctx do
      assert HarnessUpdate.following(ctx.workspace) == {:qory, "main"}
      assert HarnessUpdate.keep_latest?(ctx.workspace)

      assert %{following: "main", keep_latest: true, number: 1, head: head, in_use: in_use} =
               HarnessUpdate.status(ctx.workspace)

      assert head == QoryHarnessFixture.commit()
      assert in_use == head

      row =
        Repo.insert!(%Stack{
          organisation_id: ctx.workspace.organisation_id,
          workspace_id: ctx.workspace.id,
          choice: :repository,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: #{@repository}\n  stack: core\n"
        })

      assert HarnessUpdate.following(ctx.workspace) == {:repository, "main"}
      assert HarnessUpdate.keep_latest?(ctx.workspace)
      assert %{keep_latest: true, in_use: nil, head: nil} = HarnessUpdate.status(ctx.workspace)

      Repo.update!(Ecto.Changeset.change(row, version_kind: :tag, version_name: "v2.4.0"))

      assert HarnessUpdate.following(ctx.workspace) == nil
      refute HarnessUpdate.keep_latest?(ctx.workspace)
      assert %{keep_latest: nil, version: {:tag, "v2.4.0"}} = HarnessUpdate.status(ctx.workspace)

      assert HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, true) == {:error, :pinned}
    end

    test "follows the Qory harness after the instance changed its address", ctx do
      v1 = Processes.current(ctx.workspace)
      old = Map.put(v1.template, "git", "https://git.example.com/old/harness")
      Repo.update!(Ecto.Changeset.change(v1, template: old))

      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()

      assert [_v1, v2] = versions(ctx.workspace)
      assert %{"source" => "qory", "git" => git} = v2.template
      assert git == Qory.git()
    end

    test "is off where version 1 is a workspace type an instance admin saved", ctx do
      newest = TypeTemplates.newest("qory.software")

      Repo.insert!(%TypeTemplate{
        type: "qory.software",
        number: newest.number + 1,
        document: newest.document,
        based_on: newest.number,
        author_id: ctx.scope.user.id
      })

      %{workspace: workspace} = sign_up_fixture()
      v1 = Processes.current(workspace)
      assert %{"source" => "qory", "version" => version} = v1.template
      assert version == newest.number + 1
      assert v1.author_id == nil
      assert keep(workspace) == nil
      refute HarnessUpdate.keep_latest?(workspace)
      assert %{keep_latest: false} = HarnessUpdate.status(workspace)

      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(workspace)) == 1
      assert length(versions(ctx.workspace)) == 2
    end

    test "a person turns it off and on, with an audit entry each", ctx do
      assert {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, false)
      refute HarnessUpdate.keep_latest?(ctx.workspace)
      assert {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, true)
      assert HarnessUpdate.keep_latest?(ctx.workspace)

      assert [false, true] =
               Repo.all(
                 from e in Entry,
                   where: e.workspace_id == ^ctx.workspace.id and e.action == "process.edit",
                   order_by: [asc: e.inserted_at, asc: e.id],
                   select: e.details["on"]
               )

      member = member_fixture(ctx.scope).scope
      assert HarnessUpdate.set_keep_latest(member, ctx.workspace, false) == {:error, :forbidden}
    end

    test "the refresh saves a version at main's commit, with no author", ctx do
      commit = main_at!(described())

      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})

      assert [_v1, %Version{number: 2, status: :current, author_id: nil} = v2] =
               versions(ctx.workspace)

      assert %{"commit" => ^commit, "ref_kind" => "branch", "ref" => "main"} = v2.template
      assert Processes.stage(v2, @shape)["description"] == "Plan it."
      assert Artifacts.type(ctx.workspace, "spec")

      # Read again at the same commit: nothing is due.
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 2
    end

    test "a commit that leaves the process unchanged is a version too", ctx do
      commit = main_at!(Map.put(QoryHarnessFixture.files(), "README.yaml", "a: 1\n"))
      assert :ok = HarnessUpdate.follow_all()

      assert [v1, v2] = versions(ctx.workspace)
      assert v2.template["commit"] == commit
      assert Processes.diff(v1, v2) == []
    end

    test "edits saved on the Workflows page stop it", ctx do
      edit!(ctx.scope, ctx.workspace)
      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 2

      assert %{keep_latest: false, in_use: in_use, head: head} =
               HarnessUpdate.status(ctx.workspace)

      assert in_use == QoryHarnessFixture.commit()
      assert head != in_use
    end

    test "a trial of edits leaves it on until the trial becomes current, then turns it off",
         ctx do
      document = Processes.current(ctx.workspace).document
      stages = Enum.map(document["stages"], &Map.put(&1, "description", "Edited."))

      {:ok, trial} =
        Processes.save(ctx.scope, ctx.workspace, %{document | "stages" => stages}, trial: true)

      assert HarnessUpdate.keep_latest?(ctx.workspace)

      {:ok, _current} = Processes.make_current(ctx.scope, trial)
      assert keep(ctx.workspace) == false
    end

    test "a trial from the harness, made current, turns it on", ctx do
      edit!(ctx.scope, ctx.workspace)
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)
      assert keep(ctx.workspace) == false

      {:ok, current} = Processes.make_current(ctx.scope, trial)
      assert current.number == 3
      assert keep(ctx.workspace) == true
    end

    test "a trial from the harness, made current, copies the template's stack", ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "software"

      assert {:ok, %Version{status: :current}} = Processes.make_current(ctx.scope, trial)
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "core"
      assert keep(ctx.workspace) == true
    end

    test "a trial from the harness is not made current with a stack for the shared harness",
         ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      Stacks.put_stack(
        ctx.scope,
        {:organisation, %Apiary.Organisations.Organisation{id: ctx.workspace.organisation_id}},
        ~s(extends:\n  git: "#{Qory.git()}"\n  ref: "main"\n  stack: "software"\n),
        choice: :qory,
        version: {:branch, "main"}
      )

      assert Processes.make_current(ctx.scope, trial) == {:error, :shared}
      assert %Version{status: :trial} = Repo.reload!(trial)
      assert Processes.current(ctx.workspace).number == 1
    end

    test "a trial from the harness is not made current after the harness choice changed",
         ctx do
      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      row =
        Repo.insert!(%Stack{
          organisation_id: ctx.workspace.organisation_id,
          workspace_id: ctx.workspace.id,
          choice: :repository,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: #{@repository}\n  stack: web\n"
        })

      assert Processes.make_current(ctx.scope, trial) == {:error, :choice_changed}
      assert %Version{status: :trial} = Repo.reload!(trial)
      assert Processes.current(ctx.workspace).number == 1
      assert Repo.reload!(row).harness == row.harness

      # A pin of the same harness is another choice too.
      Repo.delete!(row)

      Stacks.put_stack(
        ctx.scope,
        {:workspace, ctx.workspace},
        ~s(extends:\n  git: "#{Qory.git()}"\n  ref: "v2.4.0"\n  stack: "software"\n),
        choice: :qory,
        version: {:tag, "v2.4.0"}
      )

      assert Processes.make_current(ctx.scope, trial) == {:error, :choice_changed}
      assert %Version{status: :trial} = Repo.reload!(trial)
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "software"
    end

    test "follows a harness repository's branch, read as public at each refresh", ctx do
      repository = repository_harness!(ctx.workspace, "main")

      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})
      assert length(versions(ctx.workspace)) == 1

      commit = PublicGitServer.commit!(repository.dir, described())
      assert :ok = QoryRefresh.perform(nil, %Oban.Job{args: %{}})

      assert [_v1, %Version{number: 2, status: :current, author_id: nil} = v2] =
               versions(ctx.workspace)

      assert %{
               "source" => "repository",
               "git" => @repository,
               "commit" => ^commit,
               "ref_kind" => "branch",
               "ref" => "main"
             } = v2.template

      assert Processes.stage(v2, @shape)["description"] == "Plan it."
      assert Artifacts.type(ctx.workspace, "spec")
    end

    test "follows a harness repository's branch read through an adapter link", ctx do
      adapter = call_adapter_fixture()
      {connection, _nonce} = connection_fixture(ctx.scope, adapter.adapter, :listed)
      live_grant_fixture(ctx.workspace.organisation_id, adapter.adapter, connection, "G_acme")
      harness_collection_fixture(connection, @repository, "acme/harness")
      covered = %{adapter.adapter.id => %{@repository => {"G_acme", "R_harness"}}}
      first = String.duplicate("a", 40)
      next = String.duplicate("b", 40)

      serve = fn files, commit ->
        serve_calls([adapter],
          covered: covered,
          files: Map.new(files, fn {path, content} -> {{"R_harness", path}, content} end),
          versions: %{"R_harness" => commit}
        )
      end

      repository_harness!(ctx.workspace, "main")
      v1 = Processes.current(ctx.workspace)
      Repo.update!(Ecto.Changeset.change(v1, template: %{v1.template | "commit" => first}))
      serve.(QoryHarnessFixture.files(), first)

      # The switch's update reads under the instance's scope, which no person's limit of
      # reads a minute applies to: the refresh after ten still reads through the adapter.
      for _n <- 1..10, do: assert(:ok = HarnessUpdate.follow_all())
      calls()
      assert :ok = HarnessUpdate.follow_all()
      assert {"read", _call} = List.keyfind(calls(), "read", 0)
      assert length(versions(ctx.workspace)) == 1

      serve.(described(), next)
      assert :ok = HarnessUpdate.follow_all()

      assert [_v1, %Version{number: 2, status: :current, author_id: nil} = v2] =
               versions(ctx.workspace)

      assert %{"source" => "repository", "git" => @repository, "commit" => ^next} = v2.template
      assert Processes.stage(v2, @shape)["description"] == "Plan it."
    end

    test "follows a branch other than main", ctx do
      repository = repository_harness!(ctx.workspace, "next", branches: ["next"])

      # A commit on main is not the followed branch's.
      PublicGitServer.commit!(repository.dir, described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 1

      git!(repository.dir, ["checkout", "-q", "next"])
      commit = PublicGitServer.commit!(repository.dir, described())
      assert :ok = HarnessUpdate.follow_all()

      assert [_v1, v2] = versions(ctx.workspace)
      assert %{"commit" => ^commit, "ref" => "next"} = v2.template
    end

    test "is on for a harness repository until a person turns it off", ctx do
      repository = repository_harness!(ctx.workspace, "main")
      {1, _rows} = Repo.update_all(workspace_row(ctx.workspace), set: [keep_process_latest: nil])

      PublicGitServer.commit!(repository.dir, described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 2

      {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, false)
      PublicGitServer.commit!(repository.dir, QoryHarnessFixture.files())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 2
    end

    test "a harness repository that cannot be read saves nothing, and logs why", ctx do
      repository_harness!(ctx.workspace, "main")
      PublicGitServer.serve(%{}, answer: fn conn -> Plug.Conn.send_resp(conn, 503, "") end)

      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = HarnessUpdate.follow_all() end)
      assert length(versions(ctx.workspace)) == 1
      assert log =~ "the process was not updated from the harness workspace=#{ctx.workspace.id}"
    end

    test "a workspace whose update raises is one log line, and the next is updated", ctx do
      # Made first, so the refresh comes to it before the setup's workspace.
      broken = Processes.current(ctx.workspace)
      %{workspace: next} = sign_up_fixture()

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^broken.id),
          set: [document: %{"stages" => 1}]
        )

      main_at!(described())
      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = HarnessUpdate.follow_all() end)

      assert [_line] =
               Regex.scan(
                 ~r/the process was not updated from the harness workspace=#{ctx.workspace.id} error=/,
                 log
               )

      assert length(versions(ctx.workspace)) == 1
      assert [_v1, %Version{number: 2, author_id: nil}] = versions(next)
    end

    test "a process that fails Processes.validate/1 saves nothing", ctx do
      main_at!(files(&String.replace(&1, "id: st_6ns22c4pav", "id: #{@shape}")))

      assert {:error, [%{error: _error} | _more]} = HarnessUpdate.follow(ctx.workspace)
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 1
    end

    test "artifact types that fail the template check save nothing", ctx do
      # Explore outputs a type the template does not list.
      main_at!(
        files(&String.replace(&1, "        - type: proposal\n", "        - type: blueprint\n"))
      )

      assert {:error, {:types, [_refusal | _more]}} = HarnessUpdate.follow(ctx.workspace)
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 1
    end

    test "a machine type key the instance does not have is saved as the file has it", ctx do
      # Any key the schema takes reads (Apiary.Harnesses.Reader), and the save keeps it:
      # the workflows run on the workspace's default type until a type has the key.
      main_at!(files(&String.replace(&1, "  machine: default\n", "  machine: gpu-large\n")))

      assert {:ok, %Version{number: 2} = version} = HarnessUpdate.follow(ctx.workspace)
      assert version.document["machine"] == "gpu-large"
      assert Apiary.MachineTypes.get("gpu-large") == nil
      assert length(versions(ctx.workspace)) == 2
    end

    test "a template that fails a check saves nothing", ctx do
      main_at!(files(&String.replace(&1, "type: qory.software\n", "type: qory.other\n")))
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(ctx.workspace)) == 1
    end

    test "a workspace made with no template is not updated", ctx do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ManyWorkspaces)

      {:ok, workspace} =
        Apiary.Organisations.create_workspace(ctx.scope, %{
          "name" => "Data",
          "domain" => "software"
        })

      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(versions(workspace)) == 1
      assert length(versions(ctx.workspace)) == 2
    end

    @tag with_features: [:observability, :security, :secrets, :factory]
    test "does nothing with the feature workflow_model off", ctx do
      main_at!(described())
      assert :ok = HarnessUpdate.follow_all()
      assert length(Repo.all(from v in Version, where: v.workspace_id == ^ctx.workspace.id)) == 1
    end

    test "the refresh saves the process without the stack of a harness the organisation shares",
         ctx do
      Stacks.put_stack(
        ctx.scope,
        {:organisation, %Apiary.Organisations.Organisation{id: ctx.workspace.organisation_id}},
        ~s(extends:\n  git: "#{Qory.git()}"\n  ref: "main"\n  stack: "software"\n),
        choice: :qory,
        version: {:branch, "main"}
      )

      commit =
        main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))

      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = HarnessUpdate.follow_all() end)

      assert [_v1, %Version{number: 2, author_id: nil} = v2] = versions(ctx.workspace)
      assert v2.template["commit"] == commit
      assert Stacks.shared(%Apiary.Organisations.Organisation{id: ctx.workspace.organisation_id})
      assert Workspace.qory_stack(Repo.reload!(ctx.workspace)) == "software"

      assert [_line] =
               Regex.scan(~r/without its stack.*workspace=#{ctx.workspace.id}/, log)

      # Nothing is due at the same commit: no second line.
      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = HarnessUpdate.follow_all() end)
      refute log =~ "without its stack"
    end

    test "a stack to copy into the harness the organisation shares fails the save", ctx do
      Stacks.put_stack(
        ctx.scope,
        {:organisation, %Apiary.Organisations.Organisation{id: ctx.workspace.organisation_id}},
        ~s(extends:\n  git: "#{Qory.git()}"\n  ref: "main"\n  stack: "software"\n),
        choice: :qory,
        version: {:branch, "main"}
      )

      main_at!(files(&String.replace(&1, "stack: software\n", "stack: core\n", global: false)))
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      assert HarnessUpdate.save(ctx.scope, ctx.workspace, update) == {:error, :shared}
      assert length(versions(ctx.workspace)) == 1
    end
  end

  describe "a machine type key change" do
    test "lists the file of a trial from the harness, and its new trial keeps the template",
         ctx do
      edit!(ctx.scope, ctx.workspace)
      commit = main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^trial.id),
          set: [document: Map.put(trial.document, "machine", "browser")]
        )

      assert %{files: [file], organisations: []} =
               MachineTypes.key_change(MachineTypes.get("browser"))

      assert file == %{
               repository:
                 Qory.git()
                 |> String.replace(~r{\A[a-z][a-z0-9+.-]*://}, "")
                 |> String.replace_suffix(".git", ""),
               module: "software-factory",
               path: @process,
               commit: commit
             }

      assert {:ok, _count} = Processes.rekey_machine(ctx.scope, "browser", "x")
      [_v1, _v2, _dropped, new_trial] = versions(ctx.workspace)
      assert new_trial.status == :trial
      assert new_trial.document["machine"] == "x"
      assert new_trial.template == trial.template

      # Made current, it copies the stack and turns the switch on, as the trial before it.
      assert {:ok, %Version{status: :current}} = Processes.make_current(ctx.scope, new_trial)
      assert keep(ctx.workspace) == true
    end

    # A version saved from the harness, current, with a submit step in its record and the
    # machine type `machine`: the version and the record.
    defp submitting!(ctx, machine) do
      main_at!(described())
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, saved} = HarnessUpdate.save(ctx.scope, ctx.workspace, update)
      submit = %{"type" => "submission", "send" => "after_gate"}
      record = Map.put(saved.template, "submit", submit)

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^saved.id),
          set: [template: record, document: Map.put(saved.document, "machine", machine)]
        )

      {Repo.get!(Version, saved.id), record}
    end

    test "a person's version based on one with a submit step finds no step", ctx do
      {saved, record} = submitting!(ctx, "default")
      assert Processes.harness_template(saved.id) == record

      document = Map.update!(saved.document, "stages", &Enum.drop(&1, -1))
      assert {:ok, person} = Processes.save(ctx.scope, ctx.workspace, document)
      assert person.template == nil
      assert Processes.harness_template(person) == Map.delete(record, "submit")
      assert Processes.harness_template(person.id) == Map.delete(record, "submit")
    end

    test "a rekey of the machine type copies the record without the submit step", ctx do
      {saved, record} = submitting!(ctx, "browser")

      assert {:ok, _count} = Processes.rekey_machine(ctx.scope, "browser", "x")
      rekeyed = Repo.one!(from v in Version, where: v.based_on_id == ^saved.id)
      assert rekeyed.template == Map.delete(record, "submit")
      assert Repo.get!(Version, saved.id).template == record
    end
  end
end
