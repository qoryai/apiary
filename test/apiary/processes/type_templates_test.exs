defmodule Apiary.Processes.TypeTemplatesTest do
  # The default process of each workspace type: version 1 from the Qory harness's
  # default, the default of a later commit, an instance admin's saves and what refuses one, its entry in
  # the instance's trail, the copy a new workspace makes of the newest version, and the
  # type's name, summary and description, kept or from the copied template.
  #
  # Not async: a save keeps the type's advisory lock until the test's transaction ends.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures

  alias Apiary.{Organisations, Processes, Repo}
  alias Apiary.Artifacts.Type
  alias Apiary.Audit.Entry
  alias Apiary.Harnesses.Qory
  alias Apiary.Lingo.Domain.Example
  alias Apiary.QoryHarnessFixture
  alias Apiary.Processes.{TypeTemplate, TypeTemplates}

  @type_key "qory.software"
  @explore "st_r79kph11eg"

  defp default, do: Processes.default_document("software")

  defp renamed(document \\ default(), name) do
    [explore | rest] = document["stages"]
    %{document | "stages" => [%{explore | "name" => name} | rest]}
  end

  # A fresh instance admin, by a release command, with their organisation: their scope.
  defp instance_admin do
    %{scope: scope, user: user} = sign_up_fixture()
    {:ok, _} = Organisations.grant_instance_admin(user)
    scope
  end

  defp rows(type), do: Repo.all(from t in TypeTemplate, where: t.type == ^type)

  describe "newest/1" do
    test "is version 1, the Qory harness's default with no author, inserted once" do
      Repo.delete_all(from t in TypeTemplate, where: t.type == ^@type_key)

      assert %TypeTemplate{number: 1, release: 1, author: nil, based_on: nil} =
               first = TypeTemplates.newest(@type_key)

      assert first.document == default()
      assert TypeTemplates.newest(@type_key).id == first.id
      assert [_one] = rows(@type_key)
    end

    test "is nil for a key no type has, with no versions" do
      assert TypeTemplates.newest("qory.nothing") == nil
      assert TypeTemplates.versions("qory.nothing") == []
      assert TypeTemplates.version("qory.nothing", 1) == nil
      assert rows("qory.nothing") == []
    end

    test "a version of another process of the Qory harness is followed by the template's at main" do
      Repo.delete_all(from t in TypeTemplate, where: t.type == ^@type_key)

      {:ok, _earlier} =
        Repo.insert(%TypeTemplate{
          type: @type_key,
          number: 1,
          release: 1,
          document: renamed("Understand")
        })

      assert %TypeTemplate{
               number: 2,
               release: 2,
               author: nil,
               based_on: nil,
               name: nil,
               summary: nil,
               description: nil,
               document: document
             } = TypeTemplates.newest(@type_key)

      assert document == Qory.template(Qory.current(), "software-factory").process
      assert [2, 1] = Enum.map(TypeTemplates.versions(@type_key), & &1.number)
    end

    @tag needs: :workflow_model
    test "an instance admin's save keeps the Qory harness's template out" do
      Repo.delete_all(from t in TypeTemplate, where: t.type == ^@type_key)
      assert %{number: 1, release: 1} = TypeTemplates.newest(@type_key)

      # A version with no release is an instance admin's save.
      {:ok, saved} =
        Repo.insert(%TypeTemplate{type: @type_key, number: 2, document: renamed("Understand")})

      QoryHarnessFixture.serve!(QoryHarnessFixture.explore_named("Discover"))
      {:ok, commit} = Qory.read("main")

      assert TypeTemplates.newest(@type_key).id == saved.id
      assert TypeTemplates.newest(@type_key, commit).id == saved.id
      assert [_saved, _first] = rows(@type_key)
    end

    @tag needs: :workflow_model
    test "adds the template of a later commit while no instance admin has saved" do
      assert %{number: 1, release: 1} = TypeTemplates.newest(@type_key)

      QoryHarnessFixture.serve!(QoryHarnessFixture.explore_named("Discover"))
      {:ok, commit} = Qory.read("main")

      assert %TypeTemplate{number: 2, release: 2, author: nil, document: document} =
               TypeTemplates.newest(@type_key, commit)

      assert Processes.stage(document, @explore)["name"] == "Discover"
      assert document == default()
      assert TypeTemplates.newest(@type_key).number == 2

      {:ok, saved} =
        TypeTemplates.save(instance_admin(), @type_key, renamed("Understand"), based_on: 2)

      assert TypeTemplates.newest(@type_key).id == saved.id
      assert [3, 2, 1] = Enum.map(TypeTemplates.versions(@type_key), & &1.number)
    end
  end

  describe "a type with a template of another module" do
    setup do
      Repo.delete_all(from t in TypeTemplate, where: t.type == "qory.example")
      Example.put_template("example-factory")
    end

    test "has the process, the texts, the workflows and the types of that template" do
      QoryHarnessFixture.serve!(QoryHarnessFixture.with_example_template())
      {:ok, _commit} = Qory.read("main")

      example = TypeTemplates.newest("qory.example")
      assert Processes.stage(example.document, @explore)["name"] == "Listen"
      assert Processes.default_document("example") == example.document
      assert Processes.type_texts(example).name == "Example factory"

      assert %{name: "submission", base_view: :structured} in TypeTemplates.offered_types(
               example.type
             )

      software = TypeTemplates.newest(@type_key)
      assert Processes.stage(software.document, @explore)["name"] == "Explore"
      assert Processes.type_texts(software).name == "Software factory"

      # Its stack, `core`, lists no workflow.
      assert TypeTemplates.workflows("qory.example") == []
      assert TypeTemplates.workflow_names("qory.example") == %{}
      assert TypeTemplates.workflows(@type_key) == ["explore-a-ticket"]
      assert TypeTemplates.workflow_names(@type_key) == %{"explore-a-ticket" => "Analyze request"}
    end

    test "has no version while the commit does not have the module" do
      QoryHarnessFixture.serve!(QoryHarnessFixture.explore_named("Discover"))
      {:ok, _commit} = Qory.read("main")

      assert TypeTemplates.newest("qory.example") == nil
      assert Enum.map(TypeTemplates.list(), & &1.type) == [@type_key]
      assert Processes.type_text_defaults("qory.example").name == "Example"
    end
  end

  describe "list/0" do
    test "has every type with its name and newest version" do
      list = TypeTemplates.list()
      assert Enum.map(list, & &1.type) == ["qory.software", "qory.example"]

      assert %{name: "Software factory", newest: %TypeTemplate{number: 1, release: 1}} =
               Enum.find(list, &(&1.type == @type_key))
    end
  end

  describe "save/4" do
    @describetag needs: :workflow_model

    test "makes the newest version, with its author, and an entry in the instance's trail" do
      admin = instance_admin()
      document = renamed("Understand")

      assert {:ok, %TypeTemplate{} = version} =
               TypeTemplates.save(admin, @type_key, document, based_on: 1)

      assert %{number: 2, based_on: 1, release: nil, document: ^document} = version
      assert version.author.id == admin.user.id
      assert TypeTemplates.newest(@type_key).id == version.id
      assert [2, 1] = Enum.map(TypeTemplates.versions(@type_key), & &1.number)
      assert TypeTemplates.version(@type_key, 2).id == version.id
      assert ApiaryWeb.Access.instance_can?(admin, :"workspace_type.edit")

      instance = Apiary.Edition.instance_organisation_id()

      assert %Entry{organisation_id: ^instance, details: details} =
               Repo.one!(from e in Entry, where: e.action == "workspace_type.edit")

      assert %{"change" => "save", "type" => @type_key, "number" => 2, "based_on" => 1} =
               details
    end

    test "is stale when a version newer than the one it started from exists" do
      admin = instance_admin()
      first = TypeTemplates.newest(@type_key)

      assert {:ok, %{number: 2}} =
               TypeTemplates.save(admin, @type_key, renamed("Understand"), based_on: first)

      assert {:error, :stale} =
               TypeTemplates.save(admin, @type_key, renamed("Learn"), based_on: first)

      assert {:error, :stale} =
               TypeTemplates.save(admin, @type_key, renamed("Learn"), based_on: 7)

      assert {:ok, %{number: 3, based_on: 2}} =
               TypeTemplates.save(admin, @type_key, renamed("Learn"))
    end

    test "is not found to anyone outside the instance's organisation, and writes nothing" do
      %{scope: owner} = sign_up_fixture()
      before = rows(@type_key)

      assert {:error, :not_found} =
               TypeTemplates.save(owner, @type_key, renamed("Understand"), based_on: 1)

      assert {:error, :not_found} = TypeTemplates.save(nil, @type_key, renamed("Understand"))
      refute ApiaryWeb.Access.instance_can?(owner, :"workspace_type.edit")
      refute ApiaryWeb.Access.instance_can?(nil, :"workspace_type.edit")
      assert rows(@type_key) == before
      refute Repo.exists?(from e in Entry, where: e.action == "workspace_type.edit")
    end

    test "refuses a key no type has" do
      assert {:error, :unknown_type} =
               TypeTemplates.save(instance_admin(), "qory.nothing", default())
    end

    test "keeps a machine type key the instance does not have" do
      admin = instance_admin()
      document = Map.put(default(), "machine", "large")

      assert {:ok, %{number: 2} = version} = TypeTemplates.save(admin, @type_key, document)
      assert version.document["machine"] == "large"
    end

    test "refuses a gate that lists people, and keeps a gate of none" do
      admin = instance_admin()

      [explore | rest] = default()["stages"]

      named = %{
        explore
        | "gate" => %{"kind" => "person", "approvers" => %{"members" => [admin.user.id]}}
      }

      assert {:error, [%{path: "#/stages/0/gate/approvers", error: :named_approvers}]} =
               TypeTemplates.save(admin, @type_key, %{default() | "stages" => [named | rest]})

      v2 = %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{
            "id" => "pr_0000000002",
            "name" => "Fix",
            "start" => %{"member" => true},
            "stages" => [
              %{
                "id" => "st_00000000f1",
                "name" => "Fix",
                "sequence" => [],
                "gate" => %{"kind" => "none"}
              }
            ]
          },
          %{
            "id" => "pr_0000000001",
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => [named | rest]
          }
        ]
      }

      assert TypeTemplates.validate(v2) ==
               {:error,
                [
                  %{
                    path: "#/processes/1/stages/0/gate/approvers",
                    error: :named_approvers,
                    detail: nil
                  }
                ]}

      none = %{explore | "gate" => %{"kind" => "none"}}

      assert {:ok, %{number: 2}} =
               TypeTemplates.save(admin, @type_key, %{default() | "stages" => [none | rest]})
    end

    test "refuses what the schema refuses, and the newest version's document" do
      admin = instance_admin()

      assert {:error, errors} =
               TypeTemplates.save(admin, @type_key, %{default() | "schema" => "qory.process/v3"})

      assert Enum.any?(errors, &(&1.path == "#/schema" and &1.error == :schema))

      assert {:error, [%{path: "#", error: :unchanged}]} =
               TypeTemplates.save(admin, @type_key, default(), based_on: 1)

      assert [_one] = rows(@type_key)
    end

    test "gives a stage with no id a new one" do
      document = %{
        default()
        | "stages" =>
            default()["stages"] ++
              [
                %{
                  "name" => "Follow up",
                  "inputs" => [],
                  "sequence" => [],
                  "outputs" => [],
                  "gate" => %{"kind" => "none"}
                }
              ]
      }

      assert {:ok, %{document: %{"stages" => stages}}} =
               TypeTemplates.save(instance_admin(), @type_key, document)

      assert List.last(stages)["id"] =~ ~r/\Ast_[0-9a-hjkmnp-tv-z]{10}\z/
    end
  end

  describe "the texts" do
    @describetag needs: :workflow_model

    @summary "Agents change code in your repositories. Each ticket needs a repository."

    test "a copy of the Qory harness's default shows the template's texts" do
      version = TypeTemplates.newest(@type_key)
      assert %{name: nil, summary: nil, description: nil} = version

      assert %{name: "Software factory", summary: @summary, description: description} =
               Processes.type_texts(version)

      assert Processes.type_text_defaults(@type_key) ==
               Qory.texts(Qory.current(), "software-factory")

      assert description =~
               ~r/\AEach ticket comes from a work source, such as an issue tracker\..*connect\.\n\nYou connect: where work comes from, where changes go, and a model\.\z/s

      # Another domain's summary is its line, with no description.
      assert %{name: "Example", summary: "For the tests only.", description: nil} =
               Processes.type_texts(TypeTemplates.newest("qory.example"))
    end

    test "a save keeps the texts it is given, and a stored text wins" do
      admin = instance_admin()

      texts = %{
        name: "  Web shop factory  ",
        summary: "Agents change the Web shop's code.",
        description: "Agents work on the Web shop.\r\n\r\nDana approves each stage."
      }

      assert {:ok, version} = TypeTemplates.save(admin, @type_key, default(), texts: texts)

      assert %{
               number: 2,
               document: document,
               name: "Web shop factory",
               summary: "Agents change the Web shop's code.",
               description: "Agents work on the Web shop.\n\nDana approves each stage."
             } = version

      assert document == default()
      assert Processes.type_texts(version).name == "Web shop factory"
      assert Enum.find(TypeTemplates.list(), &(&1.type == @type_key)).name == "Web shop factory"

      # Without texts, the next save keeps the newest version's.
      assert {:ok, %{number: 3, name: "Web shop factory"}} =
               TypeTemplates.save(admin, @type_key, renamed("Understand"))

      assert [_entry, _other] =
               Repo.all(from e in Entry, where: e.action == "workspace_type.edit")
    end

    test "a blank text, or one the same as the code's, is kept as nil" do
      assert {:ok, %{name: nil, summary: nil, description: "Dana approves each stage."}} =
               TypeTemplates.save(instance_admin(), @type_key, default(),
                 texts: %{
                   name: "Software factory",
                   summary: " ",
                   description: "Dana approves each stage."
                 }
               )
    end

    test "the same document and texts as the newest version is unchanged" do
      texts = Processes.type_texts(TypeTemplates.newest(@type_key))

      assert {:error, [%{path: "#", error: :unchanged}]} =
               TypeTemplates.save(instance_admin(), @type_key, default(), texts: texts)
    end

    test "a text over its limit, in code points, is refused" do
      admin = instance_admin()
      # 60 characters of two code points each: 120 code points.
      accented = String.duplicate("e\u0301", 60)

      assert {:error, {:too_long, :name, 60}} =
               TypeTemplates.save(admin, @type_key, default(), texts: %{name: accented})

      assert {:error, {:too_long, :summary, 200}} =
               TypeTemplates.save(admin, @type_key, default(),
                 texts: %{summary: String.duplicate("a", 201)}
               )

      assert {:error, {:too_long, :description, 1200}} =
               TypeTemplates.save(admin, @type_key, default(),
                 texts: %{description: String.duplicate("a", 1201)}
               )

      assert {:ok, %{description: kept}} =
               TypeTemplates.save(admin, @type_key, default(),
                 texts: %{description: String.duplicate("a", 1200)}
               )

      assert String.length(kept) == 1200
    end

    test "a description over 80 words is refused" do
      admin = instance_admin()
      eighty = Enum.map_join(1..80, " ", fn _n -> "shop" end)

      assert {:error, {:too_many_words, :description, 80}} =
               TypeTemplates.save(admin, @type_key, default(),
                 texts: %{description: eighty <> "\n\nshop"}
               )

      assert {:ok, %{description: ^eighty}} =
               TypeTemplates.save(admin, @type_key, default(), texts: %{description: eighty})
    end
  end

  describe "a new workspace" do
    @describetag needs: :workflow_model

    test "copies the newest version and keeps its type and number; an earlier one keeps its copy" do
      admin = instance_admin()
      earlier = Processes.current(admin.workspace)
      assert %{"type" => @type_key, "version" => 1} = earlier.template

      {:ok, _version} = TypeTemplates.save(admin, @type_key, renamed("Understand"), based_on: 1)

      # A sign-up creates its organisation's first workspace, which copies the newest version.
      %{workspace: workspace} = sign_up_fixture()

      copy = Processes.current(workspace)
      assert %{"type" => @type_key, "version" => 2} = copy.template
      assert Processes.stage(copy, @explore)["name"] == "Understand"
      assert Processes.template(Apiary.Lingo.Domain.Software)["version"] == 2

      assert Processes.stage(Processes.current(admin.workspace), @explore)["name"] == "Explore"
    end
  end

  describe "workflows/1 and artifact_types/0" do
    test "are the Qory harness's workflows and the twelve standard types" do
      assert TypeTemplates.workflows("qory.software") == ["explore-a-ticket"]

      assert TypeTemplates.workflows("qory.software") ==
               Qory.workflows(Qory.current(), "software")

      assert length(TypeTemplates.artifact_types()) == 12
      assert %{name: "review-comments", base_view: :structured} in TypeTemplates.artifact_types()
      assert %{name: "verification", base_view: :structured} in TypeTemplates.artifact_types()
      assert %{name: "proposal", base_view: :document} in TypeTemplates.artifact_types()
    end

    test "the standard types contain walkthrough, a document, and no explainer" do
      assert %{name: "walkthrough", base_view: :document} in TypeTemplates.artifact_types()
      refute Enum.any?(TypeTemplates.artifact_types(), &(&1.name == "explainer"))

      assert %{base_view: :document, size_limit: 1_048_576, max_files: 1} =
               Enum.find(Type.standard(), &(&1.name == "walkthrough"))

      assert "walkthrough" in Type.standard_names()
      refute "explainer" in Type.standard_names()
    end
  end

  describe "offered_types/1" do
    test "the template's type offers the standard types and the template's custom types" do
      template = Qory.template(Qory.current(), "software-factory")

      assert %{name: "submission", base_view: :structured} in TypeTemplates.offered_types(
               template.type
             )

      assert TypeTemplates.offered_types(template.type) ==
               TypeTemplates.artifact_types(template.artifact_types)
    end

    test "another type offers the standard types alone" do
      assert TypeTemplates.offered_types("qory.example") == TypeTemplates.artifact_types()
    end
  end

  describe "artifact_types/1" do
    test "is the standard types for a template with no list" do
      assert TypeTemplates.artifact_types(nil) == TypeTemplates.artifact_types()
    end

    test "adds a template's custom types, each with its base view, to the standard types" do
      listed = [
        %{"name" => "screenshot"},
        %{
          "name" => "reply-draft",
          "base_view" => "document",
          "size_limit" => 1,
          "max_files" => 1
        },
        %{
          "name" => "customer-facts",
          "base_view" => "structured",
          "size_limit" => 1,
          "max_files" => 1,
          "json_schema" => %{}
        }
      ]

      assert TypeTemplates.artifact_types(listed) ==
               TypeTemplates.artifact_types() ++
                 [
                   %{name: "reply-draft", base_view: :document},
                   %{name: "customer-facts", base_view: :structured}
                 ]
    end

    test "is the standard types for an empty list or a list of names alone" do
      assert TypeTemplates.artifact_types([]) == TypeTemplates.artifact_types()

      assert TypeTemplates.artifact_types([%{"name" => "mockup"}]) ==
               TypeTemplates.artifact_types()
    end
  end
end

defmodule Apiary.Processes.TypeTemplatesFeatureOffTest do
  # Without the feature `workflow_model`, nobody saves a type's process.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures

  alias Apiary.{Organisations, Processes}
  alias Apiary.Processes.TypeTemplates

  @tag with_features: [:observability]
  test "an instance admin's save is not found" do
    %{scope: scope, user: user} = sign_up_fixture()
    {:ok, _} = Organisations.grant_instance_admin(user)

    refute ApiaryWeb.Access.instance_can?(scope, :"workspace_type.edit")

    assert {:error, :not_found} =
             TypeTemplates.save(scope, "qory.software", Processes.default_document("software"))
  end
end
