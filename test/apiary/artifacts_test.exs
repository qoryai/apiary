defmodule Apiary.ArtifactsTest do
  # Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes}
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Store, Type, Version}
  alias Apiary.ArtifactStoreHook
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Organisations.Workspace
  alias Apiary.WorkItems.WorkItem

  @moduletag :tmp_dir
  @moduletag needs: :workflow_model

  defmodule CommitRaises do
    # The volume store, with a `commit/1` that raises, as a store whose write fails with
    # an exception.
    @moduledoc false
    @behaviour Apiary.Artifacts.Store

    alias Apiary.Artifacts.Store.Volume

    @impl true
    defdelegate stage(source, limit), to: Volume
    @impl true
    def commit(_staged), do: raise("the store failed")
    @impl true
    defdelegate discard(staged), to: Volume
    @impl true
    defdelegate open(store_key), to: Volume
  end

  defmodule CopyRemoved do
    # The volume store, with a `commit/1` that finds its staged copy removed, as a copy
    # removed from the root before its push commits.
    @moduledoc false
    @behaviour Apiary.Artifacts.Store

    alias Apiary.Artifacts.Store.Volume

    @impl true
    defdelegate stage(source, limit), to: Volume
    @impl true
    def commit(staged) do
      File.rm!(staged.path)
      Volume.commit(staged)
    end

    @impl true
    defdelegate discard(staged), to: Volume
    @impl true
    defdelegate open(store_key), to: Volume
  end

  # Sets `CommitRaises` as the store for this test.
  defp commit_raises, do: store!(CommitRaises)

  # Sets `adapter` as the store for this test.
  defp store!(adapter) do
    previous = Application.get_env(:apiary, Store)
    Application.put_env(:apiary, Store, adapter: adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:apiary, Store, previous),
        else: Application.delete_env(:apiary, Store)
    end)
  end

  setup %{tmp_dir: tmp_dir} do
    root = Path.join(tmp_dir, "store")
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, root)
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    scope = without_template_types(scope_fixture())
    work_item = work_item_fixture(scope)
    # A live run: a run that ended pushes nothing.
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)
    %{root: root, scope: scope, work_item: work_item, run: run}
  end

  # A sign-up's workspace has the Qory template's types. These tests start from a workspace
  # with no list and no custom type, as one made before the template listed types.
  defp without_template_types(%{workspace: %{id: id}} = scope) do
    Repo.delete_all(from t in Type, where: t.workspace_id == ^id)
    Repo.update_all(from(w in Workspace, where: w.id == ^id), set: [shown_standard_types: nil])
    %{scope | workspace: Repo.get!(Workspace, id)}
  end

  # The audit entries of a change of a type, but the one of the sign-up's custom type.
  defp type_entries do
    Repo.all(from e in Entry, where: e.action == "artifact_type.edit")
    |> Enum.reject(&(&1.details["type"] == "submission"))
  end

  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>
  @gif "GIF89a" <> <<1, 0, 1, 0, 0, 0, 0>>
  @mp4 <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>
  @webm <<0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0x82, 0x84, "webm">>
  @svg ~s(<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><rect width="1" height="1"/></svg>)

  defp file(filename, bytes, content_type \\ "application/octet-stream"),
    do: %{filename: filename, content_type: content_type, binary: bytes}

  defp doc(filename \\ "notes.md", text \\ "# Notes\n\nThe gift card field."),
    do: file(filename, text, "text/markdown")

  defp json(filename, value), do: file(filename, Jason.encode!(value), "application/json")

  defp criteria,
    do:
      Apiary.StagesFixtures.json_file(
        "acceptance-criteria",
        Apiary.StagesFixtures.criteria_document()
      )

  defp proposal, do: doc("proposal.md", "## What this is\n\nGift cards at the checkout.")

  defp stored_paths(root) do
    case File.ls(root) do
      {:ok, _names} -> Path.wildcard(Path.join(root, "*/*/*"))
      {:error, :enoent} -> []
    end
  end

  defp staging_files(root), do: Path.wildcard(Path.join(root, ".staging-*"), match_dot: true)

  defp count(schema), do: Repo.aggregate(schema, :count)

  # The stored copy of the version's one file removed, as a store that lost it.
  defp unreadable!(%Version{files: [file]}) do
    {:ok, path} = Artifacts.open_file(file)
    File.rm!(path)
  end

  describe "types/1 and type/2" do
    test "list the twelve standard types first, then the workspace's custom types by name", %{
      scope: scope
    } do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-findings",
          "base_view" => "document"
        })

      names = Enum.map(Artifacts.types(scope.workspace), & &1.name)

      assert names ==
               ~w(acceptance-criteria walkthrough decision-record mockup screenshot demo-video
                  proposal questions review-comments verdict verification change-description
                  demo-findings)
    end

    test "have the base views and dedicated views of the workflow model", %{scope: scope} do
      types = Map.new(Artifacts.types(scope.workspace), &{&1.name, &1})

      for name <- ~w(walkthrough decision-record proposal change-description),
          do: assert(types[name].base_view == :document)

      for name <- ~w(acceptance-criteria verification) do
        assert types[name].base_view == :structured
        assert types[name].view == nil
        assert types[name].max_files == 1
        assert types[name].size_limit == 1_048_576
      end

      assert types["proposal"].max_files == 10
      assert types["proposal"].size_limit == 5 * 1_048_576

      assert types["mockup"].base_view == :image
      assert types["screenshot"].base_view == :image
      assert types["demo-video"].base_view == :video

      for name <- ~w(questions verdict) do
        assert types[name].base_view == :structured
        assert types[name].view == String.to_existing_atom(name)
        assert types[name].max_files == 1
      end

      assert Enum.all?(Type.standard(), & &1.standard)
    end

    test "find a type by name, and nothing for a name no type has", %{scope: scope} do
      assert %Type{name: "verdict", standard: true} = Artifacts.type(scope.workspace, "verdict")
      assert Artifacts.type(scope.workspace, "demo-findings") == nil
      assert Artifacts.type(scope.workspace, "Not A Name") == nil
      assert Artifacts.type(scope.workspace, 12) == nil
    end

    test "never return a custom type of another organisation's workspace", %{scope: scope} do
      other = scope_fixture()

      {:ok, _type} =
        Artifacts.create_type(other, other.workspace, %{"name" => "bids", "base_view" => "file"})

      assert Artifacts.type(scope.workspace, "bids") == nil
      refute "bids" in Enum.map(Artifacts.types(scope.workspace), & &1.name)
    end
  end

  # Sets the workspace's list in the database, for a list `switch_type/4` would not write.
  defp show!(%{id: id}, names) do
    {1, _rows} =
      Repo.update_all(from(w in Workspace, where: w.id == ^id),
        set: [shown_standard_types: names]
      )
  end

  defp names(types), do: Enum.map(types, & &1.name)

  describe "a workspace's shown standard types" do
    setup %{scope: scope} do
      {:ok, type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-findings",
          "base_view" => "document"
        })

      %{custom: type}
    end

    test "with no list, every standard type is shown, marked as shown", %{scope: scope} do
      assert names(Artifacts.types(scope.workspace)) ==
               Type.standard_names() ++ ["demo-findings"]

      assert names(Artifacts.all_types(scope.workspace)) ==
               Type.standard_names() ++ ["demo-findings"]

      assert Enum.all?(Artifacts.all_types(scope.workspace), & &1.shown)
      assert %Type{name: "mockup"} = Artifacts.type(scope.workspace, "mockup")
    end

    test "with a list, only its types and the always-on types are shown", %{scope: scope} do
      show!(scope.workspace, ["mockup", "screenshot"])

      assert names(Artifacts.types(scope.workspace)) ==
               ~w(mockup screenshot proposal questions review-comments verdict
                  change-description demo-findings)

      assert %Type{name: "mockup"} = Artifacts.type(scope.workspace, "mockup")
      assert Artifacts.type(scope.workspace, "walkthrough") == nil
    end

    test "an empty list keeps the always-on types and the custom types", %{scope: scope} do
      show!(scope.workspace, [])

      assert names(Artifacts.types(scope.workspace)) ==
               ~w(proposal questions review-comments verdict change-description demo-findings)

      for name <- Type.always_on() do
        assert %Type{name: ^name, standard: true} = Artifacts.type(scope.workspace, name)
      end

      assert %Type{name: "demo-findings"} = Artifacts.type(scope.workspace, "demo-findings")
    end

    test "all_types/1 lists every type, with whether each standard type is shown", %{
      scope: scope
    } do
      show!(scope.workspace, ["mockup"])
      types = Artifacts.all_types(scope.workspace)

      assert names(types) == Type.standard_names() ++ ["demo-findings"]

      assert for(%Type{standard: true, shown: true, name: name} <- types, do: name) ==
               ~w(mockup proposal questions review-comments verdict change-description)
    end

    test "are read by the workspace's id, whatever the struct has", %{scope: scope} do
      unset = %Workspace{id: scope.workspace.id, organisation_id: scope.organisation.id}
      older = Repo.get!(Workspace, scope.workspace.id)
      assert older.shown_standard_types == nil

      show!(scope.workspace, ["mockup"])

      for workspace <- [unset, older] do
        assert workspace.shown_standard_types == nil
        assert Artifacts.type(workspace, "walkthrough") == nil
        refute "walkthrough" in names(Artifacts.types(workspace))

        assert %Type{name: "walkthrough", shown: false} =
                 Enum.find(Artifacts.all_types(workspace), &(&1.name == "walkthrough"))
      end
    end

    test "an always-on type or a custom type reads no list", %{scope: scope} do
      show!(scope.workspace, [])
      handler = "shown-types-#{System.unique_integer()}"
      parent = self()

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == parent, do: send(parent, {:query, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert %Type{} = Artifacts.type(scope.workspace, "verdict")
      assert %Type{} = Artifacts.type(scope.workspace, "demo-findings")
      refute_received {:query, "SELECT w0.\"shown_standard_types\"" <> _rest}

      assert Artifacts.type(scope.workspace, "walkthrough") == nil
      assert_received {:query, "SELECT w0.\"shown_standard_types\"" <> _rest}
    end

    test "a push of a hidden type is refused, and writes no row", ctx do
      show!(ctx.scope.workspace, ["mockup"])

      assert {:error, {:unknown_type, "walkthrough"}} =
               Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])

      assert count(Artifact) == 0
      assert count(Version) == 0
      assert stored_paths(ctx.root) == []
    end

    test "a type hidden between the push's read and its lock is refused, with no row", ctx do
      ArtifactStoreHook.on_stage(fn -> show!(ctx.scope.workspace, ["mockup"]) end)

      assert {:error, {:unknown_type, "walkthrough"}} =
               Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])

      assert count(Artifact) == 0
      assert count(Version) == 0
      assert stored_paths(ctx.root) == []
      assert staging_files(ctx.root) == []
    end

    test "a push goes on when the list changes before the lock and still has the type", ctx do
      show!(ctx.scope.workspace, ["walkthrough"])
      ArtifactStoreHook.on_stage(fn -> show!(ctx.scope.workspace, ["walkthrough", "mockup"]) end)

      assert {:ok, %Version{}} =
               Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])

      assert Repo.get!(Workspace, ctx.scope.workspace.id).shown_standard_types ==
               ["walkthrough", "mockup"]
    end

    test "a push of an always-on type or a custom type does not depend on the list", ctx do
      show!(ctx.scope.workspace, [])

      assert {:ok, %Version{}} =
               Artifacts.push({:run, ctx.run}, ctx.work_item, "verdict", [
                 json("verdict.json", %{"verdict" => "passed"})
               ])

      assert {:ok, %Version{}} =
               Artifacts.push({:run, ctx.run}, ctx.work_item, "demo-findings", [doc()])
    end

    test "the Exists check is false for a hidden type", ctx do
      stage = "st_aaaaaaaaaa"

      {:ok, _version} =
        Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()], stage_id: stage)

      assert Artifacts.exists?(ctx.work_item, stage, "walkthrough")

      show!(ctx.scope.workspace, ["mockup"])
      refute Artifacts.exists?(ctx.work_item, stage, "walkthrough")
    end
  end

  describe "create_type/3" do
    @tag with_features: Apiary.Features.all() -- [:workflow_model]
    test "is not found with workflow_model off", %{scope: scope} do
      assert {:error, :not_found} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "demo-findings",
                 "base_view" => "document"
               })

      assert Artifacts.type(scope.workspace, "demo-findings") == nil
    end

    test "makes a custom type with the base view's defaults and an audit entry", %{scope: scope} do
      assert {:ok, %Type{} = type} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "demo-findings",
                 "base_view" => "document"
               })

      assert type.public_id =~ ~r/\Aat_[0-9a-hjkmnp-tv-z]{16}\z/
      assert type.size_limit == 1_048_576
      assert type.max_files == 1
      refute type.standard

      assert [%Entry{details: %{"change" => "create", "type" => "demo-findings"}}] =
               type_entries()
    end

    test "takes a name with a letter first, and the database check refuses another",
         %{scope: scope} do
      refused = ["2fa-check", "a--b", "a-", "a" <> String.duplicate("b", 64)]

      for name <- ["demo-findings", "a1"] do
        assert {:ok, %Type{name: ^name}} =
                 Artifacts.create_type(scope, scope.workspace, %{
                   "name" => name,
                   "base_view" => "document"
                 })
      end

      for name <- refused do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Artifacts.create_type(scope, scope.workspace, %{
                   "name" => name,
                   "base_view" => "document"
                 })

        assert {_message, [validation: :format]} = changeset.errors[:name], name
      end

      type = Artifacts.type(scope.workspace, "a1")

      for name <- refused do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 type
                 |> Ecto.Changeset.change(name: name)
                 |> Ecto.Changeset.check_constraint(:name, name: :artifact_types_name_check)
                 |> Repo.update()

        assert {_message, [constraint: :check, constraint_name: "artifact_types_name_check"]} =
                 changeset.errors[:name],
               name
      end
    end

    test "stores withdrawable true for a form payload that sets false", %{scope: scope} do
      for {name, payload} <- [
            {"bids-a", %{"name" => "bids-a", "base_view" => "file", "withdrawable" => false}},
            {"bids-b", %{"name" => "bids-b", "base_view" => "file", "withdrawable" => "false"}},
            {"bids-c", %{name: "bids-c", base_view: "file", withdrawable: false}}
          ] do
        assert {:ok, %Type{name: ^name, withdrawable: true}} =
                 Artifacts.create_type(scope, scope.workspace, payload)

        assert %Type{withdrawable: true} = Artifacts.type(scope.workspace, name)
      end
    end

    test "takes a schema that refers to the primitives of the harness, not a missing name",
         %{scope: scope} do
      primitives = "https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/"

      schema = fn name ->
        %{"type" => "object", "properties" => %{"target" => %{"$ref" => primitives <> name}}}
      end

      assert {:ok, %Type{}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "demo-change",
                 "base_view" => "structured",
                 "json_schema" => schema.("reference")
               })

      assert {:error, %Ecto.Changeset{} = changeset} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "demo-change-two",
                 "base_view" => "structured",
                 "json_schema" => schema.("no-such-name")
               })

      assert {"is not a schema Qory Apiary takes", [validation: :unbuildable]} =
               changeset.errors[:json_schema]
    end

    test "refuses a schema that refers to another remote address, at a create and an update",
         %{scope: scope} do
      other = %{
        "type" => "object",
        "properties" => %{
          "target" => %{"$ref" => "https://example.com/other.schema.json#/$defs/x"}
        }
      }

      assert {:error, %Ecto.Changeset{} = changeset} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "demo-change",
                 "base_view" => "structured",
                 "json_schema" => other
               })

      assert {"is not a schema Qory Apiary takes", [validation: :unbuildable]} =
               changeset.errors[:json_schema]

      {:ok, type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-change",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      assert {:error, %Ecto.Changeset{} = changeset} =
               Artifacts.update_type(scope, type, %{"json_schema" => other})

      assert {"is not a schema Qory Apiary takes", [validation: :unbuildable]} =
               changeset.errors[:json_schema]
    end

    test "takes a structured type's schema as a map or as JSON text", %{scope: scope} do
      schema = %{"type" => "object", "properties" => %{"bid" => %{"type" => "number"}}}

      assert {:ok, %Type{json_schema: ^schema}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "structured",
                 "json_schema" => schema
               })

      assert {:ok, %Type{json_schema: ^schema}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids-two",
                 "base_view" => "structured",
                 "json_schema" => Jason.encode!(schema)
               })
    end

    test "refuses a member, who may not edit the types", %{scope: scope} do
      member = member_fixture(scope)

      assert {:error, :forbidden} =
               Artifacts.create_type(member.scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "file"
               })
    end

    test "refuses another organisation's workspace", %{scope: scope} do
      other = scope_fixture()

      assert {:error, :not_found} =
               Artifacts.create_type(scope, other.workspace, %{
                 "name" => "bids",
                 "base_view" => "file"
               })
    end

    test "refuses a standard name, a name of the wrong form and a name twice", %{scope: scope} do
      for name <- [
            "verdict",
            "Bids",
            "bids_2",
            "-bids",
            "bids-",
            "a--b",
            String.duplicate("a", 65)
          ] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Artifacts.create_type(scope, scope.workspace, %{
                   "name" => name,
                   "base_view" => "file"
                 })

        assert changeset.errors[:name], "#{inspect(name)} is taken"
      end

      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{"name" => "bids", "base_view" => "file"})

      assert {:error, %Ecto.Changeset{errors: [name: _error]}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "file"
               })
    end

    test "refuses limits past the base view's bounds", %{scope: scope} do
      attrs = %{"name" => "bids", "base_view" => "document"}

      assert {:error, %{errors: [size_limit: _error]}} =
               Artifacts.create_type(
                 scope,
                 scope.workspace,
                 Map.put(attrs, "size_limit", 10_485_761)
               )

      assert {:error, %{errors: [max_files: _error]}} =
               Artifacts.create_type(scope, scope.workspace, Map.put(attrs, "max_files", 21))

      assert {:error, %{errors: [max_files: _error]}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "structured",
                 "json_schema" => %{"type" => "object"},
                 "max_files" => 2
               })
    end

    test "keeps a schema for a structured type alone", %{scope: scope} do
      assert {:error, %{errors: [json_schema: _error]}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "structured"
               })

      assert {:error, %{errors: [json_schema: _error]}} =
               Artifacts.create_type(scope, scope.workspace, %{
                 "name" => "bids",
                 "base_view" => "file",
                 "json_schema" => %{"type" => "object"}
               })
    end

    test "refuses a schema JSV cannot build, or that is over the bounds", %{scope: scope} do
      for schema <- [
            %{"type" => 5},
            %{"pattern" => "("},
            %{"enum" => Enum.to_list(1..1025)},
            "not JSON",
            [1, 2]
          ] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Artifacts.create_type(scope, scope.workspace, %{
                   "name" => "bids",
                   "base_view" => "structured",
                   "json_schema" => schema
                 })

        assert changeset.errors[:json_schema], "#{inspect(schema)} is taken"
      end
    end
  end

  describe "update_type/3 and delete_type/2" do
    setup %{scope: scope} do
      {:ok, type} =
        Artifacts.create_type(scope, scope.workspace, %{"name" => "bids", "base_view" => "file"})

      %{type: type}
    end

    test "change the limits and keep the name and base view", %{scope: scope, type: type} do
      assert {:ok, updated} =
               Artifacts.update_type(scope, type, %{
                 "size_limit" => 2048,
                 "max_files" => 3,
                 "name" => "other",
                 "base_view" => "image"
               })

      assert {updated.size_limit, updated.max_files, updated.name, updated.base_view} ==
               {2048, 3, "bids", :file}
    end

    test "refuse a member", %{scope: scope, type: type} do
      member = member_fixture(scope)
      assert {:error, :forbidden} = Artifacts.update_type(member.scope, type, %{"max_files" => 2})
      assert {:error, :forbidden} = Artifacts.delete_type(member.scope, type)
    end

    test "delete a type no artifact has", %{scope: scope, type: type} do
      assert {:ok, _deleted} = Artifacts.delete_type(scope, type)
      assert Artifacts.type(scope.workspace, "bids") == nil
      assert {:error, :not_found} = Artifacts.delete_type(scope, type)
    end

    test "refuse to delete a type an artifact has",
         %{scope: scope, type: type, run: run} = context do
      {:ok, _version} =
        Artifacts.push({:run, run}, context.work_item, "bids", [file("bids.csv", "a,b")])

      assert {:error, :in_use} = Artifacts.delete_type(scope, type)
    end
  end

  describe "switch_type/4" do
    # The default process with `type` among the outputs, or the inputs, of its first stage.
    defp with_type(type, key \\ "outputs") do
      document = Processes.default_document("software")
      [first | rest] = document["stages"]
      first = Map.update!(first, key, &(&1 ++ [%{"type" => type, "required" => true}]))
      %{document | "stages" => [first | rest]}
    end

    # A past version that has `type`.
    defp past_version(scope, type) do
      {:ok, version} = Processes.save(scope, scope.workspace, with_type(type))

      {:ok, _current} =
        Processes.save(scope, scope.workspace, Processes.default_document("software"))

      Repo.reload!(version)
    end

    defp stored(scope), do: Repo.get!(Workspace, scope.workspace.id).shown_standard_types

    defp switches, do: type_entries()

    test "off stores the other names that can be hidden, in the standard order", ctx do
      assert {:ok, %Type{name: "mockup", shown: false}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", false)

      assert stored(ctx.scope) ==
               ~w(acceptance-criteria walkthrough decision-record screenshot demo-video verification)

      assert Artifacts.type(ctx.scope.workspace, "mockup") == nil
      refute "mockup" in names(Artifacts.types(ctx.scope.workspace))
      refute Enum.find(Artifacts.all_types(ctx.scope.workspace), &(&1.name == "mockup")).shown
    end

    test "on adds the name back in the standard order", ctx do
      show!(ctx.scope.workspace, ~w(acceptance-criteria screenshot))

      assert {:ok, %Type{name: "mockup", shown: true}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", true)

      assert stored(ctx.scope) == ~w(acceptance-criteria mockup screenshot)
      assert %Type{name: "mockup"} = Artifacts.type(ctx.scope.workspace, "mockup")
    end

    test "a name of no standard type in the list, such as change, is ignored and dropped",
         ctx do
      show!(ctx.scope.workspace, ~w(acceptance-criteria change))

      assert names(Artifacts.types(ctx.scope.workspace)) ==
               ~w(acceptance-criteria proposal questions review-comments verdict change-description)

      assert Artifacts.type(ctx.scope.workspace, "change") == nil

      assert {:ok, %Type{name: "mockup", shown: true}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", true)

      assert stored(ctx.scope) == ~w(acceptance-criteria mockup)
    end

    test "stores no always-on name", ctx do
      show!(ctx.scope.workspace, ~w(mockup verdict))

      assert {:ok, %Type{}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", true)

      assert stored(ctx.scope) == ~w(walkthrough mockup)
    end

    test "a repeat of the state writes no row and no audit entry", ctx do
      before = Repo.get!(Workspace, ctx.scope.workspace.id)

      assert {:ok, %Type{shown: true}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", true)

      assert Repo.get!(Workspace, ctx.scope.workspace.id) == before

      {:ok, _version} = Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])
      show!(ctx.scope.workspace, ["mockup"])

      assert {:ok, %Type{shown: false}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)

      assert stored(ctx.scope) == ["mockup"]
      assert switches() == []
    end

    test "writes an audit entry for each change, about the workspace", ctx do
      {:ok, _type} = Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", false)
      {:ok, _type} = Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", true)

      assert [
               %Entry{details: %{"change" => "hide", "type" => "mockup"}} = hidden,
               %Entry{details: %{"change" => "show", "type" => "mockup"}}
             ] = Enum.sort_by(switches(), & &1.details["change"])

      assert hidden.workspace_id == ctx.scope.workspace.id
    end

    test "fails for a type an artifact of the workspace has", ctx do
      {:ok, _version} = Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])

      assert {:error, :has_artifacts} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)

      assert stored(ctx.scope) == nil
      assert switches() == []
    end

    test "checks the artifacts before the current process", ctx do
      {:ok, _version} = Artifacts.push({:run, ctx.run}, ctx.work_item, "walkthrough", [doc()])
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"))

      assert {:error, :has_artifacts} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "fails for a type a stage of the current process has", ctx do
      for {key, type} <- [{"outputs", "walkthrough"}, {"inputs", "mockup"}] do
        {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type(type, key))

        assert {:error, :current_process} =
                 Artifacts.switch_type(ctx.scope, ctx.scope.workspace, type, false)
      end

      assert stored(ctx.scope) == nil
    end

    test "in a v2 file, fails for a type a stage of one of its processes has", ctx do
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"))
      Apiary.StagesFixtures.fix_process_fixture(ctx.scope.workspace)

      assert {:error, :current_process} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "checks the current process before the versions in use", ctx do
      {:ok, _trial} =
        Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"), trial: true)

      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"))

      assert {:error, :current_process} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "fails for a type of a trial version", ctx do
      {:ok, _trial} =
        Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"), trial: true)

      assert {:error, :version_in_use} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "a past version no run is on does not count", ctx do
      past_version(ctx.scope, "walkthrough")

      assert {:ok, %Type{shown: false}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    # A run of the work item's take in, in `state`, on `version`.
    defp run_on!(work_item, version, state) do
      %{dispatch_run: run} = explore_run_fixture(work_item, state: state)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [process_version_id: version.id]
        )

      run
    end

    test "a closed work item counts only while a run on its version has not ended", ctx do
      version = past_version(ctx.scope, "walkthrough")

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [state: :closed, closed_at: DateTime.utc_now()]
        )

      run = run_on!(ctx.work_item, version, :handed_over)

      assert {:error, :version_in_use} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [state: :ended, end_cause: :run_ended]
        )

      assert {:ok, %Type{shown: false}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "fails for a type of a past version that a claimed run is on", ctx do
      run_on!(ctx.work_item, past_version(ctx.scope, "walkthrough"), :claimed)

      assert {:error, :version_in_use} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "a type in use can be switched off once nothing uses it", ctx do
      {:ok, trial} =
        Processes.save(ctx.scope, ctx.scope.workspace, with_type("walkthrough"), trial: true)

      assert {:error, :version_in_use} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)

      {:ok, _dropped} = Processes.drop_trial(ctx.scope, trial)

      assert {:ok, %Type{shown: false}} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "walkthrough", false)
    end

    test "an always-on type has no switch", ctx do
      for name <- ~w(proposal questions verdict), on? <- [true, false] do
        assert {:error, :always_on} =
                 Artifacts.switch_type(ctx.scope, ctx.scope.workspace, name, on?)
      end

      assert stored(ctx.scope) == nil
    end

    test "a name that is no standard type is not found", ctx do
      {:ok, _type} =
        Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
          "name" => "bids",
          "base_view" => "file"
        })

      for name <- ["bids", "no-such-type", 12, nil] do
        assert {:error, :not_found} =
                 Artifacts.switch_type(ctx.scope, ctx.scope.workspace, name, false)
      end
    end

    test "fails for a member and works for an admin", ctx do
      member = member_fixture(ctx.scope)
      admin = member_fixture(ctx.scope, :admin)

      assert {:error, :forbidden} =
               Artifacts.switch_type(member.scope, ctx.scope.workspace, "mockup", false)

      assert {:ok, %Type{}} =
               Artifacts.switch_type(admin.scope, ctx.scope.workspace, "mockup", false)
    end

    test "fails for a member with an always-on name too", ctx do
      member = member_fixture(ctx.scope)

      assert {:error, :forbidden} =
               Artifacts.switch_type(member.scope, ctx.scope.workspace, "verdict", false)
    end

    test "is not found for a workspace other than the scope's", ctx do
      other = without_template_types(scope_fixture())

      assert {:error, :not_found} =
               Artifacts.switch_type(ctx.scope, other.workspace, "mockup", false)

      assert Repo.get!(Workspace, other.workspace.id).shown_standard_types == nil
    end

    @tag with_features: Apiary.Features.all() -- [:workflow_model]
    test "is not found with workflow_model off", ctx do
      assert {:error, :not_found} =
               Artifacts.switch_type(ctx.scope, ctx.scope.workspace, "mockup", false)

      assert stored(ctx.scope) == nil
    end
  end

  # A question `id` the run of the queue `run` asks, open, as a run pushes it: `asked.run`
  # the number of its registered run.
  defp asked(run, id, text) do
    number = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id).number

    %{
      "id" => id,
      "question" => text,
      "options" => [],
      "state" => "open",
      "about" => %{"work_item" => true},
      "asked" => %{"run" => number, "at" => "2026-11-04T10:00:00Z"}
    }
  end

  describe "push/5 by a run" do
    test "stores version 1 with the content type the bytes show",
         %{run: run, root: root} = context do
      assert {:ok, %Version{} = version} =
               Artifacts.push({:run, run}, context.work_item, "screenshot", [
                 file("checkout.png", @gif, "image/png")
               ])

      assert version.number == 1
      assert version.writer == :run
      assert version.run_id == run.id
      assert version.user_id == nil
      assert version.public_id =~ ~r/\Aav_[0-9a-hjkmnp-tv-z]{16}\z/
      assert %Artifact{type: "screenshot", name: "main"} = version.artifact
      assert version.artifact.public_id =~ ~r/\Aaf_[0-9a-hjkmnp-tv-z]{16}\z/

      sha256 = Base.encode16(:crypto.hash(:sha256, @gif), case: :lower)

      assert [
               %ArtifactFile{
                 filename: "checkout.png",
                 content_type: "image/gif",
                 size: 13,
                 sha256: ^sha256,
                 store_key: ^sha256
               }
             ] = version.files

      <<a::binary-size(2), b::binary-size(2), _rest::binary>> = sha256
      assert stored_paths(root) == [Path.join([root, a, b, sha256])]
      assert File.read!(Path.join([root, a, b, sha256])) == @gif
      assert staging_files(root) == []
    end

    test "numbers the versions of an artifact 1, 2, 3 and keeps names apart", context do
      %{run: run, work_item: work_item} = context

      for n <- 1..3 do
        assert {:ok, %Version{number: ^n}} =
                 Artifacts.push({:run, run}, work_item, "walkthrough", [doc("v#{n}.md")])
      end

      assert {:ok, %Version{number: 1}} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [doc()], name: "design")

      assert %Version{number: 3, files: [%{filename: "v3.md"}]} =
               Artifacts.newest(work_item, "walkthrough")

      assert %Version{number: 1} = Artifacts.newest(work_item, "walkthrough", "design")
      assert Artifacts.newest(work_item, "mockup") == nil

      assert [%Artifact{name: "design"}, %Artifact{name: "main", versions: versions} = main] =
               Artifacts.list(work_item)

      assert Enum.map(versions, & &1.number) == [3, 2, 1]
      assert Enum.map(Artifacts.versions(main), & &1.number) == [3, 2, 1]
    end

    test "keeps the same content once in the store", %{run: run, root: root} = context do
      {:ok, one} = Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc("a.md")])

      {:ok, two} =
        Artifacts.push({:run, run}, context.work_item, "decision-record", [doc("b.md")])

      assert hd(one.files).store_key == hd(two.files).store_key
      assert length(stored_paths(root)) == 1
    end

    test "stores the stage and the note, the note trimmed", %{run: run} = context do
      assert {:ok, version} =
               Artifacts.push(
                 {:run, run},
                 context.work_item,
                 "verdict",
                 [json("verdict.json", %{"verdict" => "passed"})],
                 stage_id: "st_0123456789",
                 note: "  Round 2\r\nof 3  "
               )

      assert {version.stage_id, version.note, version.artifact.stage_id} ==
               {"st_0123456789", "Round 2\nof 3", "st_0123456789"}

      assert {:ok, %Version{note: nil}} =
               Artifacts.push(
                 {:run, run},
                 context.work_item,
                 "verdict",
                 [json("v.json", %{"verdict" => "passed"})],
                 note: " "
               )
    end

    test "writes no audit entry", %{run: run} = context do
      {:ok, _version} = Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()])
      assert Repo.all(from e in Entry, where: e.action == "artifact.write") == []
    end

    test "refuses a run that ended, read again under the work item's lock",
         %{run: run} = context do
      # The run ends after the caller read it live, before the push locks the work item.
      ArtifactStoreHook.on_stage(fn ->
        {1, _rows} =
          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [state: :ended, end_cause: :run_ended]
          )
      end)

      assert Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()]) ==
               {:error, :run_ended}

      assert count(Artifact) == 0
      assert count(Version) == 0

      # A run ended before the push is refused the same way.
      assert Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()]) ==
               {:error, :run_ended}
    end

    test "refuses a run of another work item", %{scope: scope, run: run} do
      other = work_item_fixture(scope, %{external_ref: "acme/shop#13"})
      assert {:error, :not_found} = Artifacts.push({:run, run}, other, "walkthrough", [doc()])
      assert count(Artifact) == 0
    end

    test "is store_unavailable when the newest questions or review comments cannot be read",
         %{scope: scope, run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, [json("#{&1}.json", &2)])

      {:ok, questions} =
        push.("questions", %{"questions" => [asked(run, "q1", "Which basket?")]})

      comments = %{
        "review_comments" => [
          %{
            "id" => "c1",
            "on" => %{"artifact" => "proposal", "version" => 1},
            "text" => "Offer a refund.",
            "by" => %{"name" => "ann"},
            "at" => "2026-11-04T10:00:00Z",
            "state" => "open"
          }
        ]
      }

      {:ok, review_comments} =
        Artifacts.push({:member_action, scope}, context.work_item, "review-comments", [
          json("review-comments.json", comments)
        ])

      unreadable!(questions)

      # Read as no version, the newest questions would let the run drop every answer.
      assert push.("questions", %{"questions" => []}) == {:error, :store_unavailable}

      # The review comments check reads the newest questions too.
      assert push.("review-comments", comments) == {:error, :store_unavailable}

      unreadable!(review_comments)
      assert push.("review-comments", %{"review_comments" => []}) == {:error, :store_unavailable}

      assert count(Version) == 2
    end

    test "takes a question the run adds decided, and refuses a decision on another option",
         %{run: run} = context do
      push =
        &Artifacts.push({:run, run}, context.work_item, "questions", [
          json("questions.json", %{"questions" => &1})
        ])

      options = [
        %{"title" => "Redis", "explanation" => "The store the other services use."},
        %{"title" => "Postgres", "explanation" => "The database of the storefront."}
      ]

      question = Map.put(asked(run, "q1", "Which store keeps the baskets?"), "options", options)

      decided =
        Map.merge(question, %{
          "state" => "decided",
          "decision" => %{
            "option" => "Redis",
            "reason" => "The other services use Redis.",
            "run" => question["asked"]["run"],
            "at" => "2026-11-04T10:05:00Z"
          }
        })

      assert push.([put_in(decided, ["decision", "option"], "Memcached")]) ==
               {:error, {:invalid, {:kept, 0, :decision_option}}}

      assert push.([put_in(decided, ["decision", "run"], question["asked"]["run"] + 1)]) ==
               {:error, {:invalid, {:kept, 0, :decision_run}}}

      assert count(Version) == 0
      assert {:ok, %Version{number: 1}} = push.([decided, Map.put(question, "id", "q2")])

      # The open question q2 of the newest version does not change to decided.
      assert push.([decided, Map.put(decided, "id", "q2")]) ==
               {:error, {:invalid, {:kept, 0, :decided_not_new}}}

      assert count(Version) == 1
    end

    test "stores a question's about as the run pushed it, and refuses an item not an id",
         %{run: run} = context do
      push =
        &Artifacts.push({:run, run}, context.work_item, "questions", [
          json("questions.json", %{"questions" => &1})
        ])

      stored = fn %Version{files: [file]} ->
        {:ok, path} = Artifacts.open_file(file)
        path |> File.read!() |> Jason.decode!()
      end

      {:ok, _criteria} =
        Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [criteria()])

      about = %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-3"}
      on_criterion = Map.put(asked(run, "q1", "Which basket?"), "about", about)
      on_work_item = asked(run, "q2", "Which sale?")

      for id <- ["AC-3", "ac-0", "criterion-3"] do
        assert {:error, {:invalid, {:schema, 0, %{path: "#/questions/0/about/item"}}}} =
                 push.([put_in(on_criterion, ["about", "item"], id)]),
               id
      end

      assert {:error, {:invalid, {:schema, 0, %{path: "#/questions/0"}}}} =
               push.([Map.delete(on_work_item, "about")])

      assert count(Version) == 1

      # The version keeps each about as the run pushed it.
      assert {:ok, %Version{number: 1} = version} = push.([on_criterion, on_work_item])

      assert stored.(version) == %{"questions" => [on_criterion, on_work_item]}
    end

    test "refuses acceptance criteria or a verification that fails its schema, and Markdown",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, [&2])
      criteria = Apiary.StagesFixtures.criteria_document()
      verification = Apiary.StagesFixtures.verification_document()
      [first | rest] = criteria["criteria"]
      [row | rows] = verification["matrix"]

      for {type, document, path} <- [
            {"acceptance-criteria", Map.delete(criteria, "summary"), "#"},
            {"acceptance-criteria", %{criteria | "criteria" => []}, "#/criteria"},
            {"acceptance-criteria",
             %{criteria | "criteria" => [Map.delete(first, "check") | rest]}, "#/criteria/0"},
            {"acceptance-criteria",
             %{criteria | "criteria" => [%{first | "id" => "AC-1"} | rest]}, "#/criteria/0/id"},
            {"verification", %{verification | "matrix" => [%{row | "state" => "unknown"} | rows]},
             "#/matrix/0/state"},
            {"verification", Map.delete(verification, "target_version"), "#"},
            {"verification", %{verification | "model_families" => []}, "#/model_families"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} =
                 push.(type, Apiary.StagesFixtures.json_file(type, document)),
               inspect({type, path})
      end

      # A criterion's id is once in the criteria.
      assert {:error,
              {:invalid,
               {:schema, 0,
                %{
                  path: "#/criteria/2/id",
                  error: "give criterion 3 an id that no earlier criterion has: ac-1 is taken"
                }}}} =
               push.(
                 "acceptance-criteria",
                 Apiary.StagesFixtures.json_file("acceptance-criteria", %{
                   criteria
                   | "criteria" =>
                       [first | rest] |> List.replace_at(2, %{first | "check" => "Person"})
                 })
               )

      for type <- ["acceptance-criteria", "verification"] do
        assert {:error, {:invalid, _refusal}} =
                 push.(type, doc("#{type}.md", "## Matrix\n\n| AC-1 | Met | Done |")),
               type
      end

      assert {:ok, _version} = push.("acceptance-criteria", criteria())

      assert {:ok, _version} =
               push.(
                 "verification",
                 Apiary.StagesFixtures.json_file("verification", verification)
               )

      assert Artifacts.list(context.work_item) |> Enum.map(& &1.type) |> Enum.sort() ==
               ["acceptance-criteria", "verification"]
    end

    test "takes a verification's failed scenarios, each a scenario and its cause",
         %{run: run} = context do
      push = fn document ->
        Artifacts.push({:run, run}, context.work_item, "verification", [
          Apiary.StagesFixtures.json_file("verification", document)
        ])
      end

      verification = Apiary.StagesFixtures.verification_document()
      failed = %{"scenario" => "scenario-2", "cause" => "The total stays at 40."}

      # The list is empty when no scenario failed; with the list the root has 5 members.
      assert verification["failed_scenarios"] == []
      assert {:ok, _version} = push.(verification)
      assert {:ok, _version} = push.(%{verification | "failed_scenarios" => [failed]})

      for {document, path} <- [
            {Map.delete(verification, "failed_scenarios"), "#"},
            {%{verification | "failed_scenarios" => [Map.put(failed, "step", 2)]},
             "#/failed_scenarios/0"},
            {%{verification | "failed_scenarios" => [Map.delete(failed, "cause")]},
             "#/failed_scenarios/0"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} = push.(document),
               inspect(document["failed_scenarios"])
      end
    end

    test "takes a verification with each of its 7 members; look_at has at most 5 lines of 200",
         context do
      push = fn look_at ->
        document =
          Apiary.StagesFixtures.verification_document(%{
            "sensitive_areas" => [],
            "look_at" => look_at
          })

        assert map_size(document) == 7

        Artifacts.push({:run, context.run}, context.work_item, "verification", [
          Apiary.StagesFixtures.json_file("verification", document)
        ])
      end

      line = String.duplicate("a", 200)
      assert {:ok, _version} = push.(List.duplicate(line, 5))
      assert {:ok, _version} = push.([])

      for {look_at, path} <- [
            {List.duplicate(line, 6), "#/look_at"},
            {[line <> "a"], "#/look_at/0"},
            {[""], "#/look_at/0"},
            {["Two\nlines."], "#/look_at/0"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} = push.(look_at),
               inspect(look_at)
      end
    end

    test "takes a row's proof, the state person and the sensitive areas; refuses not_verified",
         %{run: run} = context do
      push = fn document ->
        Artifacts.push({:run, run}, context.work_item, "verification", [
          Apiary.StagesFixtures.json_file("verification", document)
        ])
      end

      verification = Apiary.StagesFixtures.verification_document()
      film = %{"type" => "demo-video", "file" => "scenario-1.mp4"}
      row = %{"criterion" => "ac-2", "state" => "person", "proof" => [film]}
      area = %{"area" => "sign-in and permissions", "files" => ["lib/auth.ex"]}
      proved = %{verification | "matrix" => [row | verification["matrix"]]}

      assert {:ok, _version} = push.(Map.put(proved, "sensitive_areas", [area]))
      assert {:ok, _version} = push.(Map.put(proved, "sensitive_areas", []))
      assert {:ok, _version} = push.(%{proved | "matrix" => [Map.put(row, "evidence", "Seen.")]})

      # Two moments of one film, a whole number of seconds or not.
      moments = for at <- [0, 72.4], do: Map.put(film, "at", at)
      assert {:ok, _version} = push.(%{proved | "matrix" => [%{row | "proof" => moments}]})

      for {document, path} <- [
            {%{proved | "matrix" => [Map.delete(row, "proof")]}, "#/matrix/0"},
            {%{proved | "matrix" => [%{row | "proof" => []}]}, "#/matrix/0/proof"},
            {%{proved | "matrix" => [%{row | "proof" => [%{film | "type" => "Demo"}]}]},
             "#/matrix/0/proof/0/type"},
            {%{proved | "matrix" => [%{row | "proof" => [Map.put(film, "at", -1)]}]},
             "#/matrix/0/proof/0/at"},
            {%{proved | "matrix" => [%{row | "proof" => [Map.put(film, "at", "1:12")]}]},
             "#/matrix/0/proof/0/at"},
            {%{proved | "matrix" => [%{row | "proof" => [Map.put(film, "length", 3)]}]},
             "#/matrix/0/proof/0"},
            {Map.put(proved, "sensitive_areas", [%{area | "files" => []}]),
             "#/sensitive_areas/0/files"},
            {Map.put(proved, "sensitive_areas", [Map.put(area, "label", "Sign-in")]),
             "#/sensitive_areas/0"},
            {Map.put(proved, "not_verified", []), "#"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} = push.(document),
               inspect(document)
      end
    end

    test "takes a row's stand_ins, 1 to 5 names of 1 to 60 characters on one line", context do
      push = fn stand_ins ->
        document =
          Apiary.StagesFixtures.verification_document(%{
            "matrix" => [
              %{
                "criterion" => "ac-1",
                "state" => "met",
                "evidence" => "Seen.",
                "stand_ins" => stand_ins
              }
            ]
          })

        Artifacts.push({:run, context.run}, context.work_item, "verification", [
          Apiary.StagesFixtures.json_file("verification", document)
        ])
      end

      name = String.duplicate("a", 60)
      assert {:ok, _version} = push.(["payment service"])
      assert {:ok, _version} = push.(List.duplicate(name, 5))

      for {stand_ins, path} <- [
            {[], "#/matrix/0/stand_ins"},
            {List.duplicate(name, 6), "#/matrix/0/stand_ins"},
            {[name <> "a"], "#/matrix/0/stand_ins/0"},
            {[""], "#/matrix/0/stand_ins/0"},
            {["Two\nlines"], "#/matrix/0/stand_ins/0"},
            {"payment service", "#/matrix/0/stand_ins"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} = push.(stand_ins),
               inspect(stand_ins)
      end
    end

    test "takes a verification's criteria_version, an integer of at least 1, or none",
         %{run: run} = context do
      push = fn document ->
        Artifacts.push({:run, run}, context.work_item, "verification", [
          Apiary.StagesFixtures.json_file("verification", document)
        ])
      end

      verification = Apiary.StagesFixtures.verification_document()
      assert verification["criteria_version"] == 1
      assert {:ok, _version} = push.(verification)
      assert {:ok, _version} = push.(%{verification | "criteria_version" => 12})

      # A work item with no acceptance criteria has no version of them.
      none = %{Map.delete(verification, "criteria_version") | "matrix" => []}
      assert {:ok, _version} = push.(none)

      for {document, path} <- [
            {%{verification | "criteria_version" => "1"}, "#/criteria_version"},
            {%{verification | "criteria_version" => 1.5}, "#/criteria_version"},
            {%{verification | "criteria_version" => 0}, "#/criteria_version"}
          ] do
        assert {:error, {:invalid, {:schema, 0, %{path: ^path}}}} = push.(document),
               inspect(document["criteria_version"])
      end
    end

    test "refuses an about that points at an output or a criterion the work item lacks",
         %{run: run} = context do
      push =
        &Artifacts.push({:run, run}, context.work_item, "questions", [
          json("questions.json", %{"questions" => &1})
        ])

      on = fn id, about -> Map.put(asked(run, id, "Which basket?"), "about", about) end
      criterion = %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-9"}
      picture = %{"type" => "screenshot", "name" => "scenario-1"}

      assert push.([on.("q1", criterion)]) ==
               {:error, {:invalid, {:kept, 0, {:about, "q1", "acceptance-criteria", "main"}}}}

      {:ok, _criteria} =
        Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [criteria()])

      assert push.([on.("q1", criterion)]) ==
               {:error,
                {:invalid, {:kept, 0, {:about_item, "q1", "acceptance-criteria", "main", "ac-9"}}}}

      assert push.([on.("q1", picture)]) ==
               {:error, {:invalid, {:kept, 0, {:about, "q1", "screenshot", "scenario-1"}}}}

      # A removed criterion keeps its id; an item of an output Qory Apiary does not read
      # is not checked.
      {:ok, _picture} =
        Artifacts.push(
          {:run, run},
          context.work_item,
          "screenshot",
          [
            file("step-1.png", @gif, "image/png")
          ],
          name: "scenario-1"
        )

      assert count(Version) == 2

      assert {:ok, %Version{number: 1}} =
               push.([
                 on.("q1", %{criterion | "item" => "ac-2"}),
                 on.("q2", Map.put(picture, "item", "step 3"))
               ])

      # A withdrawn output counts as none for a new about, and a kept one is not checked
      # again.
      {:ok, _withdrawal} =
        Artifacts.withdraw({:run, run}, context.work_item, "screenshot", name: "scenario-1")

      kept = [
        on.("q1", %{criterion | "item" => "ac-2"}),
        on.("q2", Map.put(picture, "item", "step 3"))
      ]

      assert {:ok, %Version{number: 2}} = push.(kept)

      assert push.(kept ++ [on.("q3", picture)]) ==
               {:error, {:invalid, {:kept, 0, {:about, "q3", "screenshot", "scenario-1"}}}}

      # An item passes where any version of the acceptance criteria has it: version 2
      # leaves ac-2 and ac-3 out entirely, and no version has ac-9.
      {:ok, %Version{number: 2}} =
        Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [
          Apiary.StagesFixtures.json_file(
            "acceptance-criteria",
            Apiary.StagesFixtures.criteria_document(%{
              "criteria" => [%{"id" => "ac-1", "text" => "A code.", "check" => "Tests"}]
            })
          )
        ])

      dropped = on.("q3", %{criterion | "item" => "ac-3"})
      assert {:ok, %Version{number: 3}} = push.(kept ++ [dropped])

      assert push.(kept ++ [dropped, on.("q4", criterion)]) ==
               {:error,
                {:invalid, {:kept, 0, {:about_item, "q4", "acceptance-criteria", "main", "ac-9"}}}}
    end

    test "a refused or normalised version of the questions keeps no file without a version",
         %{run: run, root: root} = context do
      push =
        &Artifacts.push({:run, run}, context.work_item, "questions", [
          file("questions.json", &1, "application/json")
        ])

      question = asked(run, "q1", "Which basket?")
      number = question["asked"]["run"]

      # Refused by the check of what members wrote, under the work item's lock: a new
      # question asked by another run.
      other = put_in(question, ["asked", "run"], number + 1)

      assert push.(Jason.encode!(%{"questions" => [other]})) ==
               {:error, {:invalid, {:kept, 0, :asked_run}}}

      assert stored_paths(root) == []
      assert staging_files(root) == []

      # The run's number written with .0: the file as it came is replaced, and only the one
      # with the integer is kept.
      bytes =
        %{"questions" => [question]}
        |> Jason.encode!()
        |> String.replace(~s("run":#{number}), ~s("run":#{number}.0))

      assert bytes =~ ".0"
      assert {:ok, %Version{files: [stored]}} = push.(bytes)
      {:ok, path} = Artifacts.open_file(stored)
      refute File.read!(path) =~ ".0"
      assert stored_paths(root) == [path]
      assert staging_files(root) == []
    end

    test "a push whose store raises at the commit raises, and keeps no file",
         %{run: run, root: root} = context do
      commit_raises()

      assert_raise RuntimeError, "the store failed", fn ->
        Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()])
      end

      assert stored_paths(root) == []
      assert staging_files(root) == []

      # The run's number written with .0: the copy with the integer, which replaced the
      # file as it came, is dropped too.
      question = asked(run, "q1", "Which basket?")
      number = question["asked"]["run"]

      bytes =
        %{"questions" => [question]}
        |> Jason.encode!()
        |> String.replace(~s("run":#{number}), ~s("run":#{number}.0))

      assert_raise RuntimeError, "the store failed", fn ->
        Artifacts.push({:run, run}, context.work_item, "questions", [
          file("questions.json", bytes, "application/json")
        ])
      end

      assert stored_paths(root) == []
      assert staging_files(root) == []
      assert count(Version) == 0
    end

    test "a push whose staged copy was removed before its commit writes no version",
         %{run: run, root: root} = context do
      store!(CopyRemoved)

      ExUnit.CaptureLog.capture_log(fn ->
        assert Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()]) ==
                 {:error, :store_unavailable}
      end)

      assert count(Version) == 0
      assert count(ArtifactFile) == 0
      assert stored_paths(root) == []
      assert staging_files(root) == []
    end

    test "takes the questions and the review comments under the name main alone",
         %{scope: scope, run: run} = context do
      questions = json("questions.json", %{"questions" => [asked(run, "q1", "Which basket?")]})
      comments = json("review-comments.json", %{"review_comments" => []})

      for actor <- [{:run, run}, {:member_action, scope}],
          {type, file} <- [{"questions", questions}, {"review-comments", comments}] do
        assert Artifacts.push(actor, context.work_item, type, [file], name: "other") ==
                 {:error, {:invalid, :name}}
      end

      assert count(Artifact) == 0

      assert {:ok, _version} =
               Artifacts.push({:run, run}, context.work_item, "questions", [questions])
    end

    test "takes the acceptance criteria under the name main alone", %{run: run} = context do
      assert Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [criteria()],
               name: "other"
             ) == {:error, {:invalid, {:criteria_name, "other"}}}

      assert count(Artifact) == 0

      assert {:ok, %Version{artifact: %Artifact{name: "main"}}} =
               Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [criteria()],
                 name: "main"
               )
    end

    test "checks the name of acceptance criteria before the format of their file",
         %{run: run} = context do
      broken = json("acceptance-criteria.json", %{"criteria" => "none"})
      push = &Artifacts.push({:run, run}, context.work_item, "acceptance-criteria", [broken], &1)

      assert push.(name: "other") == {:error, {:invalid, {:criteria_name, "other"}}}
      assert {:error, {:invalid, {:schema, 0, _detail}}} = push.(name: "main")
      assert count(Artifact) == 0
    end

    test "Explore reads the proposal named main alone", %{run: run} = context do
      push = fn name, text ->
        Artifacts.push({:run, run}, context.work_item, "proposal", [doc("proposal.md", text)],
          name: name
        )
      end

      {:ok, %Version{number: 1}} = push.("main", "## Main")
      {:ok, %Version{number: 1}} = push.("draft", "## Draft one")
      {:ok, %Version{number: 2}} = push.("draft", "## Draft two")
      id = context.work_item.id

      assert Apiary.WorkItems.Explore.proposal_version(id, run.take_in, run.attempt) == 1
      assert %{text: "## Main"} = Apiary.WorkItems.Explore.proposal(id, 1)
      assert Apiary.WorkItems.Explore.proposal(id, 2) == nil
    end

    test "stores every type the workspace shows, for a run", context do
      %{run: run, work_item: work_item} = context

      assert {:ok, _version} = Artifacts.push({:run, run}, work_item, "walkthrough", [doc()])

      assert {:ok, _version} =
               Artifacts.push({:run, run}, work_item, "mockup", [file("a.png", @png)])

      assert {:ok, _version} =
               Artifacts.push(
                 {:run, run},
                 work_item,
                 "verdict",
                 [
                   json("v.json", %{
                     "verdict" => "escalate",
                     "points" => [%{"text" => "No demo.", "action" => "run_again"}]
                   })
                 ]
               )

      assert {:ok, _version} =
               Artifacts.push(
                 {:run, run},
                 work_item,
                 "questions",
                 [json("q.json", %{"questions" => [asked(run, "q1", "Which basket?")]})]
               )

      assert {:ok, _version} =
               Artifacts.push({:run, run}, work_item, "review-comments", [
                 json("r.json", %{"review_comments" => []})
               ])
    end

    test "refuses an unknown type and a type name of the wrong form", %{run: run} = context do
      assert {:error, {:unknown_type, "demo-findings"}} =
               Artifacts.push({:run, run}, context.work_item, "demo-findings", [doc()])

      assert {:error, {:invalid, :type}} =
               Artifacts.push({:run, run}, context.work_item, "../x", [doc()])

      assert {:error, {:invalid, :type}} =
               Artifacts.push({:run, run}, context.work_item, nil, [doc()])
    end

    test "refuses a name, a stage or a note of the wrong form", %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()], &1)

      assert {:error, {:invalid, :name}} = push.(name: "Main")
      assert {:error, {:invalid, :name}} = push.(name: "")
      assert {:error, {:invalid, :stage_id}} = push.(stage_id: "st x")
      assert {:error, {:invalid, :stage_id}} = push.(stage_id: String.duplicate("s", 65))
      assert {:error, {:invalid, :note}} = push.(note: "a\u0000b")
      assert {:error, {:invalid, :note}} = push.(note: "a\u202Eb")
      assert {:error, {:invalid, :note}} = push.(note: String.duplicate("n", 4001))
      assert {:error, {:invalid, :note}} = push.(note: <<0xFF>>)
      assert count(Artifact) == 0
    end

    test "counts a note's length in code points, as the database does", %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()], &1)

      # "e" and U+0301: one grapheme, two code points.
      accent = "e\u0301"
      assert {:error, {:invalid, :note}} = push.(note: String.duplicate(accent, 4000))
      assert {:ok, %Version{note: note}} = push.(note: String.duplicate(accent, 2000))
      assert String.length(note) == 2000
    end

    test "refuses no files, too many files and a file of the wrong shape",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, &2)

      assert {:error, {:invalid, :no_files}} = push.("walkthrough", [])
      assert {:error, {:too_many_files, 1}} = push.("walkthrough", [doc("a.md"), doc("b.md")])

      assert {:error, {:too_many_files, 10}} =
               push.("screenshot", for(n <- 1..11, do: file("#{n}.png", @png)))

      assert {:error, {:invalid, {:file, 0}}} = push.("walkthrough", [%{filename: "a.md"}])

      assert {:error, {:invalid, {:file, 0}}} =
               push.("walkthrough", [%{"filename" => "a.md", "binary" => "x"}])
    end

    test "refuses a filename that is not a base name, or that is there twice",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "screenshot", &1)

      for name <- [
            "",
            ".",
            "..",
            "a/b.png",
            "../b.png",
            "a\\b.png",
            "a\u0000.png",
            "a\n.png",
            "gnp.\u202Eexe",
            <<0xFF, ".png">>,
            String.duplicate("a", 252) <> ".png",
            7
          ] do
        assert {:error, {:invalid, {:filename, 1}}} =
                 push.([file("ok.png", @png), file(name, @png)]),
               "#{inspect(name)} is taken"
      end

      assert {:error, {:invalid, {:duplicate_filename, 1}}} =
               push.([file("a.png", @png), file("a.png", @gif)])

      assert {:ok, _version} = push.([file(String.duplicate("a", 251) <> ".png", @png)])
    end

    test "refuses a version over the size limit, and keeps nothing of it",
         %{scope: scope, run: run, root: root} = context do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "bids",
          "base_view" => "file",
          "size_limit" => 100,
          "max_files" => 2
        })

      push = &Artifacts.push({:run, run}, context.work_item, "bids", &1)
      assert {:error, {:too_large, 100}} = push.([file("a.bin", :binary.copy("a", 101))])

      assert {:error, {:too_large, 100}} =
               push.([file("a.bin", :binary.copy("a", 60)), file("b.bin", :binary.copy("b", 41))])

      assert {:ok, _version} =
               push.([file("a.bin", :binary.copy("a", 60)), file("b.bin", :binary.copy("b", 40))])

      assert length(stored_paths(root)) == 2
      assert staging_files(root) == []
      assert count(Version) == 1
    end

    test "reads a file from a path, stops past the limit, and refuses a path it cannot read",
         context do
      %{scope: scope, run: run, root: root, tmp_dir: tmp_dir} = context

      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "bids",
          "base_view" => "file",
          "size_limit" => 200_000
        })

      small = Path.join(tmp_dir, "small.bin")
      File.write!(small, :binary.copy("s", 200_000))
      large = Path.join(tmp_dir, "large.bin")
      File.write!(large, :binary.copy("l", 200_001))

      push =
        &Artifacts.push({:run, run}, context.work_item, "bids", [%{filename: "f.bin", path: &1}])

      assert {:error, {:too_large, 200_000}} = push.(large)
      assert staging_files(root) == []
      assert {:error, {:invalid, {:unreadable, 0}}} = push.(Path.join(tmp_dir, "missing.bin"))
      assert {:ok, %Version{files: [%{size: 200_000}]}} = push.(small)
    end

    test "checks each file against its base view, and writes nothing on a refusal",
         %{run: run, root: root} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, &2)

      assert {:error, {:invalid, {:extension, 0}}} = push.("walkthrough", [doc("notes.txt")])

      assert {:error, {:invalid, {:format, 0}}} =
               push.("walkthrough", [doc("notes.md", <<0xFF, 0xFE>>)])

      assert {:error, {:invalid, {:format, 0}}} =
               push.("walkthrough", [doc("notes.md", "a\u0000b")])

      assert {:error, {:invalid, {:format, 1}}} =
               push.("screenshot", [file("a.png", @png), file("b.png", "<html></html>")])

      assert {:error, {:invalid, {:format, 0}}} = push.("demo-video", [file("demo.mp4", @png)])

      assert {:error, {:invalid, :no_video}} =
               push.("demo-video", [file("en.vtt", "WEBVTT\n"), file("de.vtt", "WEBVTT\n")])

      assert {:error,
              {:invalid,
               {:schema, 0, %{path: "#/verdict", error: "value does not conform to pattern" <> _}}}} =
               push.("verdict", [json("v.json", %{"verdict" => "Done"})])

      assert {:error, {:invalid, {:format, 0}}} = push.("verdict", [file("v.json", "{not json")])

      assert count(Artifact) == 0
      assert count(Version) == 0
      assert stored_paths(root) == []
      assert staging_files(root) == []
    end

    test "keeps the content type of each base view", %{run: run} = context do
      push = fn type, files ->
        {:ok, version} = Artifacts.push({:run, run}, context.work_item, type, files)
        Enum.map(version.files, & &1.content_type)
      end

      assert push.("walkthrough", [doc("Notes.MD")]) == ["text/markdown; charset=utf-8"]

      assert push.("mockup", [file("a.png", @png), file("b.svg", @svg), file("c.gif", @gif)]) ==
               ["image/png", "image/svg+xml", "image/gif"]

      assert push.("demo-video", [file("demo.mp4", @mp4)]) == ["video/mp4"]
      assert push.("demo-video", [file("demo.webm", @webm, "video/mp4")]) == ["video/webm"]

      assert push.("demo-video", [file("demo.mp4", @mp4), file("en.vtt", "WEBVTT\n")]) ==
               ["video/mp4", "text/vtt; charset=utf-8"]

      assert push.("proposal", [proposal()]) == ["text/markdown; charset=utf-8"]
    end

    test "takes the standard structured types' documents their schemas allow",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, [json("a.json", &2)])

      assert {:error, {:invalid, {:schema, 0, %{path: "#", error: extra}}}} =
               push.("verdict", %{"verdict" => "passed", "extra" => 1})

      assert extra =~ "'extra'"

      assert {:ok, _version} =
               push.("questions", %{
                 "questions" => [
                   Map.put(asked(run, "q1", "Which basket?"), "options", [
                     %{"title" => "The small one", "explanation" => "At checkout."}
                   ]),
                   asked(run, "q2", "Which sale?")
                 ]
               })

      # Each version the run pushes keeps the questions of the newest one.
      assert {:error, {:invalid, {:kept, 0, :id_dropped}}} =
               push.("questions", %{"questions" => []})

      # A question is a question with its options: a text alone, or the members a
      # questions document had before options, are refused.
      for document <- [
            %{"questions" => ["Which basket?"]},
            %{
              "questions" => [%{"question" => "Which basket?", "options" => []}],
              "understanding" => "A checkout change."
            }
          ] do
        assert {:error, {:invalid, {:schema, 0, _error}}} = push.("questions", document)
      end

      assert {:ok, _version} = push.("verdict", %{"verdict" => "changes-requested"})

      assert {:ok, _version} =
               push.("verdict", %{
                 "verdict" => "escalate",
                 "points" => [
                   %{
                     "text" => "Which basket gets the sale?",
                     "action" => "answer",
                     "question" => "q2"
                   },
                   %{"text" => "The demo has no second card.", "action" => "run_again"}
                 ]
               })

      # changes-requested may have run_again points, for the next round.
      run_again = %{"text" => "The demo has no second card.", "action" => "run_again"}

      assert {:ok, _version} =
               push.("verdict", %{"verdict" => "changes-requested", "points" => [run_again]})

      # Points never come with passed, escalate needs them, an answer point comes only with
      # escalate, and each point is one line of 1 to 500 characters with its question only
      # for answer.
      answer = %{
        "text" => "Which basket gets the sale?",
        "action" => "answer",
        "question" => "q2"
      }

      for document <- [
            %{"verdict" => "passed", "points" => [run_again]},
            %{"verdict" => "changes-requested", "points" => [answer]},
            %{"verdict" => "changes-requested", "points" => [run_again, answer]},
            %{"verdict" => "changes-requested", "points" => []},
            %{"verdict" => "changes-requested", "points" => List.duplicate(run_again, 21)},
            %{"verdict" => "changes-requested", "points" => [%{run_again | "text" => ""}]},
            %{"verdict" => "escalate"},
            %{"verdict" => "escalate", "points" => []},
            %{"verdict" => "escalate", "points" => List.duplicate(run_again, 21)},
            %{"verdict" => "escalate", "points" => [%{run_again | "text" => ""}]},
            %{"verdict" => "escalate", "points" => [%{run_again | "text" => "a\nb"}]},
            %{
              "verdict" => "escalate",
              "points" => [%{run_again | "text" => String.duplicate("x", 501)}]
            },
            %{"verdict" => "escalate", "points" => [Map.put(run_again, "question", "q2")]},
            %{"verdict" => "escalate", "points" => [%{run_again | "action" => "answer"}]},
            %{"verdict" => "escalate", "points" => [%{run_again | "action" => "Decide"}]},
            %{"verdict" => "passed", "gaps" => "No demo."}
          ] do
        assert {:error, {:invalid, {:schema, 0, _error}}} = push.("verdict", document)
      end

      # An action that a later format adds passes with escalate.
      assert {:ok, _version} =
               push.("verdict", %{
                 "verdict" => "escalate",
                 "points" => [%{run_again | "action" => "decide"}]
               })

      # A run_again point with a question is refused at the point, with the member named.
      assert {:error,
              {:invalid,
               {:schema, 0, %{path: "#/points/0", error: "property 'question' is not allowed"}}}} =
               push.("verdict", %{
                 "verdict" => "escalate",
                 "points" => [Map.put(run_again, "question", "q2")]
               })
    end

    test "takes a fix on a run_again point, on one line of 1 to 500 characters",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, [json("a.json", &2)])

      run_again = %{
        "text" => "The build is at its limit of 100 steps, so another round stops at once.",
        "action" => "run_again",
        "fix" =>
          "Accept the newest submission, or close this work item and make a new one " <>
            "for the unfinished criteria."
      }

      for verdict <- ~w(escalate changes-requested) do
        assert {:ok, _version} =
                 push.("verdict", %{"verdict" => verdict, "points" => [run_again]})
      end

      assert {:ok, _version} =
               push.("verdict", %{
                 "verdict" => "escalate",
                 "points" => [%{run_again | "fix" => String.duplicate("x", 500)}]
               })

      # An answer point has no fix: a fix would take the place of "Answer question N.".
      answer = %{
        "text" => "Which basket gets the sale?",
        "action" => "answer",
        "question" => "q2",
        "fix" => "Answer it on the Explore tab."
      }

      assert {:error,
              {:invalid,
               {:schema, 0, %{path: "#/points/0", error: "property 'fix' is not allowed"}}}} =
               push.("verdict", %{"verdict" => "escalate", "points" => [answer]})

      # A fix is a string on one line: no control character, no line feed, 1 to 500
      # characters.
      for point <- [
            %{run_again | "fix" => ""},
            %{run_again | "fix" => String.duplicate("x", 501)},
            %{run_again | "fix" => "Close the work item.\u0007"},
            %{run_again | "fix" => "Close the work item.\nTake it in again."},
            %{run_again | "fix" => 1}
          ] do
        assert {:error, {:invalid, {:schema, 0, _error}}} =
                 push.("verdict", %{"verdict" => "escalate", "points" => [point]})
      end
    end

    test "takes an answer point only about an open question of the current take in",
         %{run: run} = context do
      push = &Artifacts.push({:run, run}, context.work_item, &1, [json("a.json", &2)])
      answer = &%{"text" => "Which basket gets the sale?", "action" => "answer", "question" => &1}
      run_again = %{"text" => "The demo has no second card.", "action" => "run_again"}
      verdict = &%{"verdict" => "escalate", "points" => &1}

      # With no questions yet, no question is open.
      assert push.("verdict", verdict.([answer.("q1")])) ==
               {:error, {:invalid, {:kept, 0, {:not_open, 1, "q1"}}}}

      options = [
        %{"title" => "The small basket", "explanation" => "The ticket names it."},
        %{"title" => "Both baskets", "explanation" => "The sale page shows both."}
      ]

      question = Map.put(asked(run, "q1", "Which basket gets the sale?"), "options", options)

      decided =
        Map.merge(question, %{
          "state" => "decided",
          "decision" => %{
            "option" => "The small basket",
            "reason" => "The ticket names the small basket.",
            "run" => question["asked"]["run"],
            "at" => "2026-11-04T10:05:00Z"
          }
        })

      assert {:ok, _version} =
               push.("questions", %{
                 "questions" => [decided, asked(run, "q2", "Which sale?")]
               })

      assert {:ok, _version} = push.("verdict", verdict.([run_again, answer.("q2")]))

      # A decided question and an unknown id are not open; the point counts from 1.
      assert push.("verdict", verdict.([run_again, answer.("q1")])) ==
               {:error, {:invalid, {:kept, 0, {:not_open, 2, "q1"}}}}

      assert push.("verdict", verdict.([answer.("q7"), answer.("q2")])) ==
               {:error, {:invalid, {:kept, 0, {:not_open, 1, "q7"}}}}
    end

    test "validates a custom structured type's document against its schema",
         %{scope: scope, run: run} = context do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "bids",
          "base_view" => "structured",
          "json_schema" => %{
            "type" => "object",
            "required" => ["bids"],
            "properties" => %{"bids" => %{"type" => "array", "items" => %{"type" => "number"}}}
          }
        })

      push = &Artifacts.push({:run, run}, context.work_item, "bids", [json("bids.json", &1)])
      assert {:ok, _version} = push.(%{"bids" => [1.5, 2]})

      assert {:error,
              {:invalid, {:schema, 0, %{path: "#/bids/0", error: "value is not of type number"}}}} =
               push.(%{"bids" => ["high"]})

      assert {:error, {:invalid, {:schema, 0, %{path: "#", error: "the document has more" <> _}}}} =
               push.(%{"bids" => Enum.to_list(1..10_001)})
    end
  end

  describe "push/5 of a proposal" do
    defp sources_json, do: json("sources.json", %{"sources" => []})

    defp targets_json(id),
      do: json("targets.json", %{"targets" => [%{"id" => id, "why" => "The checkout."}]})

    # A destination of the run's workspace that the run's explore inputs list, as its
    # claim stores them: its id.
    defp destination!(context) do
      target = destination_fixture(context.scope)
      inputs = %{"inputs" => %{"destinations" => [%{"id" => target.public_id}]}}

      {1, _rows} =
        Repo.update_all(
          from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^context.run.id),
          set: [run_documents: Jason.encode!(inputs)]
        )

      target.public_id
    end

    test "stores one Markdown file with images and sources.json", %{run: run} = context do
      assert {:ok, version} =
               Artifacts.push({:run, run}, context.work_item, "proposal", [
                 proposal(),
                 file("checkout.svg", @svg),
                 file("cart.png", @png),
                 sources_json()
               ])

      assert Enum.map(version.files, &{&1.filename, &1.content_type}) == [
               {"cart.png", "image/png"},
               {"checkout.svg", "image/svg+xml"},
               {"proposal.md", "text/markdown; charset=utf-8"},
               {"sources.json", "application/json"}
             ]
    end

    test "stores sources.json and targets.json together", %{run: run} = context do
      id = destination!(context)

      assert {:ok, version} =
               Artifacts.push({:run, run}, context.work_item, "proposal", [
                 proposal(),
                 sources_json(),
                 targets_json(id)
               ])

      assert Enum.map(version.files, &{&1.filename, &1.content_type}) == [
               {"proposal.md", "text/markdown; charset=utf-8"},
               {"sources.json", "application/json"},
               {"targets.json", "application/json"}
             ]
    end

    test "refuses a target that is no destination of the run, and keeps nothing",
         %{run: run, root: root} = context do
      destination!(context)
      other = destination_fixture(context.scope).public_id

      assert {:error, {:invalid, {:schema, 1, detail}}} =
               Artifacts.push({:run, run}, context.work_item, "proposal", [
                 proposal(),
                 targets_json(other)
               ])

      assert detail ==
               Apiary.Artifacts.SchemaError.detail(
                 "#/targets/0/id",
                 "give target 1 the id of a destination of the run: #{other} is none"
               )

      assert stored_paths(root) == []
      assert staging_files(root) == []
      assert count(Version) == 0
    end

    test "refuses two Markdown files, none, or sources.json twice, and keeps nothing",
         %{run: run, root: root} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "proposal", &1)

      assert {:error, {:invalid, :one_markdown}} =
               push.([proposal(), doc("other.md"), file("cart.png", @png)])

      assert {:error, {:invalid, :one_markdown}} = push.([file("cart.png", @png)])
      assert {:error, {:invalid, :one_markdown}} = push.([sources_json()])

      assert {:error, {:invalid, {:duplicate_filename, 2}}} =
               push.([proposal(), sources_json(), sources_json()])

      assert stored_paths(root) == []
      assert staging_files(root) == []
      assert count(Version) == 0
    end

    test "refuses a file of the wrong format, an unsafe SVG, a large Markdown file and bad sources",
         %{run: run, root: root} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "proposal", &1)

      assert {:error, {:invalid, {:extension, 1}}} = push.([proposal(), file("notes.txt", "a")])
      assert {:error, {:invalid, {:image_type, 1}}} = push.([proposal(), file("notes.png", "a")])

      unsafe = String.replace(@svg, "<rect ", ~s|<rect onclick="alert(1)" |)

      assert {:error, {:invalid, {{:svg_content, "the onclick attribute"}, 1}}} =
               push.([proposal(), file("checkout.svg", unsafe)])

      assert {:error, {:invalid, {:document_size, 0}}} =
               push.([doc("proposal.md", String.duplicate("a", 262_145))])

      assert {:error, {:invalid, {:schema, 1, %{path: "#", error: _error}}}} =
               push.([proposal(), json("sources.json", %{"items" => []})])

      assert count(Version) == 0
      assert stored_paths(root) == []
      assert staging_files(root) == []
    end

    test "refuses more than 10 files and more than 5 MiB together",
         %{run: run, root: root} = context do
      push = &Artifacts.push({:run, run}, context.work_item, "proposal", &1)
      images = for n <- 1..9, do: file("#{n}.png", @png)

      assert {:ok, %Version{files: files}} = push.([proposal() | images])

      assert {:error, {:too_many_files, 10}} =
               push.([proposal(), file("10.png", @png) | images])

      large = @png <> :binary.copy("a", 2_700_000)

      assert {:error, {:too_large, 5_242_880}} =
               push.([proposal(), file("a.png", large), file("b.png", large)])

      # The store keeps the first push's contents alone: its nine images are one content.
      assert length(stored_paths(root)) == files |> Enum.uniq_by(& &1.store_key) |> length()
      assert length(stored_paths(root)) == 2
      assert staging_files(root) == []
    end

    test "the Exists check passes a proposal with images and sources.json",
         %{run: run} = context do
      refute Artifacts.exists?(context.work_item, "st_explore", "proposal")

      {:ok, _version} =
        Artifacts.push(
          {:run, run},
          context.work_item,
          "proposal",
          [proposal(), file("checkout.svg", @svg), file("cart.png", @png), sources_json()],
          stage_id: "st_explore"
        )

      assert Artifacts.exists?(context.work_item, "st_explore", "proposal")
    end
  end

  describe "push/5 of a custom type" do
    test "a custom type's document that fails the then of an if is refused with the inner error",
         %{scope: scope, run: run} = context do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "bids",
          "base_view" => "structured",
          "json_schema" => %{
            "type" => "object",
            "properties" => %{
              "kind" => %{"enum" => ["fixed", "open"]},
              "price" => %{"type" => "number"}
            },
            "if" => %{"required" => ["kind"], "properties" => %{"kind" => %{"const" => "fixed"}}},
            "then" => %{"required" => ["price"]}
          }
        })

      push =
        &Artifacts.push({:run, run}, context.work_item, "bids", [
          json("bids.json", &1)
        ])

      assert {:ok, _version} = push.(%{"kind" => "fixed", "price" => 12})

      assert {:error,
              {:invalid, {:schema, 0, %{path: "#", error: "property 'price' is required"}}}} =
               push.(%{"kind" => "fixed"})
    end
  end

  describe "push/5 by a member action" do
    test "writes the questions and the review comments as the person, with an audit entry",
         %{scope: scope, run: run} = context do
      member = member_fixture(scope)

      for {type, document} <- [
            {"questions", %{"questions" => [asked(run, "q1", "Which basket?")]}},
            {"review-comments", %{"review_comments" => []}}
          ] do
        assert {:ok, %Version{writer: :person, user_id: user_id, run_id: nil}} =
                 Artifacts.push({:member_action, member.scope}, context.work_item, type, [
                   json("#{type}.json", document)
                 ])

        assert user_id == member.user.id
      end

      assert Repo.aggregate(from(e in Entry, where: e.action == "artifact.write"), :count) == 2
    end

    test "is forbidden for any other type", %{scope: scope} = context do
      assert Artifacts.push({:member_action, scope}, context.work_item, "walkthrough", [doc()]) ==
               {:error, :forbidden}

      assert Artifacts.list(context.work_item) == []
    end

    test "is not found for a person of another organisation", context do
      assert {:error, :not_found} =
               Artifacts.push({:member_action, scope_fixture()}, context.work_item, "questions", [
                 json("questions.json", %{"questions" => []})
               ])
    end
  end

  describe "push/5 with expect_stage" do
    setup %{work_item: work_item} do
      %{work_item: in_stage(work_item, "st_bbbbbbbbbb")}
    end

    defp in_stage(work_item, stage_id) do
      Apiary.StagesFixtures.place_row!(work_item.id, stage_id: stage_id)

      Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    end

    test "refuses a work item in another stage, with no row and no message",
         %{scope: scope, work_item: work_item, run: run, root: root} do
      :ok = Artifacts.subscribe(scope, work_item)

      assert {:error, :stage_changed} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [doc()],
                 stage_id: "st_aaaaaaaaaa",
                 expect_stage: "st_aaaaaaaaaa"
               )

      assert count(Artifact) == 0
      assert count(Version) == 0
      assert count(ArtifactFile) == 0
      assert Repo.all(from e in Entry, where: e.action == "artifact.write") == []
      refute_received {:artifact_pushed, _work_item_id, _version_id}

      # The transaction refuses before the store keeps the bytes, and drops the staged
      # copy.
      assert stored_paths(root) == []
      assert staging_files(root) == []
    end

    test "stores the version in the same stage", %{work_item: work_item, run: run} do
      assert {:ok, %Version{stage_id: "st_bbbbbbbbbb"}} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [doc()],
                 stage_id: "st_bbbbbbbbbb",
                 expect_stage: "st_bbbbbbbbbb"
               )
    end

    test "compares nothing where the option is left out", %{work_item: work_item, run: run} do
      assert {:ok, %Version{stage_id: "st_aaaaaaaaaa"}} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [doc()],
                 stage_id: "st_aaaaaaaaaa"
               )
    end

    test "reads nil as a work item with no stage", %{work_item: work_item, run: run} do
      assert {:error, :stage_changed} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [doc()], expect_stage: nil)

      assert {:ok, %Version{stage_id: nil}} =
               Artifacts.push(
                 {:run, run},
                 in_stage(work_item, nil),
                 "walkthrough",
                 [doc()],
                 expect_stage: nil
               )
    end
  end

  describe "get_version!/1 and open_file/1" do
    test "find a version by its public id and open its stored copy", %{run: run} = context do
      {:ok, pushed} =
        Artifacts.push({:run, run}, context.work_item, "screenshot", [file("a.png", @png)])

      version = Artifacts.get_version!(pushed.public_id)
      assert version.id == pushed.id
      assert %Artifact{type: "screenshot"} = version.artifact
      assert [stored] = version.files
      assert {:ok, path} = Artifacts.open_file(stored)
      assert File.read!(path) == @png
    end

    test "raise for an id of no version" do
      assert_raise Ecto.NoResultsError, fn -> Artifacts.get_version!("av_0000000000000000") end
      assert_raise Ecto.NoResultsError, fn -> Artifacts.get_version!("../etc") end
    end

    test "refuse a store key that is not a digest" do
      assert {:error, :invalid_key} =
               Artifacts.open_file(%ArtifactFile{store_key: "../../etc/passwd"})

      assert {:error, :not_found} =
               Artifacts.open_file(%ArtifactFile{store_key: String.duplicate("a", 64)})
    end
  end

  describe "exists?/3" do
    test "is true for a version of the type made in the stage whose files pass",
         %{run: run} = context do
      %{work_item: work_item} = context
      refute Artifacts.exists?(work_item, "st_build", "demo-video")

      {:ok, _version} =
        Artifacts.push({:run, run}, work_item, "demo-video", [file("d.mp4", @mp4)],
          stage_id: "st_build",
          name: "first"
        )

      assert Artifacts.exists?(work_item, "st_build", "demo-video")
      refute Artifacts.exists?(work_item, "st_verify", "demo-video")
      refute Artifacts.exists?(work_item, "st_build", "mockup")
      refute Artifacts.exists?(work_item, "st_build", "demo-findings")
    end

    test "reads the content types kept at the push, and no stored file",
         %{run: run, root: root} = context do
      {:ok, version} =
        Artifacts.push({:run, run}, context.work_item, "demo-video", [file("d.mp4", @mp4)],
          stage_id: "st_build"
        )

      {:ok, path} = Store.Volume.path(hd(version.files).store_key)
      assert String.starts_with?(path, root)
      File.rm!(path)
      assert Artifacts.exists?(context.work_item, "st_build", "demo-video")

      Repo.update_all(from(f in ArtifactFile, where: f.version_id == ^version.id),
        set: [content_type: "image/png"]
      )

      refute Artifacts.exists?(context.work_item, "st_build", "demo-video")
    end
  end

  describe "after a push" do
    test "the work item's artifacts topic hears of the version", %{run: run} = context do
      work_item = context.work_item
      assert Artifacts.topic(work_item) == "artifacts:" <> work_item.id
      :ok = Artifacts.subscribe(context.scope, work_item)
      Phoenix.PubSub.subscribe(Apiary.PubSub, Apiary.WorkItems.topic(work_item.workspace_id))

      {:ok, version} = Artifacts.push({:run, run}, work_item, "walkthrough", [doc()])

      assert_receive {:artifact_pushed, work_item_id, version_id}
      assert {work_item_id, version_id} == {work_item.public_id, version.public_id}

      # The workspace's work items topic gets no message: its pages do not handle one.
      refute_receive {:artifact_pushed, _work_item_id, _version_id}

      assert {:error, {:invalid, :no_files}} =
               Artifacts.push({:run, run}, work_item, "walkthrough", [])

      refute_receive {:artifact_pushed, _work_item_id, _version_id}
    end

    test "a person who may not read the work item cannot subscribe", context do
      outsider = Apiary.AccountsFixtures.user_fixture()
      scope = %{context.scope | user: outsider}
      assert {:error, _reason} = Artifacts.subscribe(scope, context.work_item)
    end

    test "each version comes with who made it", %{run: run, scope: scope} = context do
      comments = [json("review-comments.json", %{"review_comments" => []})]
      {:ok, by_run} = Artifacts.push({:run, run}, context.work_item, "review-comments", comments)

      {:ok, by_person} =
        Artifacts.push({:member_action, scope}, context.work_item, "review-comments", comments)

      assert [%Artifact{versions: [person, from_run]}] = Artifacts.list(context.work_item)
      assert {person.user.id, person.run} == {scope.user.id, nil}
      assert {from_run.user, from_run.run.id} == {nil, run.id}

      assert Artifacts.get_version!(by_person.public_id).user.id == scope.user.id
      assert Artifacts.get_version!(by_run.public_id).run.id == run.id

      assert [_newer, %Version{run: %{id: run_id}}] =
               Artifacts.versions(person.artifact_id |> then(&%Artifact{id: &1}))

      assert run_id == run.id
      assert Artifacts.newest(context.work_item, "review-comments").user.id == scope.user.id
    end
  end

  describe "the rows" do
    test "go with their work item", %{run: run} = context do
      {:ok, _version} = Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()])
      Repo.delete!(context.work_item)
      assert {count(Artifact), count(Version), count(ArtifactFile)} == {0, 0, 0}
    end

    test "keep a run's version once its run of the queue goes", %{run: run} = context do
      {:ok, version} = Artifacts.push({:run, run}, context.work_item, "walkthrough", [doc()])
      Repo.delete_all(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id)
      Repo.delete!(run)
      assert %Version{writer: :run, run_id: nil} = Repo.get!(Version, version.id)
    end
  end
end
