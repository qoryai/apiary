defmodule Apiary.Harnesses.ReaderTest do
  # The reader of qory's harness files, against the fixture set under
  # test/fixtures/harness/v1/sources/ and against hand-written refusals of each limit.
  use ExUnit.Case, async: true

  alias Apiary.Harnesses.Reader
  alias Apiary.Kinds.Budget

  @sources Path.expand("../../fixtures/harness/v1/sources", __DIR__)

  defp source(path), do: File.read!(Path.join(@sources, path))

  @harness "https://code.example.com/example-org/harness"
  @modules "https://code.example.com/example-org/modules"

  describe "harness/1" do
    test "reads a base by export" do
      assert {:ok, %{"extends" => base, "target" => %{"runtime" => "claude"}}} =
               Reader.harness(source("extends-export/qory.yaml"))

      assert base == %{"git" => @harness, "ref" => "v2.4.0", "stack" => "web"}
    end

    test "reads a base by a folder of a remote source" do
      assert {:ok, %{"extends" => base}} = Reader.harness(source("extends-git-path/qory.yaml"))

      assert base == %{
               "git" => @harness,
               "ref" => "0123456789abcdef0123456789abcdef01234567",
               "path" => "stacks/web"
             }
    end

    test "reads a base at the root of a remote source" do
      assert {:ok, %{"extends" => %{"git" => @harness, "ref" => "main"} = base}} =
               Reader.harness(source("extends-root/qory.yaml"))

      assert map_size(base) == 2
    end

    test "reads a base by path" do
      assert {:ok, %{"extends" => %{"path" => "./harness/stacks/web"}}} =
               Reader.harness(source("extends-path/qory.yaml"))
    end

    test "reads modules by name, by path, by git and by export" do
      assert {:ok, %{"modules" => [%{"name" => "app"}]}} =
               Reader.harness(source("modules-by-name/qory.yaml"))

      assert {:ok, %{"modules" => [%{"name" => "team", "source" => %{"path" => "./harness"}}]}} =
               Reader.harness(source("modules-by-path/qory.yaml"))

      assert {:ok, %{"modules" => [%{"source" => git, "variant" => "claude"}]}} =
               Reader.harness(source("modules-by-git/qory.yaml"))

      assert git == %{"git" => @modules, "ref" => "v1.0.0", "path" => "modules/review"}

      assert {:ok, %{"modules" => [module]}} =
               Reader.harness(source("modules-by-export/qory.yaml"))

      assert module == %{
               "name" => "marketing",
               "source" => %{"git" => @harness, "ref" => "v2.4.0", "module" => "marketing"},
               "only" => %{"skills" => ["campaign"]}
             }
    end

    test "reads the second name of the file as the first" do
      assert {:ok, %{"extends" => %{"stack" => "web"}}} =
               Reader.harness(source("harness-name/harness.yaml"))
    end

    test "a section with machine harness settings alone, no section and an empty file are :none" do
      assert Reader.harness(source("machine-harness-settings-only/qory.yaml")) == :none
      assert Reader.harness(source("no-harness/qory.yaml")) == :none
      assert Reader.harness("") == :none
      assert Reader.harness("# a comment only\n") == :none
      assert Reader.harness("harness:\n") == :none
      assert Reader.harness("harness: {}\n") == :none
    end

    test "a section with any key beside the machine harness settings is returned as written" do
      assert {:ok, %{"runtime" => "claude", "target" => %{"runtime" => "claude"}}} =
               Reader.harness("harness:\n  runtime: claude\n  target: {runtime: claude}\n")
    end

    test "refuses a harness section that is not a mapping, and a file that is not one" do
      assert Reader.harness("harness: [a]\n") == {:error, :invalid_harness}
      assert Reader.harness("harness: text\n") == {:error, :invalid_harness}
      assert Reader.harness("- a\n") == {:error, :not_a_mapping}
    end
  end

  describe "stack_modules/1" do
    test "reads the modules of a qory-stack.yaml" do
      assert {:ok, [core, review, lint]} = Reader.stack_modules(source("stack/qory-stack.yaml"))
      assert core == %{"name" => "core"}

      assert review["source"] == %{
               "git" => @modules,
               "ref" => "v1.0.0",
               "path" => "modules/review"
             }

      assert lint["source"] == %{"git" => @modules, "ref" => "v1.0.0", "module" => "lint"}
    end

    test "refuses a stack without modules, or with a module that is not a mapping" do
      assert Reader.stack_modules("name: web\n") == {:error, :invalid_stack}
      assert Reader.stack_modules("modules: []\n") == {:error, :invalid_stack}
      assert Reader.stack_modules("modules: [core]\n") == {:error, :invalid_stack}
      assert Reader.stack_modules("") == {:error, :invalid_stack}
    end
  end

  describe "stack/1, workflow_access/2 and workflow_plan/2" do
    @modules "modules:\n  - source: {path: core}\n"

    test "reads the workflows as written, an empty map for none or for another value" do
      assert {:ok, %{modules: [%{"source" => %{"path" => "core"}}], workflows: workflows}} =
               Reader.stack(@modules <> "workflows:\n  explore: {access: write}\n")

      assert workflows == %{"explore" => %{"access" => "write"}}

      for rest <- ["", "workflows:\n", "workflows: [explore]\n", "workflows: explore\n"] do
        assert {:ok, %{workflows: %{}}} = Reader.stack(@modules <> rest), rest
      end

      assert Reader.stack("workflows: {}\n") == {:error, :invalid_stack}
    end

    test "a workflow declares write with access: write, write-no-push with access: write-no-push, and read otherwise" do
      workflows = %{
        "explore" => %{"access" => "write"},
        "verify" => %{"access" => "write-no-push"},
        "review" => %{"access" => "read"},
        "fix" => %{"tier" => "thinking"},
        "plan" => %{"access" => "admin"},
        "test" => "write"
      }

      assert Reader.workflow_access(workflows, "explore") == :write
      assert Reader.workflow_access(workflows, "verify") == :write_no_push

      for name <- ~w(review fix plan test absent),
          do: assert(Reader.workflow_access(workflows, name) == :read, name)

      assert Reader.workflow_access(%{}, "explore") == :read
    end

    test "workflow_plan/2 is the plan type of a workflow, nil for none or an invalid value" do
      workflows = %{
        "explore" => %{"plan" => "build-plan"},
        "verify" => %{"plan" => "plan9", "access" => "write"},
        "review" => %{"plan" => "a-b-c-1"},
        "fix" => %{"time_limit" => "45m"},
        "upper" => %{"plan" => "Build-Plan"},
        "underscore" => %{"plan" => "build_plan"},
        "leading" => %{"plan" => "-plan"},
        "digit" => %{"plan" => "9-plan"},
        "trailing" => %{"plan" => "plan-"},
        "double" => %{"plan" => "build--plan"},
        "blank" => %{"plan" => ""},
        "newline" => %{"plan" => "plan\n"},
        "long" => %{"plan" => String.duplicate("a", 65)},
        "number" => %{"plan" => 7},
        "list" => %{"plan" => ["build-plan"]},
        "null" => %{"plan" => nil},
        "text" => "build-plan"
      }

      assert Reader.workflow_plan(workflows, "explore") == "build-plan"
      assert Reader.workflow_plan(workflows, "verify") == "plan9"
      assert Reader.workflow_plan(workflows, "review") == "a-b-c-1"

      for name <-
            ~w(fix upper underscore leading digit trailing double blank newline long number list null text absent),
          do: assert(Reader.workflow_plan(workflows, name) == nil, name)

      assert Reader.workflow_plan(%{}, "explore") == nil
    end

    test "workflow_plan/2 takes a type of 64 bytes" do
      type = String.duplicate("a", 64)
      assert Reader.workflow_plan(%{"explore" => %{"plan" => type}}, "explore") == type
    end

    test "workflow_name/2 and workflow_names/1 read each name, trimmed, by id, up to 60 characters" do
      workflows = %{
        "plan" => %{"name" => " Plan implementation ", "access" => "write"},
        "blank" => %{"name" => "  "},
        "number" => %{"name" => 7},
        "none" => %{"access" => "read"},
        "empty" => nil,
        "longest" => %{"name" => String.duplicate("é", 60)},
        "long" => %{"name" => String.duplicate("é", 61)},
        "tab" => %{"name" => "Plan\timplementation"},
        "line" => %{"name" => "Plan\nimplementation"},
        "separator" => %{"name" => "Plan\u2028implementation"}
      }

      assert Reader.workflow_name(workflows, "plan") == "Plan implementation"
      assert Reader.workflow_name(workflows, "longest") == String.duplicate("é", 60)

      # Too long, or with a control character: none, so the page shows the id.
      for id <- ["blank", "number", "none", "empty", "absent", "long", "tab", "line", "separator"],
          do: assert(Reader.workflow_name(workflows, id) == nil)

      assert Reader.workflow_names(workflows) == %{
               "plan" => "Plan implementation",
               "longest" => String.duplicate("é", 60)
             }
    end

    test "non_judging/1 lists the workflows with judges: false, and no other value" do
      workflows = %{
        "verify-a-ticket" => %{"access" => "write-no-push", "judges" => false},
        "implement-changes" => %{"judges" => false},
        "review-changes" => %{"judges" => true},
        "absent" => %{"access" => "read"},
        "text" => %{"judges" => "false"},
        "zero" => %{"judges" => 0},
        "null" => %{"judges" => nil},
        "list" => [%{"judges" => false}],
        "empty" => nil
      }

      assert Reader.non_judging(workflows) == ["implement-changes", "verify-a-ticket"]
      assert Reader.non_judging(%{}) == []
    end

    test "non_judging/1 reads judges: false from a stack file as written" do
      stack = "workflows:\n  verify: {judges: false}\n  review: {judges: \"false\"}\n  fix: {}\n"
      assert {:ok, %{workflows: workflows}} = Reader.stack(@modules <> stack)
      assert Reader.non_judging(workflows) == ["verify"]
    end

    test "workflow_levels/1 is the level of each listed workflow, by name" do
      workflows = %{
        "explore" => %{"access" => "write"},
        "verify" => %{"access" => "write-no-push"},
        "review" => %{"access" => "read"},
        "fix" => %{"tier" => "thinking"}
      }

      assert Reader.workflow_levels(workflows) ==
               %{
                 "explore" => :write,
                 "verify" => :write_no_push,
                 "review" => :read,
                 "fix" => :read
               }

      assert Reader.workflow_levels(%{}) == %{}
    end

    test "workflow_tiers/1 is the tier of each workflow that names one, by name" do
      stack =
        "workflows:\n  verify-implementation: {tier: balanced}\n  explore: {tier: light}\n" <>
          "  review: {tier: thinking}\n  fix: {access: write}\n  old: {tier: fast}\n"

      assert {:ok, %{workflows: workflows}} = Reader.stack(@modules <> stack)

      assert Reader.workflow_tiers(workflows) == %{
               "verify-implementation" => "balanced",
               "explore" => "light",
               "review" => "thinking"
             }

      assert Reader.workflow_tiers(%{}) == %{}
    end
  end

  describe "exports/1" do
    test "reads the stacks a root file exports, and where they are" do
      assert {:ok, %{dir: nil, stacks: ["web", "api"], modules: ["core"]} = root} =
               Reader.exports(source("exports-root/qory.yaml"))

      assert Reader.stack_file(root, "web") == "stacks/web/qory-stack.yaml"

      assert {:ok, %{dir: "./harness", stacks: ["web"], modules: ["core", "marketing"]} = dir} =
               Reader.exports(source("exports-dir/qory.yaml"))

      assert Reader.stack_file(dir, "web") == "./harness/stacks/web/qory-stack.yaml"

      assert {:ok,
              %{dir: %{"stacks" => "delivered/stacks"}, stacks: ["web"], modules: ["core"]} = map} =
               Reader.exports(source("exports-dir-map/harness.yaml"))

      assert Reader.stack_file(map, "web") == "delivered/stacks/web/qory-stack.yaml"
    end

    test "a file that lists no modules exports none" do
      assert Reader.exports("exports: {stacks: [web]}\n") ==
               {:ok, %{dir: nil, stacks: ["web"], modules: [], paths: %{}}}

      assert Reader.exports("exports:\n  stacks: [web]\n  modules:\n") ==
               {:ok, %{dir: nil, stacks: ["web"], modules: [], paths: %{}}}
    end

    test "a file without exports is :none" do
      assert Reader.exports(source("extends-export/qory.yaml")) == :none
      assert Reader.exports("") == :none
    end

    test "reads modules that are not a list of text as :invalid, and the section still reads" do
      for modules <- ["[1]", "[0x10]", "[core, 1]", "core", "false", "1", "{core: 1}"] do
        assert Reader.exports("exports:\n  stacks: [web]\n  modules: #{modules}\n") ==
                 {:ok, %{dir: nil, stacks: ["web"], modules: :invalid, paths: %{}}},
               modules
      end
    end

    test "reads a module listed with a path, and a list of both forms" do
      assert Reader.exports(
               "exports:\n  modules:\n    - {name: nextjs, path: software-factory/plugins/nextjs}\n"
             ) ==
               {:ok,
                %{
                  dir: nil,
                  stacks: [],
                  modules: ["nextjs"],
                  paths: %{"nextjs" => "software-factory/plugins/nextjs"}
                }}

      root = """
      exports:
        modules:
          - core
          - software-factory
          - name: nextjs
            path: software-factory/plugins/nextjs
          - {name: redis, path: .tools/redis@7}
      """

      assert {:ok, %{modules: ["core", "software-factory", "nextjs", "redis"], paths: paths}} =
               Reader.exports(root)

      assert paths == %{
               "nextjs" => "software-factory/plugins/nextjs",
               "redis" => ".tools/redis@7"
             }
    end

    test "reads modules as :invalid for a map entry with a wrong key, name or path" do
      for entry <- [
            "{name: nextjs}",
            "{path: plugins/nextjs}",
            "{name: nextjs, path: plugins/nextjs, ref: main}",
            "{name: nextjs, path: ''}",
            "{name: nextjs, path: ~}",
            "{name: ~, path: plugins/nextjs}",
            "{name: 1, path: plugins/nextjs}",
            "{name: nextjs, path: 1}",
            "{name: '', path: plugins/nextjs}",
            "{name: a/b, path: plugins/nextjs}",
            "{name: .nextjs, path: plugins/nextjs}",
            "{name: nextjs@1, path: plugins/nextjs}",
            "{name: nextjs, path: /plugins/nextjs}",
            "{name: nextjs, path: ../nextjs}",
            "{name: nextjs, path: plugins/../nextjs}",
            "{name: nextjs, path: ./nextjs}",
            "{name: nextjs, path: plugins/nextjs/}",
            "{name: nextjs, path: plugins//nextjs}",
            "{name: nextjs, path: '..'}",
            "{name: nextjs, path: 'plugins\\\\nextjs'}",
            "[nextjs]"
          ] do
        assert Reader.exports("exports:\n  stacks: [web]\n  modules: [core, #{entry}]\n") ==
                 {:ok, %{dir: nil, stacks: ["web"], modules: :invalid, paths: %{}}},
               entry
      end
    end

    test "reads modules as :invalid where the name of a map entry is listed again" do
      for modules <- [
            "[nextjs, {name: nextjs, path: a/nextjs}]",
            "[{name: nextjs, path: a/nextjs}, nextjs]",
            "[{name: nextjs, path: a/nextjs}, {name: nextjs, path: b/nextjs}]"
          ] do
        assert {:ok, %{modules: :invalid, paths: %{}}} =
                 Reader.exports("exports:\n  modules: #{modules}\n"),
               modules
      end

      # A name listed twice without a map keeps the list, as before.
      assert {:ok, %{modules: ["a", "b", "a"], paths: %{}}} =
               Reader.exports("exports:\n  modules: [a, b, a]\n")
    end

    test "refuses exports of the wrong shape" do
      assert Reader.exports("exports: [web]\n") == {:error, :invalid_exports}
      assert Reader.exports("exports: {stacks: web}\n") == {:error, :invalid_exports}
      assert Reader.exports("exports: {stacks: [1]}\n") == {:error, :invalid_exports}
      assert Reader.exports("exports: {dir: {stacks: a}}\n") == {:error, :invalid_exports}
      assert Reader.exports("exports: {dir: ''}\n") == {:error, :invalid_exports}

      assert Reader.exports("exports: {dir: {stacks: a, modules: b, templates: c}}\n") ==
               {:error, :invalid_exports}
    end
  end

  describe "module_file/3" do
    test "is in modules/<name> with no dir" do
      {:ok, exports} = Reader.exports(source("exports-root/qory.yaml"))

      assert Reader.module_file(exports, "core", "process.yaml") ==
               {:ok, "modules/core/process.yaml"}
    end

    test "is in <dir>/modules/<name> with a dir of one folder" do
      {:ok, exports} = Reader.exports(source("exports-dir/qory.yaml"))

      assert Reader.module_file(exports, "marketing", "process.yaml") ==
               {:ok, "harness/modules/marketing/process.yaml"}
    end

    test "is in <modules>/<name> with a dir map" do
      {:ok, exports} = Reader.exports(source("exports-dir-map/harness.yaml"))

      assert Reader.module_file(exports, "core", "process.yaml") ==
               {:ok, "delivered/modules/core/process.yaml"}
    end

    test "cleans the folder as qory does" do
      for {dir, folder} <- [
            {".", "modules"},
            {"./harness/", "harness/modules"},
            {"a/./b", "a/b/modules"},
            {"a//b", "a/b/modules"},
            {"a/../b", "b/modules"},
            {"a/..", "modules"},
            {%{"stacks" => "s", "modules" => "."}, nil},
            {%{"stacks" => "s", "modules" => "./lib/modules"}, "lib/modules"},
            {%{"stacks" => "s", "modules" => "lib/../delivered"}, "delivered"}
          ] do
        path = Path.join(List.wrap(folder) ++ ["core", "process.yaml"])
        assert Reader.module_file(%{dir: dir}, "core", "process.yaml") == {:ok, path}
      end
    end

    test "refuses a dir that is absolute or leads outside the source" do
      for modules <- ["/etc", "//etc", "/", "..", "../up", "../..", "a/../..", "./.."] do
        assert Reader.module_file(%{dir: %{"stacks" => "s", "modules" => modules}}, "x", "f") ==
                 {:error, :invalid_dir},
               modules
      end

      for dir <- ["/etc", "/", "..", "../..", "../up", "a/../..", "a/../../b"] do
        assert Reader.module_file(%{dir: dir}, "x", "f") == {:error, :invalid_dir}, dir
      end

      # The name and the file are refused first, whatever the dir.
      assert Reader.module_file(%{dir: "/etc"}, "..", "f") == {:error, :invalid_name}
      assert Reader.module_file(%{dir: "/etc"}, "x", "..") == {:error, :invalid_file}
    end

    test "refuses a name that is not one path segment" do
      {:ok, exports} = Reader.exports(source("exports-root/qory.yaml"))

      for name <- ["", ".", "..", "../core", "core/..", "a/b", "a\\b", ".hidden", "core@v1"],
          do: assert(Reader.module_file(exports, name, "process.yaml") == {:error, :invalid_name})
    end

    test "is in the folder of the path for a module listed with a path" do
      root = """
      exports:
        modules:
          - software-factory
          - {name: nextjs, path: software-factory/plugins/nextjs}
      """

      {:ok, exports} = Reader.exports(root)

      assert Reader.module_file(exports, "nextjs", "process.yaml") ==
               {:ok, "modules/software-factory/plugins/nextjs/process.yaml"}

      assert Reader.module_file(exports, "software-factory", "process.yaml") ==
               {:ok, "modules/software-factory/process.yaml"}

      {:ok, exports} =
        Reader.exports("exports:\n  dir: ./harness\n" <> String.trim_leading(root, "exports:\n"))

      assert Reader.module_file(exports, "nextjs", "process.yaml") ==
               {:ok, "harness/modules/software-factory/plugins/nextjs/process.yaml"}

      map_dir = "exports:\n  dir: {stacks: s, modules: delivered/./modules}\n"
      {:ok, exports} = Reader.exports(map_dir <> String.trim_leading(root, "exports:\n"))

      assert Reader.module_file(exports, "nextjs", "process.yaml") ==
               {:ok, "delivered/modules/software-factory/plugins/nextjs/process.yaml"}
    end

    test "refuses a file outside the module's folder" do
      {:ok, exports} = Reader.exports(source("exports-root/qory.yaml"))

      for file <- ["", "..", "../qory.yaml", "a/../../b", "/etc/passwd", "./process.yaml", "a\\b"],
          do: assert(Reader.module_file(exports, "core", file) == {:error, :invalid_file}, file)

      assert Reader.module_file(exports, "core", "skills/review/SKILL.md") ==
               {:ok, "modules/core/skills/review/SKILL.md"}
    end
  end

  describe "template/1" do
    @template "factory/modules/support-desk/process.yaml"

    test "reads a factory's process.yaml" do
      {:ok, exports} = Reader.exports(source("factory/qory.yaml"))
      assert exports.modules == ["support-desk"]

      assert {:ok, path} = Reader.module_file(exports, "support-desk", "process.yaml")
      assert "factory/" <> path == @template

      assert {:ok, template} = Reader.template(source(@template))

      assert %{
               name: "Support desk",
               summary: "Agents draft answers to support tickets. A person checks each answer.",
               type: "qory.software",
               stack: "support",
               process: %{"schema" => "qory.process/v1", "stages" => [answer, check]}
             } = template

      assert template.description =~ ~r/^Each ticket goes through two stages\./
      assert answer["name"] == "Answer"
      assert check["gate"] == %{"kind" => "person", "approvers" => "members"}
    end

    test "leaves the process's other keys to the caller" do
      text = String.replace(source(@template), "  stages:\n", "  machine: default\n  stages:\n")
      assert {:ok, %{process: %{"machine" => "default"}}} = Reader.template(text)
    end

    test "takes any machine type key, the process's and an entry's, as the file has it" do
      text = String.replace(source(@template), "  stages:\n", "  machine: large\n  stages:\n")
      assert {:ok, %{process: %{"machine" => "large"}}} = Reader.template(text)

      text =
        String.replace(
          source(@template),
          "- workflow: draft-an-answer\n",
          "- workflow: draft-an-answer\n          machine: browser\n"
        )

      assert text != source(@template)
      assert {:ok, %{process: process}} = Reader.template(text)

      assert %{"workflow" => "draft-an-answer", "machine" => "browser"} in Apiary.MachineTypes.entries(
               process
             )

      text =
        String.replace(
          source(@template),
          "- workflow: draft-an-answer\n",
          "- workflow: draft-an-answer\n          machine: default\n"
        )

      assert {:ok, _template} = Reader.template(text)
    end

    test "refuses a file without each key" do
      for key <- ~w(apiVersion name summary description type stack process),
          do: assert(Reader.template(without(key)) == {:error, :invalid_template}, key)
    end

    test "refuses a key of the wrong type or value" do
      for {key, value} <- [
            {"apiVersion", "qory.dev/v1"},
            {"name", "60"},
            {"name", "[Support desk]"},
            {"summary", "{text: x}"},
            {"description", "true"},
            {"type", "1"},
            {"stack", "[support]"},
            {"process", "qory.process/v1"},
            {"process", "[]"}
          ],
          do: assert(Reader.template(with_value(key, value)) == {:error, :invalid_template}, key)
    end

    test "refuses a key the schema does not define" do
      assert Reader.template(source(@template) <> "version: 2\n") == {:error, :invalid_template}
    end

    test "refuses a text over its limit, counted in characters" do
      assert {:ok, _template} = Reader.template(with_value("name", String.duplicate("é", 60)))

      assert Reader.template(with_value("name", String.duplicate("é", 61))) ==
               {:error, :invalid_template}

      # 60 characters of an e and a combining accent: 30 graphemes, 60 code points.
      assert {:ok, _template} =
               Reader.template(with_value("name", String.duplicate("e\u0301", 30)))

      assert Reader.template(with_value("name", String.duplicate("e\u0301", 31))) ==
               {:error, :invalid_template}

      words = fn count -> Enum.map_join(1..count, " ", &"w#{&1}") end
      assert {:ok, _template} = Reader.template(with_value("description", words.(80)))

      assert Reader.template(with_value("description", words.(81))) ==
               {:error, :invalid_template}
    end

    test "reads every Unicode space as white space, as qory's check of the file does" do
      for space <- [" ", "\u00A0", "\u2003", "\u3000"] do
        for key <- ~w(name summary description type) do
          assert Reader.template(with_value(key, ~s("#{space}"))) == {:error, :invalid_template},
                 key
        end

        words = Enum.map_join(1..81, space, &"w#{&1}")
        assert Reader.template(with_value("description", words)) == {:error, :invalid_template}
      end

      # 80 words with those spaces between them.
      words = Enum.map_join(1..80, "\u00A0", &"w#{&1}")
      assert {:ok, %{description: ^words}} = Reader.template(with_value("description", words))
    end

    test "refuses a stack that is not one name" do
      for stack <- ["../support", "a/b", ".support", "support@v1"],
          do: assert(Reader.template(with_value("stack", stack)) == {:error, :invalid_template})
    end

    test "refuses a workflow of a stage that is not one line" do
      for workflow <- [~s(""), ~s("  "), ~s("a\\nb")] do
        text =
          String.replace(source(@template), "workflow: draft-an-answer", "workflow: " <> workflow)

        assert Reader.template(text) == {:error, :invalid_template}, workflow

        text =
          String.replace(source(@template), "workflow: check-the-tone", "workflow: " <> workflow)

        assert Reader.template(text) == {:error, :invalid_template}, workflow
      end
    end

    test "refuses a stage name with a line break" do
      text = String.replace(source(@template), "name: Answer", ~s(name: "Ans\\nwer"))
      assert Reader.template(text) == {:error, :invalid_template}
    end

    test "refuses a file the reader's limits refuse, or one that is not a mapping" do
      assert Reader.template("- a\n") == {:error, :invalid_template}
      assert Reader.template("") == {:error, :invalid_template}
      assert Reader.template("a: &x 1\n") == {:error, :alias}
    end

    test "returns nil for artifact_types when the key is absent" do
      assert {:ok, %{artifact_types: nil}} = Reader.template(source(@template))
    end

    test "returns artifact_types as written" do
      text = """
      artifact_types:
        - name: screenshot
        - name: reply-draft
          base_view: document
          size_limit: 65536
          max_files: 1
        - name: customer-facts
          base_view: structured
          size_limit: 65536
          max_files: 1
          json_schema:
            type: object
            required: [customer]
      """

      assert {:ok, template} = Reader.template(source(@template) <> text)

      assert template.artifact_types == [
               %{"name" => "screenshot"},
               %{
                 "name" => "reply-draft",
                 "base_view" => "document",
                 "size_limit" => 65_536,
                 "max_files" => 1
               },
               %{
                 "name" => "customer-facts",
                 "base_view" => "structured",
                 "size_limit" => 65_536,
                 "max_files" => 1,
                 "json_schema" => %{"type" => "object", "required" => ["customer"]}
               }
             ]
    end

    test "takes an empty artifact_types list" do
      assert {:ok, %{artifact_types: []}} = Reader.template(with_value("artifact_types", "[]"))
    end

    test "takes a name alone: the schema has no list of standard types" do
      for name <- ["screenshot", "not-a-standard-type", String.duplicate("a", 64)] do
        assert {:ok, %{artifact_types: [%{"name" => ^name}]}} =
                 Reader.template(with_types("{name: #{name}}"))
      end
    end

    test "takes withdrawable beside a standard name or a custom definition" do
      text = """
      artifact_types:
        - name: mockup
          withdrawable: false
        - name: screenshot
          withdrawable: true
        - name: reply-draft
          base_view: document
          size_limit: 65536
          max_files: 1
          withdrawable: false
      """

      assert {:ok, template} = Reader.template(source(@template) <> text)

      assert [
               %{"name" => "mockup", "withdrawable" => false},
               %{"name" => "screenshot", "withdrawable" => true},
               %{"name" => "reply-draft", "withdrawable" => false}
             ] = template.artifact_types
    end

    test "takes audience people or agents beside a standard name or a definition, no other value" do
      text = """
      artifact_types:
        - name: mockup
          audience: agents
        - name: screenshot
          audience: people
          withdrawable: false
        - name: reply-draft
          base_view: document
          size_limit: 65536
          max_files: 1
          audience: agents
      """

      assert {:ok, template} = Reader.template(source(@template) <> text)

      assert [
               %{"name" => "mockup", "audience" => "agents"},
               %{"name" => "screenshot", "audience" => "people", "withdrawable" => false},
               %{"name" => "reply-draft", "audience" => "agents"}
             ] = template.artifact_types

      for value <- ["machines", "Agents", "true", "''"] do
        assert {:error, {:invalid_artifact_type, "mockup"}} =
                 "{name: mockup, audience: #{value}}" |> with_types() |> read()
      end
    end

    test "refuses withdrawable that is not a boolean, and a standard name with another key" do
      for entry <- [
            "{name: mockup, withdrawable: no-thanks}",
            "{name: mockup, withdrawable: 0}",
            "{name: mockup, withdrawable: false, base_view: image}",
            "{name: mockup, withdrawable: false, size_limit: 10}"
          ] do
        assert {:error, {:invalid_artifact_type, "mockup"}} = entry |> with_types() |> read()
      end
    end

    test "takes a custom type of each base view, up to its most" do
      for {view, most} <- [
            {"document", 10_485_760},
            {"image", 52_428_800},
            {"video", 2_147_483_648},
            {"file", 1_073_741_824}
          ] do
        entry = "{name: draft, base_view: #{view}, size_limit: #{most}, max_files: 20}"

        assert {:ok, %{artifact_types: [%{"size_limit" => ^most}]}} =
                 entry |> with_types() |> read()

        entry = "{name: draft, base_view: #{view}, size_limit: #{most + 1}, max_files: 20}"

        assert entry |> with_types() |> read() == {:error, {:invalid_artifact_type, "draft"}},
               view
      end

      entry =
        "{name: facts, base_view: structured, size_limit: 1048576, max_files: 1, json_schema: {}}"

      assert {:ok, %{artifact_types: [%{"json_schema" => %{}}]}} = entry |> with_types() |> read()

      entry =
        "{name: facts, base_view: structured, size_limit: 1048577, max_files: 1, json_schema: {}}"

      assert entry |> with_types() |> read() == {:error, {:invalid_artifact_type, "facts"}}
    end

    test "refuses an entry with no name as text, and the refusal has no name" do
      for entry <- [
            "screenshot",
            "1",
            "{}",
            "{base_view: document, size_limit: 1, max_files: 1}",
            "{name: 1}"
          ] do
        assert entry |> with_types() |> read() == {:error, :invalid_template}, entry
      end
    end

    test "refuses a name of no type's form, and the refusal has the name" do
      for name <- [
            "Screenshot",
            "3d-model",
            "a--b",
            "-a",
            "a\nb",
            "a\n",
            String.duplicate("a", 63) <> "-"
          ] do
        assert ("{name: " <> Jason.encode!(name) <> "}") |> with_types() |> read() ==
                 {:error, {:invalid_artifact_type, name}}
      end
    end

    test "a refused name is cut to the 64 characters a name may have" do
      assert ("{name: " <> String.duplicate("é", 70) <> "}") |> with_types() |> read() ==
               {:error, {:invalid_artifact_type, String.duplicate("é", 64)}}
    end

    test "the refusal has the name of the first refused entry that has one" do
      good = "{name: mockup}"
      draft = "{name: draft, base_view: document}"
      facts = "{name: facts, size_limit: 1}"

      assert [good, "1", draft, facts] |> Enum.join(", ") |> with_types() |> read() ==
               {:error, {:invalid_artifact_type, "draft"}}
    end

    test "an entry the schema refuses comes before any other key it refuses" do
      text =
        String.replace(
          with_types("{name: draft, base_view: document}"),
          "stack: ",
          "stacks: "
        )

      assert read(text) == {:error, {:invalid_artifact_type, "draft"}}
    end

    test "a good list beside another key the schema refuses is no type's refusal" do
      assert read(with_types("{name: mockup}") <> "version: 2\n") == {:error, :invalid_template}
    end

    test "refuses an entry that is neither a name alone nor a full definition" do
      for entry <- [
            "{name: draft, base_view: document}",
            "{name: draft, size_limit: 1}",
            "{name: draft, base_view: document, size_limit: 1}",
            "{name: draft, base_view: document, max_files: 1}",
            "{name: draft, base_view: spreadsheet, size_limit: 1, max_files: 1}",
            "{name: draft, base_view: document, size_limit: 0, max_files: 1}",
            "{name: draft, base_view: document, size_limit: 1, max_files: 0}",
            "{name: draft, base_view: document, size_limit: 1, max_files: 21}",
            "{name: draft, base_view: document, size_limit: one, max_files: 1}",
            "{name: draft, base_view: document, size_limit: 1, max_files: 1, json_schema: {}}",
            "{name: draft, base_view: document, size_limit: 1, max_files: 1, label: Draft}",
            "{name: facts, base_view: structured, size_limit: 1, max_files: 1}",
            "{name: facts, base_view: structured, size_limit: 1, max_files: 2, json_schema: {}}",
            "{name: facts, base_view: structured, size_limit: 1, max_files: 1, json_schema: []}"
          ] do
        name = ~r/name: (\w+)/ |> Regex.run(entry) |> List.last()
        assert entry |> with_types() |> read() == {:error, {:invalid_artifact_type, name}}, entry
      end
    end

    # In YAML's double quotes: U+2028, U+202E and U+E0041 (a tag character, past U+FFFF)
    # break the one-line rule of the schema's `$defs/line`; U+200D, a joiner, and U+1F600,
    # past U+FFFF too, do not.
    test "refuses a stage name, a workflow or a stack that is not one line, and takes a joiner" do
      template = source(@template)

      for place <- [
            &String.replace(template, "name: Answer", ~s|name: "#{&1}"|),
            &String.replace(template, "workflow: draft-an-answer", ~s|workflow: "#{&1}"|),
            &String.replace(template, "stack: support", ~s|stack: "#{&1}"|)
          ] do
        for value <- ["one\\u2028two", "one\\u202Etwo", "one\\U000E0041two"] do
          assert read(place.(value)) == {:error, :invalid_template}, value
        end

        for value <- ["one\\u200Dtwo", "one\\U0001F600two"] do
          assert {:ok, _template} = read(place.(value)), value
        end
      end
    end

    test "returns a type's deliver as written, and refuses a send it does not know" do
      entry =
        "{name: facts, base_view: structured, size_limit: 65536, max_files: 1, " <>
          "json_schema: {type: object}, deliver: {send: "

      for send <- ["end_of_run", "after_gate"] do
        assert {:ok, %{artifact_types: [%{"deliver" => %{"send" => ^send}}]}} =
                 read(with_types(entry <> send <> "}}"))
      end

      assert {:error, _reason} = read(with_types(entry <> "at_once}}"))
    end

    test "refuses a delivered type over 786432 bytes, and takes one at that size" do
      entry =
        &"{name: facts, base_view: structured, size_limit: #{&1}, max_files: 1, json_schema: {type: object}, deliver: {send: end_of_run}}"

      assert {:ok, %{artifact_types: [%{"deliver" => %{"send" => "end_of_run"}}]}} =
               786_432 |> entry.() |> with_types() |> read()

      assert 786_433 |> entry.() |> with_types() |> read() ==
               {:error, {:invalid_artifact_type, "facts"}}

      assert {:ok, _template} =
               "{name: facts, base_view: structured, size_limit: 786433, max_files: 1, json_schema: {type: object}}"
               |> with_types()
               |> read()
    end

    test "drops a submit of any shape, and takes the template" do
      {:ok, plain} = read(source(@template))

      for value <- [
            "{type: customer-facts, send: end_of_run}",
            "customer-facts",
            "{send: end_of_run}",
            "{type: Customer_Facts, send: at_once, command: make}",
            "{type: mockup, send: after_gate}"
          ] do
        assert read(with_value("submit", value)) == {:ok, plain}, value
      end
    end

    test "takes when, unless and check on a stage's output, and returns them as written" do
      for {key, value} <- [
            {"unless", %{"track" => "fast-track"}},
            {"when", %{"input" => "proposal"}},
            {"check", %{"reported" => "passed"}},
            {"check", %{"exists" => true}}
          ] do
        output = %{"type" => "verification", "required" => true, key => value}

        assert {:ok, %{process: %{"stages" => [answer, _check]}}} =
                 read(with_output(Jason.encode!(output)))

        assert answer["outputs"] == [output], key
      end
    end

    test "refuses an output with a member or a condition the schema does not define" do
      for output <- [
            "{type: verification, other: 1}",
            "{type: verification, unless: {track: Fast}}",
            "{type: verification, when: {stage: Answer}}",
            "{type: verification, check: {exists: true, reported: passed}}",
            "{type: 3d-model}"
          ] do
        assert read(with_output(output)) == {:error, :invalid_template}, output
      end
    end

    test "ignores submit: null, and takes the template" do
      {:ok, plain} = read(source(@template))
      assert read(with_value("submit", "null")) == {:ok, plain}
      refute Map.has_key?(plain, :submit)
    end

    test "returns the JSON Schema of type_settings as written, and nil without the key" do
      assert {:ok, %{type_settings: nil}} = read(source(@template))

      schema = "{type: object, required: [full_suite], properties: {full_suite: {type: boolean}}}"

      assert {:ok, %{type_settings: %{"required" => ["full_suite"], "type" => "object"}}} =
               read(with_value("type_settings", "{json_schema: #{schema}}"))
    end

    test "returns invalid_template for a type_settings that fails the schema" do
      for value <- ["{}", "{json_schema: true}", "{json_schema: {}, other: 1}", "[]"],
          do:
            assert(read(with_value("type_settings", value)) == {:error, :invalid_template}, value)
    end

    test "refuses an artifact_types that is not a list" do
      for value <- ["screenshot", "{name: screenshot}", "null", "1"],
          do:
            assert(
              Reader.template(with_value("artifact_types", value)) == {:error, :invalid_template}
            )
    end
  end

  # qory's process.schema.json and primitives.schema.json, vendored from the qory commit in
  # the `.contract-ref` file beside them, by their SHA-256 there.
  # A new copy changes the commit here and in `.contract-ref`, and the SHA-256.
  @qory_ref "6796ee1cfc09f00f93268405134569cc2bc0a388"
  @vendored "priv/contract/harness/v1"
  @vendored_sha256 %{
    "process.schema.json" => "cfa1acbddac851dfc29f3309539194760edf51e9dabe26343d37736b935661ba",
    "primitives.schema.json" => "3afc6bdd78e412b9e6a3fe3d6a0a69a2f3c7032e0236355e17ea7f2f9c2d71ea"
  }

  describe "the files vendored from qory" do
    test "are the bytes of the pinned commit" do
      dir = Path.expand("../../../" <> @vendored, __DIR__)

      assert File.read!(Path.join(dir, ".contract-ref")) == @qory_ref <> "\n"

      assert dir |> File.ls!() |> Enum.sort() ==
               Enum.sort([".contract-ref" | Map.keys(@vendored_sha256)])

      for {file, sha256} <- @vendored_sha256 do
        bytes = File.read!(Path.join(dir, file))
        assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == sha256, file
      end
    end
  end

  # The fixture's process.yaml without the top-level `key` and its value.
  defp without(key) do
    {kept, _dropped} =
      source(@template)
      |> String.split("\n")
      |> Enum.reduce({[], false}, fn line, {kept, dropping} ->
        cond do
          String.starts_with?(line, key <> ":") -> {kept, true}
          dropping and String.starts_with?(line, " ") -> {kept, true}
          true -> {[line | kept], false}
        end
      end)

    kept |> Enum.reverse() |> Enum.join("\n")
  end

  # The fixture's process.yaml with the top-level `key` set to the YAML `value`.
  defp with_value(key, value), do: without(key) <> key <> ": " <> value <> "\n"

  # The fixture's process.yaml with one output, in YAML flow, on its first stage.
  defp with_output(output) do
    text =
      String.replace(
        source(@template),
        "      gate: {kind: none}\n",
        "      outputs: [#{output}]\n      gate: {kind: none}\n"
      )

    assert text != source(@template)
    text
  end

  # The fixture's process.yaml with one entry, in YAML, under `artifact_types`.
  defp with_types(entry), do: with_value("artifact_types", "[" <> entry <> "]")

  defp read(text), do: Reader.template(text)

  describe "document/2" do
    test "reads a settings row's document, the contents of a harness section" do
      assert {:ok, %{"extends" => %{"git" => @harness, "ref" => "main"}}} =
               Reader.document("extends: {git: #{@harness}, ref: main}\n")
    end

    test "refuses a document that is not a mapping" do
      assert Reader.document("") == {:error, :not_a_mapping}
      assert Reader.document("- a\n") == {:error, :not_a_mapping}
      assert Reader.document("text\n") == {:error, :not_a_mapping}
    end
  end

  describe "limits" do
    test "refuses an anchor and an alias" do
      assert Reader.harness(source("refused/alias.yaml")) == {:error, :alias}
      assert Reader.harness(source("refused/anchor.yaml")) == {:error, :alias}
      assert Reader.parse("a: &x 1\n") == {:error, :alias}
      assert Reader.parse("a: *x\n") == {:error, :alias}
    end

    test "refuses an alias bomb before anything expands it" do
      bomb =
        Enum.map_join(1..9, "", fn level ->
          refs = Enum.map_join(1..9, ", ", fn _ -> "*l#{level - 1}" end)
          "l#{level}: &l#{level} [#{refs}]\n"
        end)

      bomb = "l0: &l0 [lol]\n" <> bomb
      {time, result} = :timer.tc(fn -> Reader.parse(bomb) end)
      assert result == {:error, :alias}
      assert time < 1_000_000
    end

    test "takes 64 KiB and refuses a byte more" do
      line = "# " <> String.duplicate("x", 61) <> "\n"
      fits = String.duplicate(line, 1024)
      assert byte_size(fits) == Reader.max_bytes()
      assert Reader.parse(fits) == {:ok, nil}
      assert Reader.parse(fits <> "\n") == {:error, :too_large}
    end

    test "takes 16 nested collections and refuses 17" do
      nested = fn depth -> String.duplicate("[", depth) <> String.duplicate("]", depth) end
      assert {:ok, _value} = Reader.parse(nested.(Reader.max_depth()))
      assert Reader.parse(nested.(Reader.max_depth() + 1)) == {:error, :too_deep}

      block =
        Enum.map_join(0..16, "", fn depth -> String.duplicate("  ", depth) <> "k#{depth}:\n" end)

      assert Reader.parse(block) == {:error, :too_deep}
    end

    test "refuses two documents, a repeated key and a key that is not text" do
      assert Reader.harness(source("refused/two-documents.yaml")) ==
               {:error, :several_documents}

      assert Reader.harness(source("refused/repeated-key.yaml")) ==
               {:error, {:repeated_key, "extends"}}

      assert Reader.parse("1: a\n") == {:error, :key_not_text}
      assert Reader.parse("? [a]\n: b\n") == {:error, :key_not_text}
      assert Reader.parse("null: a\n") == {:error, :key_not_text}
    end

    test "refuses an infinite or not-a-number float, an unknown tag, and broken YAML" do
      assert Reader.parse("a: .inf\n") == {:error, :not_a_number}
      assert Reader.parse("a: .nan\n") == {:error, :not_a_number}
      assert Reader.parse("a: !custom x\n") == {:error, :invalid_yaml}
      assert Reader.parse("a: [b\n") == {:error, :invalid_yaml}
      assert Reader.parse("name: !!bool maybe\n") == {:error, :invalid_yaml}
      assert Reader.parse("\t a: 1\n") == {:error, :invalid_yaml}
      assert Reader.parse(<<0xFF, 0xFE, 0>>) == {:error, :invalid_yaml}
    end

    test "reads the core schema's scalars" do
      assert Reader.parse("a: 1\nb: 1.5\nc: true\nd: null\ne: yes\nf: '1'\n") ==
               {:ok, %{"a" => 1, "b" => 1.5, "c" => true, "d" => nil, "e" => "yes", "f" => "1"}}
    end
  end

  describe "the parse's limits" do
    # Each slow input took seconds to minutes in yamerl before the limits, and each is
    # under 64 KiB. The parse stops at 30 million reductions, 64 MiB of heap or 10 s,
    # whichever comes first. On an idle machine each slow input passes the reductions
    # within 3 s, and an ordinary 64 KiB file parses within 0.2 s.
    @slow [
      String.duplicate("[", 65_000),
      "[" <> String.duplicate("a,", 32_000) <> "a]",
      "- [" <> String.duplicate("a,", 32_000) <> "a]"
    ]

    @list "k: [" <> String.duplicate("a,", 32_000) <> "a]"

    # The process the parse of `caller` runs in, which `caller` monitors, once `caller`
    # also monitors the watcher that kills the parse when `caller` exits
    # (`Apiary.Kinds.Budget`); nil once `caller` has ended. The parse process is the one
    # with a heap limit.
    defp parse_process(caller, tries \\ 100) do
      with {:monitors, monitors} <- Process.info(caller, :monitors) do
        pids = for {:process, pid} <- monitors, do: pid

        case Enum.filter(pids, &heap_limited?/1) do
          [child] when length(pids) == 2 ->
            child

          _not_yet when tries > 0 ->
            Process.sleep(10)
            parse_process(caller, tries - 1)
        end
      end
    end

    # The parse of `input` in a caller of its own, `{caller, child, ref}`, with `caller` and
    # its parse process `child` suspended and `child` monitored by `ref`: the parse ends by
    # itself within seconds, and on a busy machine it can end before the test acts on it.
    # The caller is suspended first, so it cannot kill the parse at its budget either. The
    # watcher still can, at the parse's 10 s, and `child` can handle that kill right after
    # its suspend: so `child` is monitored first, then checked alive. A parse that ends
    # before that check is started again, its caller killed, up to 3 times.
    defp suspended_parse(input, tries \\ 3) do
      caller = spawn(fn -> Reader.parse(input) end)

      with child when is_pid(child) <- parse_process(caller),
           true <- suspend(caller),
           true <- suspend(child),
           ref = Process.monitor(child),
           true <- Process.alive?(child) do
        {caller, child, ref}
      else
        _ended when tries > 1 ->
          Process.exit(caller, :kill)
          suspended_parse(input, tries - 1)

        _ended ->
          flunk("each of 3 parses ended before the test could act on it")
      end
    end

    defp suspend(pid) do
      :erlang.suspend_process(pid)
    rescue
      ArgumentError -> false
    end

    defp heap_limited?(pid) do
      match?({:max_heap_size, %{size: size}} when size > 0, Process.info(pid, :max_heap_size))
    end

    # The parse's 10 s backstop, and 2 s to spare.
    defp timed(input) do
      {time, result} = :timer.tc(fn -> Reader.parse(input) end)
      assert time < 12_000_000, "took #{div(time, 1000)} ms"
      result
    end

    # The reductions `fun` does, counted in another process, and its value.
    defp reductions(fun) do
      task =
        Task.async(fn ->
          {:reductions, before} = Process.info(self(), :reductions)
          value = fun.()
          {:reductions, done} = Process.info(self(), :reductions)
          {done - before, value}
        end)

      Task.await(task, :infinity)
    end

    test "refuse 65,000 open brackets" do
      assert timed(String.duplicate("[", 65_000)) == {:error, :too_complex}
    end

    test "refuse a flow sequence of 32,000 items at the top level" do
      assert timed("[" <> String.duplicate("a,", 32_000) <> "a]") == {:error, :too_complex}
    end

    test "refuse a flow sequence of 32,000 items in a block sequence" do
      assert timed("- [" <> String.duplicate("a,", 32_000) <> "a]") == {:error, :too_complex}
    end

    test "end the parse at once when the caller exits first" do
      for input <- [
            "[" <> String.duplicate("a,", 32_000) <> "a]",
            String.duplicate("{a: ", 16_000)
          ] do
        {caller, child, ref} = suspended_parse(input)
        Process.exit(caller, :kill)
        # The reason is :noproc when the suspended child ends with the monitor's signal
        # still in its queue.
        assert_receive {:DOWN, ^ref, :process, ^child, reason}, 1_000
        assert reason in [:killed, :noproc]
      end
    end

    test "take 64 KiB of ordinary YAML well within the limits" do
      assert {:ok, list} = timed(String.duplicate("- a\n", 16_000))
      assert length(list) == 16_000

      assert {:ok, %{"k" => items}} = timed(@list)
      assert length(items) == 32_001

      keys = Enum.map_join(1..4_000, fn i -> "key-#{i}: value\n" end)
      assert byte_size(keys) < Reader.max_bytes()
      assert {:ok, map} = timed(keys)
      assert map_size(map) == 4_000
    end

    # The next two tests catch a change in how many reductions a parse does, such as
    # after an upgrade of Erlang/OTP or yamerl. If one fails, measure the reductions of
    # the ordinary files and of the slow inputs again, and set the budget,
    # `@max_reductions` in lib/apiary/harnesses/reader.ex, at least 3 times the largest
    # ordinary count and at most half the reductions at which each slow input is still
    # unfinished. Then set the measured counts here and in the comment beside the budget.

    test "an ordinary 64 KiB list does 0.5 to 2 times the reductions measured on OTP 29" do
      # 8,917,982 reductions measured on OTP 29.
      assert {count, {:ok, %{"k" => _items}}} = reductions(fn -> Reader.read(@list) end)
      assert count in 4_458_991..17_835_964, "#{count} reductions"
    end

    @tag timeout: 180_000
    test "each slow input is unfinished at twice the budget of reductions" do
      over =
        Task.async_stream(
          @slow,
          fn input ->
            Budget.run(fn -> Reader.read(input) end,
              reductions: 2 * Reader.max_reductions(),
              heap_words: div(256 * 1024 * 1024, :erlang.system_info(:wordsize)),
              ms: 150_000
            )
          end,
          timeout: :infinity
        )

      assert Enum.to_list(over) == List.duplicate({:ok, {:error, :reductions}}, 3)
    end
  end

  describe "characters and types" do
    @controls [0x00, 0x01, 0x07, 0x08, 0x0B, 0x0C, 0x1B, 0x7F, 0x85, 0x9F]

    test "refuse a control character in any place, and never raise" do
      for code <- @controls,
          template <- ["a: x~y\n", "x~: 1\n", "[x~]", "a: \"x~\"\n", "a: 1 # ~\n", "a: |\n  x~\n"] do
        input = String.replace(template, "~", <<code::utf8>>)
        assert Reader.parse(input) == {:error, :control_character}, inspect(input)
      end
    end

    test "refuse a control character a double-quoted text escapes" do
      for escape <- ["\\0", "\\x01", "\\x1b", "\\x7f", "\\u0085", "\\e"] do
        assert Reader.parse(~s(a: "x#{escape}y"\n)) == {:error, :control_character}, escape
      end
    end

    test "take tab, line feed and carriage return" do
      assert Reader.parse("a:\t1\r\nb: \"x\\ty\"\n") == {:ok, %{"a" => 1, "b" => "x\ty"}}
    end

    test "turn any other failure of the parser into a refusal" do
      for code <- 0..0x2030, code not in 0xD800..0xDFFF do
        result = Reader.parse("a: x" <> <<code::utf8>> <> "y\n[x" <> <<code::utf8>> <> "]")
        assert match?({:error, _reason}, result) or match?({:ok, _value}, result)
      end
    end

    test "refuse !!binary and every other type but text, numbers, booleans and null" do
      assert Reader.parse("a: !!binary //79\n") == {:error, :unsupported_type}
      assert Reader.parse("bind: {agents: {x: !!binary //79}}\n") == {:error, :unsupported_type}
      assert Reader.parse("a: !!binary aHR0cHM6Ly91OnBAaC9y\n") == {:error, :unsupported_type}
      assert Reader.parse("a: !!timestamp 2001-12-14\n") == {:error, :invalid_yaml}
    end

    test "count the depth of one-pair mappings in a flow sequence" do
      nested = fn n -> String.duplicate("[a: ", n) <> "x" <> String.duplicate("]", n) end
      assert {:ok, _value} = Reader.parse(nested.(8))
      assert Reader.parse(nested.(9)) == {:error, :too_deep}
    end
  end
end
