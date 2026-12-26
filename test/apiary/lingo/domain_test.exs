defmodule Apiary.Lingo.DomainTest do
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Lingo.Domain
  alias Apiary.Lingo.Domain.{Definition, Example, Software}
  alias Apiary.Organisations.Workspace

  @labels %{"forge" => "git.example.com", "repository" => "acme/shop"}

  describe "the software domain" do
    test "the forge label is the system and the repository label the path" do
      assert Software.target(@labels) == {:ok, %{system: "git.example.com", path: "acme/shop"}}
    end

    test "any other label names nothing and is ignored" do
      labels = Map.merge(@labels, %{"task" => "fix", "issue" => "77", "system" => "other"})
      assert Software.target(labels) == {:ok, %{system: "git.example.com", path: "acme/shop"}}
    end

    test "without both labels, or with one that cannot name a target, the labels name none" do
      bad = [
        "",
        "acme/shop\n# injected: true",
        "acme/\tshop",
        "acme/shop\u2028",
        "acme/\u0000shop",
        String.duplicate("a", 257),
        <<255>>,
        7,
        nil,
        ["acme/shop"],
        %{"a" => "acme/shop"}
      ]

      for key <- ["forge", "repository"] do
        assert Software.target(Map.delete(@labels, key)) == :none, key

        for value <- bad do
          assert Software.target(Map.put(@labels, key, value)) == :none, inspect({key, value})
        end
      end

      assert Software.target(%{}) == :none
      assert Software.target(%{"system" => "git.example.com", "path" => "acme/shop"}) == :none
    end

    test "a label as long as a target's may be is read" do
      path = String.duplicate("a", 256)

      assert Software.target(Map.put(@labels, "repository", path)) ==
               {:ok, %{system: "git.example.com", path: path}}
    end

    test "its target's labels are forge, then repository" do
      assert Software.target_labels() == ["forge", "repository"]
    end

    test "its label of a run's paths is repositories, the plural of the path's" do
      assert Software.paths_label() == "repositories"
    end

    test "its name is the modifier of its locales" do
      assert Software.name() == "software"
    end

    test "a work item needs a target, and its environment is prebuilt" do
      assert Software.target_required?()
      assert Software.prebuilds?()
    end

    test "a target may have a harness file" do
      assert Software.harness_file?()
    end

    test "a target has an address, a host name and an owner/name path with no segment led by a dash" do
      assert Software.check_target(%{system: "git.example.com", path: "acme/shop"}) == :ok

      for {system, path} <- [
            {"git.example.com", "shop"},
            {"git.example.com", "acme/shop/web"},
            {"git.example.com", "-acme/shop"},
            {"git.example.com", "acme/-shop"},
            {"git.example.com", "acme shop/web"},
            {".git.example.com", "acme/shop"},
            {"git..example.com", "acme/shop"},
            {"Git.Example.com", "acme/shop"}
          ] do
        assert Software.check_target(%{system: system, path: path}) == {:error, :target_invalid},
               inspect({system, path})
      end

      assert Software.check_target(%{system: nil, path: nil}) == {:error, :target_invalid}
    end

    test "a run gets QORY_RUN_SYSTEM and QORY_RUN_REPOSITORIES, the target first" do
      assert Software.run_variables(%{system: "git.example.com", path: "acme/shop"}, ["acme/lib"]) ==
               {:ok,
                %{
                  "QORY_RUN_SYSTEM" => "git.example.com",
                  "QORY_RUN_REPOSITORIES" => "acme/shop,acme/lib"
                }}

      assert Software.run_variables(%{system: "git.example.com", path: "-acme/shop"}, []) ==
               {:error, :repositories_invalid}
    end

    test "a session runs the full suite with write access, in a loop or on a first attempt, unless its entry has full_suite false" do
      workflow = %{"workflow" => "implement-changes"}
      first = %{"workflow" => "implement-changes", "first_attempt" => true}
      loop = %{"loop" => %{"rounds" => 3, "body" => [workflow]}}
      no_suite = %{"workflow" => "write-acceptance-checks", "full_suite" => false}

      for {level, entry, loop_entry, full_suite} <- [
            {:write, workflow, 0, true},
            {:write, no_suite, 0, false},
            {:write, Map.put(first, "full_suite", false), nil, false},
            {:write, Map.put(workflow, "full_suite", true), 0, true},
            {:write, loop, nil, true},
            {:write, first, nil, true},
            {:write, workflow, nil, false},
            {:write_no_push, first, 0, false},
            {:read, loop, nil, false}
          ] do
        assert Software.type_settings(%{level: level, entry: entry, loop_entry: loop_entry}) ==
                 %{"full_suite" => full_suite},
               inspect({level, entry, loop_entry})
      end
    end
  end

  describe "the registry" do
    test "names every domain by the name it gives itself, the software domain the default" do
      assert Domain.domains()["software"] == Software
      assert Domain.domains()["example"] == Example
      assert Domain.default() == Software
      assert "software" in Domain.names()
      assert "example" in Domain.names()

      for {name, domain} <- Domain.domains() do
        assert domain.name() == name
      end
    end

    test "offers the domains as choices, the default first, then the others by name" do
      assert Domain.choices() == [Software, Example]
      assert Enum.sort(Enum.map(Domain.choices(), & &1.name())) == Domain.names()
    end
  end

  describe "a domain's definition" do
    @harness %{
      "git" => "https://github.com/qoryai/harness",
      "ref" => "main",
      "stack" => "core"
    }

    test "each domain is a type Qory provides, with the Qory harness and no plan or pool" do
      for {domain, key} <- [
            {Software, "qory.software"},
            {Example, "qory.example"}
          ] do
        assert Domain.definition(domain) == %Definition{
                 key: key,
                 provided_by: "qory",
                 harness: @harness,
                 template: "software-factory",
                 model_plan: nil,
                 node_pool: nil
               }

        assert Domain.definition(domain) == domain.definition()
      end
    end

    test "known_type?/1 is true for the key of each domain's definition and for no other" do
      for {_name, domain} <- Domain.domains() do
        assert Domain.known_type?(Domain.definition(domain).key)
      end

      refute Domain.known_type?("customer-care")
      refute Domain.known_type?("software")
    end

    test "for_type/1 is the domain with the key of each definition, and nil for any other" do
      for {_name, domain} <- Domain.domains() do
        assert Domain.for_type(Domain.definition(domain).key) == domain
      end

      assert Domain.for_type("qory.example") == Example
      assert Domain.for_type("customer-care") == nil
      assert Domain.for_type("software") == nil
    end

    test "every domain there is has a definition, and no two share a key" do
      keys = for {_name, domain} <- Domain.domains(), do: Domain.definition(domain).key
      assert length(keys) == map_size(Domain.domains())
      assert keys == Enum.uniq(keys)
    end

    test "the harness is the Qory harness on its default branch, with no commit" do
      assert Software.definition().harness["ref"] == "main"
    end
  end

  describe "a domain's label and description" do
    test "the software domain is a software workspace, for work on code" do
      assert Software.label() == "Software workspace"

      assert Software.description() ==
               "For work on code. Each ticket needs a repository, and Qory reads the repository's code."
    end

    test "the software domain's label and description read the same in an example workspace's locale" do
      words =
        for locale <- ["en@software", "en@example"],
            do:
              Gettext.with_locale(ApiaryWeb.Gettext, locale, fn ->
                {Software.label(), Software.description()}
              end)

      assert words == List.duplicate({Software.label(), Software.description()}, 2)
    end
  end

  describe "a workspace's domain" do
    test "a new workspace is of the default domain, stored by name" do
      %{workspace: workspace} = sign_up_fixture()
      assert workspace.domain == "software"
      assert Repo.reload!(workspace).domain == "software"
      assert Domain.for_workspace(workspace) == Software
    end

    test "is read from the stored name the loaded workspace carries" do
      %{workspace: workspace} = sign_up_fixture()
      set_domain(workspace, "example")
      workspace = Repo.reload!(workspace)

      assert Domain.for_workspace(workspace) == Example

      assert Domain.target(workspace, %{"platform" => "ads.example", "account" => "42"}) ==
               {:ok, %{system: "ads.example", path: "42"}}

      assert Domain.target_labels(workspace) == ["platform", "account"]
    end

    test "without a workspace, or with a name no domain has, it is the default" do
      %{workspace: workspace} = sign_up_fixture()
      set_domain(workspace, "retired")

      assert Domain.for_workspace(Repo.reload!(workspace)) == Software
      assert Domain.for_workspace(%Workspace{domain: "retired"}) == Software
      assert Domain.for_workspace(nil) == Software
    end

    test "is chosen at creation among the domains there are" do
      changeset = Workspace.create_changeset(%Workspace{}, %{name: "Ops", domain: "example"})
      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :domain) == "example"

      changeset = Workspace.create_changeset(%Workspace{}, %{name: "Ops", domain: "unknown"})
      assert %{domain: ["is invalid"]} = errors_on(changeset)
    end

    test "a rename leaves the domain as it is" do
      changeset = Workspace.changeset(%Workspace{domain: "example"}, %{name: "Ops", domain: "x"})
      assert Ecto.Changeset.get_field(changeset, :domain) == "example"
    end
  end

  describe "a workspace's type" do
    test "a new workspace stores the key of its domain's definition" do
      %{workspace: workspace} = sign_up_fixture()
      assert workspace.type == "qory.software"
      assert Repo.reload!(workspace).type == "qory.software"
    end

    test "is set at creation from the chosen domain, and never from the attributes" do
      for {name, key} <- [
            {"software", "qory.software"},
            {"example", "qory.example"}
          ] do
        changeset =
          Workspace.create_changeset(%Workspace{domain: nil}, %{
            name: "Ops",
            domain: name,
            type: "acme.other"
          })

        assert changeset.valid?
        assert Ecto.Changeset.get_field(changeset, :type) == key
      end
    end

    test "is not set for a domain no module has" do
      changeset =
        Workspace.create_changeset(%Workspace{domain: nil}, %{name: "Ops", domain: "unknown"})

      refute changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :type) == nil
    end

    test "a rename leaves the type as it is" do
      changeset = Workspace.changeset(%Workspace{type: "qory.example"}, %{name: "Ops", type: "x"})
      assert Ecto.Changeset.get_field(changeset, :type) == "qory.example"
    end
  end

  describe "Apiary.Lingo.Domain" do
    test "target/2 asks the workspace's domain, and labels that are not a map name none" do
      workspace = %Workspace{domain: "software"}

      assert Domain.target(workspace, @labels) ==
               {:ok, %{system: "git.example.com", path: "acme/shop"}}

      assert Domain.target(workspace, %{"task" => "fix"}) == :none

      for labels <- [nil, "forge=git.example.com", [{"forge", "git.example.com"}], 7] do
        assert Domain.target(workspace, labels) == :none, inspect(labels)
      end
    end

    test "name/1 is the name of the workspace's domain, the default's for none or a retired one" do
      assert Domain.name(%Workspace{domain: "example"}) == "example"
      assert Domain.name(%Workspace{domain: "retired"}) == "software"
      assert Domain.name(nil) == "software"
    end

    test "target_labels/1 asks the workspace's domain" do
      assert Domain.target_labels(%Workspace{domain: "software"}) == Software.target_labels()
      assert Domain.target_labels(nil) == Software.target_labels()
    end

    test "paths_label/1 asks the workspace's domain, nil for a domain without one" do
      assert Domain.paths_label(%Workspace{domain: "software"}) == "repositories"
      assert Domain.paths_label(nil) == "repositories"
      assert Domain.paths_label(%Workspace{domain: "example"}) == nil
    end

    test "result_ref?/2 asks the workspace's domain: in the software domain a full commit id" do
      commit = String.duplicate("a1", 20)

      for workspace <- [%Workspace{domain: "software"}, nil] do
        assert Domain.result_ref?(workspace, commit)
        assert Domain.result_ref?(workspace, String.duplicate("a1", 32))

        for other <- ["reply-7", "main", String.upcase(commit), commit <> "a", commit <> "\n", ""],
            do: refute(Domain.result_ref?(workspace, other), inspect(other))
      end

      assert Domain.result_ref?(%Workspace{domain: "example"}, "reply-7")
      refute Domain.result_ref?(%Workspace{domain: "example"}, commit)
    end

    test "check_further/3 asks the workspace's domain, :ok for a domain without rules" do
      check = &Domain.check_further(%Workspace{domain: &1}, "acme/shop", ["acme/docs", "other/a"])

      assert check.("software") == {:error, {:other_owner, 2}}
      assert check.("example") == :ok
    end

    test "change_icon/2 gives the software domain's git icons, with each state's colour" do
      expected = %{
        open: {"lucide-git-pull-request-draft", "text-faint"},
        handed_over: {"lucide-git-pull-request", "text-success"},
        conflicts: {"lucide-git-merge-conflict", "text-caution"},
        failing: {"hero-x-mark-micro", "text-error"},
        behind: {"lucide-git-compare-arrows", "text-muted"},
        accepted: {"lucide-git-merge", "text-accepted"},
        closed: {"lucide-git-pull-request-closed", "text-error"}
      }

      for workspace <- [%Workspace{domain: "software"}, nil], {state, icon} <- expected do
        assert Domain.change_icon(workspace, state) == icon, inspect({workspace, state})
      end

      assert Map.keys(Software.change_icons()) |> Enum.sort() ==
               Map.keys(expected) |> Enum.sort()
    end

    test "change_icon/2 gives the general icons to a domain that names none, in the same colours" do
      refute function_exported?(Code.ensure_loaded!(Example), :change_icons, 0)

      expected = %{
        open: {"hero-ellipsis-horizontal-circle-micro", "text-faint"},
        handed_over: {"hero-paper-airplane-micro", "text-success"},
        conflicts: {"hero-exclamation-triangle-micro", "text-caution"},
        failing: {"hero-x-mark-micro", "text-error"},
        behind: {"hero-backward-micro", "text-muted"},
        accepted: {"hero-check-circle-micro", "text-accepted"},
        closed: {"hero-x-circle-micro", "text-error"}
      }

      for {state, icon} <- expected do
        assert Domain.change_icon(%Workspace{domain: "example"}, state) == icon, inspect(state)
      end
    end

    test "change_icon/2 gives running checks no icon and the amber, in every domain" do
      for workspace <- [%Workspace{domain: "software"}, %Workspace{domain: "example"}, nil] do
        assert Domain.change_icon(workspace, :running) == {nil, "text-caution"}
      end
    end

    test "change_icon/2 takes only a state there is" do
      assert_raise FunctionClauseError, fn ->
        Domain.change_icon(%Workspace{domain: "software"}, :merged)
      end
    end

    test "target_required?/1 and prebuilds?/1 ask the workspace's domain" do
      assert Domain.target_required?(%Workspace{domain: "software"})
      assert Domain.target_required?(nil)
      refute Domain.target_required?(%Workspace{domain: "example"})
      assert Domain.prebuilds?(%Workspace{domain: "software"})
      refute Domain.prebuilds?(%Workspace{domain: "example"})
    end

    test "harness_file?/1 asks the workspace's domain" do
      assert Domain.harness_file?(%Workspace{domain: "software"})
      assert Domain.harness_file?(nil)
      refute Domain.harness_file?(%Workspace{domain: "example"})
    end

    test "type_settings/2 reads the workspace's domain: full_suite in software, none in example" do
      write = %{level: :write, entry: %{"workflow" => "implement-changes"}, loop_entry: 0}

      assert Domain.type_settings(%Workspace{domain: "software"}, write) == %{
               "full_suite" => true
             }

      assert Domain.type_settings(nil, write) == %{"full_suite" => true}
      assert Domain.type_settings(%Workspace{domain: "example"}, write) == nil
    end

    test "type_settings_values/1 lists every value a domain's runs can have: both full_suite values in software, none in example" do
      assert Domain.type_settings_values(Software) == [
               %{"full_suite" => true},
               %{"full_suite" => false}
             ]

      assert Domain.type_settings_values(Example) == []
    end

    test "software's type_settings_values/0 are the values type_settings/1 returns, each one" do
      entries = [
        %{"workflow" => "implement-changes"},
        %{"workflow" => "implement-changes", "first_attempt" => true},
        %{"loop" => %{}}
      ]

      returned =
        for level <- [:read, :write_no_push, :write],
            entry <- entries,
            loop_entry <- [nil, 0],
            into: MapSet.new(),
            do: Software.type_settings(%{level: level, entry: entry, loop_entry: loop_entry})

      assert returned == MapSet.new(Software.type_settings_values())
    end

    test "pushes?/1, target_noun/1 and copy_noun/1 return the values of the workspace's domain" do
      assert Domain.pushes?(%Workspace{domain: "software"})
      assert Domain.pushes?(%Workspace{domain: "example"})
      assert Domain.target_noun(%Workspace{domain: "software"}) == "repository"
      assert Domain.target_noun(%Workspace{domain: "example"}) == "account"
      assert Domain.copy_noun(nil) == "checkout"
      assert Domain.copy_noun(%Workspace{domain: "example"}) == "copy"
    end

    test "check_target/2 refuses no target only where the domain needs one" do
      assert Domain.check_target(%Workspace{domain: "software"}, nil) == {:error, :no_target}
      assert Domain.check_target(%Workspace{domain: "example"}, nil) == :ok

      target = %{
        adapter_id: Ecto.UUID.generate(),
        collection_external_ref: "C_1",
        system: "ads.example.com",
        path: "accounts/1234/campaigns"
      }

      assert Domain.check_target(%Workspace{domain: "software"}, target) ==
               {:error, :target_invalid}

      assert Domain.check_target(%Workspace{domain: "example"}, target) == :ok

      # A place with no address: a target of the example domain, no repository.
      no_address = %{target | system: nil, path: nil}

      assert Domain.check_target(%Workspace{domain: "software"}, no_address) ==
               {:error, :target_invalid}

      assert Domain.check_target(%Workspace{domain: "example"}, no_address) == :ok
    end

    test "run_variables/3 gives none without a target or an address, else asks the workspace's domain" do
      assert Domain.run_variables(%Workspace{domain: "software"}, nil, []) == {:ok, nil}

      keyed = %{adapter_id: Ecto.UUID.generate(), collection_external_ref: "Q_support"}

      assert Domain.run_variables(
               %Workspace{domain: "software"},
               Map.merge(keyed, %{system: nil, path: nil}),
               []
             ) == {:ok, nil}

      assert {:ok, %{"QORY_RUN_SYSTEM" => "git.example.com"}} =
               Domain.run_variables(
                 %Workspace{domain: "software"},
                 %{system: "git.example.com", path: "acme/shop"},
                 []
               )

      assert Domain.run_variables(
               %Workspace{domain: "example"},
               %{system: "ads.example.com", path: "accounts/1234"},
               []
             ) == {:ok, nil}
    end

    test "serves?/2: an adapter that lists no domains serves every workspace" do
      assert Domain.serves?(nil, %Workspace{domain: "example"})
      assert Domain.serves?(["software"], %Workspace{domain: "software"})
      refute Domain.serves?(["software"], %Workspace{domain: "example"})
      assert Domain.serves?(["marketing", "example"], %Workspace{domain: "example"})
      # A stored name no domain has reads the default, as every read of it does.
      assert Domain.serves?(["software"], %Workspace{domain: "retired"})
    end

    test "host?/1 is a host name with no empty label" do
      assert Domain.host?("git.example.com")
      assert Domain.host?("localhost")

      for system <- ["", ".a", "a.", "a..b", "A.b", "a_b", String.duplicate("a", 254), nil, 7] do
        refute Domain.host?(system), inspect(system)
      end
    end
  end

  defp set_domain(%Workspace{id: id}, name),
    do: Repo.update_all(from(w in Workspace, where: w.id == ^id), set: [domain: name])
end
