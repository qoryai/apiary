defmodule Apiary.VariablesTest do
  use Apiary.DataCase, async: true

  @moduletag needs: :secrets

  import Apiary.OrganisationsFixtures

  alias Apiary.Variables
  alias Apiary.Audit.Entry
  alias Apiary.Runs.Target
  alias Apiary.Variables.{Resolution, Variable}

  setup do
    owner = sign_up_fixture()
    %{owner: owner, scope: owner.scope, site: target!(owner.scope, "example/site")}
  end

  defp target!(scope, path) do
    Apiary.NodesFixtures.target_fixture(%{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      system: "github.example",
      path: path,
      first_seen_at: DateTime.utc_now()
    })
  end

  defp set!(scope, holder, name, value, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(scope, holder, Map.merge(%{name: name, value: value}, attrs))

    variable
  end

  # The refusal of too many names, as the settings page shows it: the fix, then the cause.
  @too_many "A run takes at most 63 variables and secrets: remove some at any level."

  @too_many_message "A run takes at most %{limit} variables and secrets: remove some at any level."

  defp resolve!(scope, holder) do
    {:ok, resolution} = Variables.resolve(scope, holder)
    resolution
  end

  defp list!(scope, holder) do
    {:ok, variables} = Variables.list_variables(scope, holder)
    variables
  end

  defp values(scope, holder), do: scope |> resolve!(holder) |> Resolution.values()

  defp error(changeset, field) do
    {message, keys} = changeset.errors[field]

    Enum.reduce(keys, message, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", to_string(value))
    end)
  end

  # A save never takes a holder past the limits, so a repository is put past them here
  # by rows written around the checks: the state a refusal on the names needs, and the
  # one deletions bring back.
  defp around_checks!(scope, target, names, value \\ "") do
    for name <- names do
      Repo.insert!(%Variable{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        target_id: target.id,
        name: name,
        value: value,
        created_by_id: scope.user.id,
        updated_by_id: scope.user.id
      })
    end
  end

  defp deleted_entries do
    from(e in Entry, where: e.subject_kind == "variable", select: e.details)
    |> Repo.all()
    |> Enum.count(&(&1["change"] == "deleted"))
  end

  describe "for_run/2" do
    test "is the workspace's resolution with no person's scope, the repository's over it",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "production")
      set!(scope, :workspace, "REGISTRY", "https://registry.example.com", %{locked: true})
      set!(scope, site, "NODE_ENV", "test")
      set!(scope, site, "SITE_ONLY", "yes")

      # Each value comes twice, as typed and as the agent's, whichever level set it.
      assert Variables.for_run(scope.workspace) == %{
               "NODE_ENV" => "production",
               "AGENT_NODE_ENV" => "production",
               "REGISTRY" => "https://registry.example.com",
               "AGENT_REGISTRY" => "https://registry.example.com"
             }

      assert Variables.for_run(scope.workspace, site) == %{
               "NODE_ENV" => "test",
               "AGENT_NODE_ENV" => "test",
               "REGISTRY" => "https://registry.example.com",
               "AGENT_REGISTRY" => "https://registry.example.com",
               "SITE_ONLY" => "yes",
               "AGENT_SITE_ONLY" => "yes"
             }

      # The same as the resolution a reader sees, the copies besides.
      values = values(scope, site)
      assert Map.take(Variables.for_run(scope.workspace, site), Map.keys(values)) == values
    end

    test "a repository's copy wins over a level's AGENT_ name, and one with the prefix has none",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "AGENT_SITE_URL", "from the workspace")
      set!(scope, site, "SITE_URL", "https://site.example")
      set!(scope, site, "AGENT_TEST_USER", "agent")

      assert Variables.for_run(scope.workspace, site) == %{
               "SITE_URL" => "https://site.example",
               "AGENT_SITE_URL" => "https://site.example",
               "AGENT_TEST_USER" => "agent"
             }

      # Counted as set: one each, the workspace's AGENT_SITE_URL too.
      assert Resolution.size(resolve!(scope, site)).names == 3
    end

    test "a workspace's locked AGENT_ name holds over the copy, and a repository's own " <>
           "AGENT_ name beats it",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "AGENT_SITE_URL", "locked", %{locked: true})
      set!(scope, site, "SITE_URL", "https://site.example")
      set!(scope, site, "API_URL", "https://api.example")
      set!(scope, site, "AGENT_API_URL", "the agent's")

      assert Variables.for_run(scope.workspace, site) == %{
               "SITE_URL" => "https://site.example",
               "AGENT_SITE_URL" => "locked",
               "API_URL" => "https://api.example",
               "AGENT_API_URL" => "the agent's"
             }

      assert Resolution.size(resolve!(scope, site)).names == 4

      values = values(scope, site)
      assert Variables.for_run(scope.workspace, site) == values
    end

    test "a lock of the workspace holds against the repository, whichever was set first",
         %{scope: scope, site: site} do
      set!(scope, site, "REGISTRY", "from the repository")
      set!(scope, :workspace, "REGISTRY", "from the workspace", %{locked: true})

      assert Variables.for_run(scope.workspace, site) == %{
               "REGISTRY" => "from the workspace",
               "AGENT_REGISTRY" => "from the workspace"
             }
    end

    test "leaves out a name Forager leaves out, whatever its case, and keeps the rest",
         %{scope: scope, site: site} do
      for name <- ["PATH", "http_proxy", "Bun_Options", "GITHUB_TOKEN", "anthropic_api_key"],
          do: set!(scope, :workspace, name, "x")

      set!(scope, site, "NODE_ENV", "test")
      # Its copy is judged too: AGENT_PROXY matches the pattern *_PROXY.
      set!(scope, site, "PROXY", "x")

      assert Variables.for_run(scope.workspace, site) == %{
               "NODE_ENV" => "test",
               "AGENT_NODE_ENV" => "test",
               "PROXY" => "x"
             }

      # The reader still sees them, with the page's warning.
      assert map_size(values(scope, site)) == 7
    end

    test "for_run_with_secrets/2 is the variables with the secrets in force, by the level that set each",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "production")
      {:ok, _secret} = Apiary.Secrets.create_secret(scope, %{name: "SIGNING_KEY", value: "s"})
      {:ok, _secret} = Apiary.Secrets.create_secret(scope, %{name: "SHARED_KEY", value: "s"})

      {:ok, _secret} =
        Apiary.Secrets.create_secret(scope, %{name: "SHARED_KEY", value: "s"}, site)

      assert %{variables: variables, secrets: secrets} =
               Variables.for_run_with_secrets(scope.workspace, site)

      assert variables == Variables.for_run(scope.workspace, site)
      assert variables == %{"NODE_ENV" => "production", "AGENT_NODE_ENV" => "production"}

      assert Enum.sort_by(secrets, & &1.name) == [
               %{name: "SHARED_KEY", set_by: :target},
               %{name: "SIGNING_KEY", set_by: :workspace}
             ]

      assert %{secrets: without_target} = Variables.for_run_with_secrets(scope.workspace)

      assert Enum.sort_by(without_target, & &1.name) == [
               %{name: "SHARED_KEY", set_by: :workspace},
               %{name: "SIGNING_KEY", set_by: :workspace}
             ]
    end

    test "a variable of one workspace reaches no run of another",
         %{scope: scope} do
      set!(scope, :workspace, "NODE_ENV", "production")
      %{scope: other} = sign_up_fixture()

      assert Variables.for_run(other.workspace) == %{}

      assert Variables.for_run(scope.workspace) == %{
               "NODE_ENV" => "production",
               "AGENT_NODE_ENV" => "production"
             }
    end
  end

  describe "levels" do
    test "a repository takes the workspace's variables and overrides them with its own",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "production")
      set!(scope, :workspace, "REGION", "eu-west-1")
      set!(scope, site, "NODE_ENV", "test")
      set!(scope, site, "SITE_ONLY", "yes")

      assert values(scope, :workspace) == %{"NODE_ENV" => "production", "REGION" => "eu-west-1"}

      assert values(scope, site) == %{
               "NODE_ENV" => "test",
               "REGION" => "eu-west-1",
               "SITE_ONLY" => "yes"
             }

      other = target!(scope, "example/other")
      assert values(scope, other) == values(scope, :workspace)
    end

    test "the resolution says which level set each name and which locked it",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "production")
      set!(scope, :workspace, "LOG_LEVEL", "info", %{locked: true})
      set!(scope, site, "NODE_ENV", "test")

      resolution = resolve!(scope, site)

      assert Resolution.entry(resolution, "node_env") == %{
               name: "NODE_ENV",
               kind: :variable,
               value: "test",
               set_by: :target,
               locked_by: nil,
               ignored: []
             }

      assert %{set_by: :workspace, locked_by: :workspace} =
               Resolution.entry(resolution, "LOG_LEVEL")

      assert [%Variable{name: "NODE_ENV"}] = list!(scope, site)

      assert ["LOG_LEVEL", "NODE_ENV"] =
               Enum.map(list!(scope, :workspace), & &1.name)
    end

    test "a value may be empty, and is one line of at most 4096 bytes", %{scope: scope} do
      assert %{value: ""} = set!(scope, :workspace, "EMPTY", "")
      assert set!(scope, :workspace, "LONGEST", String.duplicate("a", 4096))

      for {value, message} <- [
            {String.duplicate("a", 4097), "must be at most 4096 bytes"},
            {"two\nlines", "must be one line, with no NUL byte"},
            {"carriage\rreturn", "must be one line, with no NUL byte"},
            {"nul" <> <<0>>, "must be one line, with no NUL byte"},
            {<<0xFF>>, "must be UTF-8 text"},
            {nil, "can't be blank"}
          ] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, :workspace, %{name: "BAD", value: value})

        assert error(changeset, :value) == message
      end
    end

    test "a name keeps a variable's rule", %{scope: scope} do
      for name <- ["a", "_X", "Mixed_9", String.duplicate("A", 128)] do
        assert {:ok, _} = Variables.create_variable(scope, :workspace, %{name: name, value: "v"})
      end

      for name <- ["", "9A", "A-B", "A B", String.duplicate("A", 129)] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, :workspace, %{name: name, value: "v"})

        assert changeset.errors[:name], "#{inspect(name)} was taken"
      end
    end
  end

  describe "names compared without case" do
    test "a level holds a name once", %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "a")
      set!(scope, site, "NODE_ENV", "b")

      assert {:error, changeset} =
               Variables.create_variable(scope, :workspace, %{name: "NODE_ENV", value: "c"})

      assert error(changeset, :name) == "is already set here, compared without case"

      assert {:error, changeset} =
               Variables.create_variable(scope, site, %{name: "NODE_ENV", value: "c"})

      assert error(changeset, :name) == "is already set here, compared without case"
    end

    test "another spelling of a name in the same chain is refused at the level being saved",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "a")

      assert {:error, changeset} =
               Variables.create_variable(scope, site, %{name: "node_env", value: "b"})

      assert error(changeset, :name) ==
               "is NODE_ENV elsewhere in this workspace: use the same spelling"

      set!(scope, site, "Region", "eu")

      assert {:error, changeset} =
               Variables.create_variable(scope, :workspace, %{name: "REGION", value: "us"})

      assert error(changeset, :name) ==
               "is Region elsewhere in this workspace: use the same spelling"

      # Two repositories are no chain: each may spell its own.
      other = target!(scope, "example/other")
      assert {:ok, _} = Variables.create_variable(scope, other, %{name: "REGION", value: "us"})
    end

    test "a variable may change the case of its own name", %{scope: scope} do
      variable = set!(scope, :workspace, "node_env", "a")

      assert {:ok, %{name: "NODE_ENV"}} =
               Variables.update_variable(scope, variable, %{name: "NODE_ENV"})
    end
  end

  describe "QORY_ names" do
    test "are refused at every level, whatever their case", %{scope: scope, site: site} do
      for holder <- [:workspace, site],
          name <- ["QORY_TOKEN", "qory_anything", "Qory_", "QORY_"] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, holder, %{name: name, value: "v"})

        assert error(changeset, :name) == "names beginning QORY_ are reserved for Qory"
      end

      variable = set!(scope, :workspace, "QORYX", "fine")

      assert {:error, changeset} = Variables.update_variable(scope, variable, %{name: "QORY_X"})
      assert error(changeset, :name) == "names beginning QORY_ are reserved for Qory"
    end
  end

  describe "AGENT_ names" do
    test "are refused at every level when the agent could not read them, and saved otherwise",
         %{scope: scope, site: site} do
      for holder <- [:workspace, site],
          {name, message} <- [
            {"AGENT_", "needs a name after AGENT_"},
            {"AGENT_1X", "must continue after AGENT_ with a letter or _"},
            {"AGENT_QORY_X", "names beginning AGENT_QORY_ are reserved for Qory"},
            {"AGENT_qory_x", "names beginning AGENT_QORY_ are reserved for Qory"}
          ] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, holder, %{name: name, value: "v"})

        assert error(changeset, :name) == message
      end

      variable = set!(scope, :workspace, "AGENT_X", "fine")

      assert {:error, changeset} =
               Variables.update_variable(scope, variable, %{name: "AGENT_2X"})

      assert error(changeset, :name) == "must continue after AGENT_ with a letter or _"

      # Any other name is saved, the lower-case prefix as an ordinary name.
      for name <- ["AGENT_TEST_USER", "AGENT_AGENT_X", "agent_", "agent_1x"],
          do: set!(scope, :workspace, name, "v")

      set!(scope, site, "AGENT__1", "v")

      assert values(scope, site) |> Map.keys() |> Enum.sort() ==
               ["AGENT_AGENT_X", "AGENT_TEST_USER", "AGENT_X", "AGENT__1", "agent_", "agent_1x"]
    end

    test "a run receives them as typed, less those whose name without AGENT_ Forager leaves out",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "AGENT_TEST_USER", "agent")
      set!(scope, :workspace, "TEST_USER", "setup")
      set!(scope, :workspace, "AGENT_GITHUB_TOKEN", "x")
      set!(scope, site, "AGENT_PATH", "/tmp")
      # Judged as typed too: AGENT_PROXY matches the pattern *_PROXY.
      set!(scope, :workspace, "AGENT_PROXY", "x")

      assert Variables.for_run(scope.workspace, site) == %{
               "AGENT_TEST_USER" => "agent",
               "TEST_USER" => "setup"
             }

      # The reader still sees them, with the page's warning.
      assert map_size(values(scope, site)) == 5
    end
  end

  describe "locks" do
    test "a repository cannot set a name the workspace locks", %{scope: scope, site: site} do
      set!(scope, :workspace, "LOG_LEVEL", "info", %{locked: true})

      for name <- ["LOG_LEVEL", "log_level"] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, site, %{name: name, value: "debug"})

        assert error(changeset, :name) == "is locked above, so it cannot be set here"
      end
    end

    test "a lock set after a repository's own value sets that value aside",
         %{scope: scope, site: site} do
      workspace_variable = set!(scope, :workspace, "LOG_LEVEL", "info")
      own = set!(scope, site, "LOG_LEVEL", "debug")
      assert values(scope, site)["LOG_LEVEL"] == "debug"

      assert {:ok, %{locked: true}} = Variables.lock_variable(scope, workspace_variable)
      assert values(scope, site)["LOG_LEVEL"] == "info"

      assert %{set_by: :workspace, locked_by: :workspace, ignored: [:target]} =
               Resolution.entry(resolve!(scope, site), "LOG_LEVEL")

      # The repository's own value may be removed, not changed, while the lock holds.
      assert {:error, changeset} = Variables.update_variable(scope, own, %{value: "trace"})
      assert error(changeset, :name) == "is locked above, so it cannot be set here"

      assert {:ok, %{locked: false}} = Variables.unlock_variable(scope, workspace_variable)
      assert values(scope, site)["LOG_LEVEL"] == "debug"
      assert {:ok, _} = Variables.delete_variable(scope, own)
      assert values(scope, site)["LOG_LEVEL"] == "info"
    end

    test "only a workspace's variable is locked", %{scope: scope, site: site} do
      for locked <- [true, "true"] do
        assert {:error, changeset} =
                 Variables.create_variable(scope, site, %{
                   name: "SITE",
                   value: "x",
                   locked: locked
                 })

        assert error(changeset, :locked) =~ "lock only a workspace's variable"
      end

      own = set!(scope, site, "SITE", "x", %{locked: false})
      assert own.locked == false

      assert {:error, changeset} = Variables.lock_variable(scope, own)
      assert changeset.errors[:locked]

      assert_raise Postgrex.Error, ~r/variables_locked_is_the_workspaces_check/, fn ->
        Repo.query!("UPDATE variables SET locked = true WHERE id = $1", [Ecto.UUID.dump!(own.id)])
      end
    end
  end

  describe "limits" do
    test "a holder has at most 63 variables and secrets, the most a run takes",
         %{scope: scope, site: site} do
      assert Resolution.max_names() == 63
      # Each counts once, its AGENT_ copy with it.
      for i <- 1..55, do: set!(scope, :workspace, "W#{i}", "")
      for i <- 1..8, do: set!(scope, site, "T#{i}", "")
      assert Resolution.size(resolve!(scope, site)).names == 63

      # The repository is full: the workspace cannot add a name it would take.
      assert {:error, changeset} =
               Variables.create_variable(scope, :workspace, %{name: "W56", value: ""})

      assert error(changeset, :name) == @too_many

      assert {:error, _} = Variables.create_variable(scope, site, %{name: "T9", value: ""})

      # Overriding a name adds none.
      assert {:ok, _} = Variables.create_variable(scope, site, %{name: "W1", value: "own"})
      assert Repo.aggregate(from(v in Variable, where: v.name == "W56"), :count) == 0
    end

    test "a secret counts as a variable does, and is refused past the limit as one is",
         %{scope: scope, site: site} do
      for i <- 1..61, do: set!(scope, :workspace, "W#{i}", "")
      {:ok, _secret} = Apiary.Secrets.create_secret(scope, %{name: "TOKEN", value: "s"}, site)
      set!(scope, site, "T1", "")
      assert Resolution.size(resolve!(scope, site)).names == 63

      assert {:error, _} = Variables.create_variable(scope, site, %{name: "T2", value: ""})

      assert {:error, changeset} =
               Apiary.Secrets.create_secret(scope, %{name: "KEY", value: "s"}, site)

      assert {@too_many_message, [limit: 63]} = changeset.errors[:name]

      # The workspace's secret reaches the repository too.
      assert {:error, _} = Apiary.Secrets.create_secret(scope, %{name: "KEY", value: "s"})
      assert {:ok, _secret} = Apiary.Secrets.create_secret(scope, %{name: "W1", value: "s"}, site)
    end

    test "a save counts the bytes of a copy that replaces a level's AGENT_ name",
         %{scope: scope, site: site} do
      for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))
      set!(scope, :workspace, "AGENT_LAST", String.duplicate("w", 1000))

      # 61500 + (4 + 2011) + (10 + 2011): LAST, and its copy in place of the workspace's
      # AGENT_LAST, whose 1000 bytes no longer count: 65536.
      assert {:ok, last} =
               Variables.create_variable(scope, site, %{
                 name: "LAST",
                 value: String.duplicate("v", 2011)
               })

      assert Resolution.size(resolve!(scope, site)).bytes == 65_536

      assert {:error, changeset} =
               Variables.update_variable(scope, last, %{value: String.duplicate("v", 2012)})

      assert error(changeset, :value) == "would raise a target's variables above 64 KiB"
    end

    test "a holder has at most 64 KiB of names and values", %{scope: scope, site: site} do
      # 15 variables of a 4-byte name and 4096 bytes: 61500 bytes.
      for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))

      # 61500 + (4 + 2011) + (10 + 2011) = 65536, LAST and AGENT_LAST: exactly the limit.
      assert {:ok, last} =
               Variables.create_variable(scope, site, %{
                 name: "LAST",
                 value: String.duplicate("v", 2011)
               })

      assert Resolution.size(resolve!(scope, site)).bytes == 65_536

      assert {:error, changeset} =
               Variables.update_variable(scope, last, %{value: String.duplicate("v", 2012)})

      assert error(changeset, :value) == "would raise a target's variables above 64 KiB"

      assert {:error, _} =
               Variables.create_variable(scope, :workspace, %{name: "MORE", value: "x"})
    end
  end

  describe "limits across repositories" do
    test "a workspace save is checked against every repository, each its own size",
         %{scope: scope, site: site} do
      # 15 × (10 + 4090) = 61500 bytes in the workspace.
      for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))

      repositories = for i <- 1..20, do: target!(scope, "example/repo-#{i}")
      for repository <- repositories, do: set!(scope, repository, "SMALL", "x")

      # One repository grows to 18 bytes below the limit, through its own variables:
      # (3 + 2003) + (9 + 2003) for BIG and AGENT_BIG.
      set!(scope, site, "BIG", String.duplicate("b", 2003))
      assert Resolution.size(resolve!(scope, site)).bytes == 65_536 - 18

      # 20 more bytes in the workspace, A and AGENT_A, take that one repository over; the
      # others are fine.
      assert {:error, changeset} =
               Variables.create_variable(scope, :workspace, %{name: "A", value: "123456"})

      assert error(changeset, :value) == "would raise a target's variables above 64 KiB"
      assert {:ok, _} = Variables.create_variable(scope, :workspace, %{name: "A", value: "12345"})
    end

    test "a repository's value replaces the workspace's bytes, and a locked name adds none",
         %{scope: scope, site: site} do
      for i <- 10..23, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))
      set!(scope, :workspace, "LOCKED", String.duplicate("l", 2000), %{locked: true})
      before = Resolution.size(resolve!(scope, site)).bytes

      # The repository's own value of a workspace name replaces it: 4090 bytes become 1.
      assert {:ok, _} = Variables.create_variable(scope, site, %{name: "AGENT_V_10", value: "s"})
      assert Resolution.size(resolve!(scope, site)).bytes == before - 4089

      # Room for a 4096-byte value of its own and its copy, which it would not have had.
      assert {:ok, _} =
               Variables.create_variable(scope, site, %{
                 name: "OWN",
                 value: String.duplicate("o", 4096)
               })
    end
  end

  describe "deleting a variable" do
    test "a locked one is refused as its unlock is when a value it set aside goes over 64 KiB",
         %{scope: scope, site: site} do
      # 15 × (10 + 4090) = 61500 bytes in the workspace, and 22 of LOCKED and AGENT_LOCKED.
      for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))
      locked = set!(scope, :workspace, "LOCKED", "ll")
      set!(scope, site, "LOCKED", String.duplicate("s", 2000))
      {:ok, locked} = Variables.lock_variable(scope, locked)

      # Set aside, the repository's 2000 bytes count nothing, nor their copy, and it fills the room:
      # (3 + 2001) + (9 + 2001) for OWN and AGENT_OWN.
      set!(scope, site, "OWN", String.duplicate("o", 2001))
      assert Resolution.size(resolve!(scope, site)).bytes == 65_536

      assert {:error, unlock} = Variables.unlock_variable(scope, locked)
      assert {:error, %Ecto.Changeset{} = changeset} = Variables.delete_variable(scope, locked)
      assert error(changeset, :value) == "would raise a target's variables above 64 KiB"
      assert changeset.errors == unlock.errors

      assert Repo.reload!(locked).locked
      assert values(scope, site)["LOCKED"] == "ll"
      assert deleted_entries() == 0
    end

    test "a locked one is refused as its unlock is, on the names, for a repository past 63",
         %{scope: scope, site: site} do
      for i <- 1..54, do: set!(scope, :workspace, "W#{i}", "")
      locked = set!(scope, :workspace, "LOCKED", "")
      set!(scope, site, "LOCKED", "own")
      {:ok, locked} = Variables.lock_variable(scope, locked)
      for i <- 1..8, do: set!(scope, site, "T#{i}", "")
      around_checks!(scope, site, ["T9"])

      # The value set aside comes back in place of the workspace's, and its copy with it:
      # 6 bytes larger, and past 63 names with T9.
      assert {:error, unlock} = Variables.unlock_variable(scope, locked)
      assert {:error, %Ecto.Changeset{} = changeset} = Variables.delete_variable(scope, locked)
      assert error(changeset, :name) == @too_many
      assert changeset.errors == unlock.errors
      assert Repo.reload!(locked).locked
      assert deleted_entries() == 0
    end

    test "a locked one within the limits gives the repositories their own values back",
         %{scope: scope, site: site} do
      locked = set!(scope, :workspace, "LOG_LEVEL", "info")
      set!(scope, site, "LOG_LEVEL", "debug")
      {:ok, locked} = Variables.lock_variable(scope, locked)
      assert values(scope, site)["LOG_LEVEL"] == "info"

      assert {:ok, %Variable{name: "LOG_LEVEL", locked: true}} =
               Variables.delete_variable(scope, locked)

      assert values(scope, site) == %{"LOG_LEVEL" => "debug"}

      assert %{set_by: :target, locked_by: nil, ignored: []} =
               Resolution.entry(resolve!(scope, site), "LOG_LEVEL")

      assert values(scope, :workspace) == %{}
      assert deleted_entries() == 1
    end

    test "a repository's own is refused when the larger workspace value it hid goes over 64 KiB",
         %{scope: scope, site: site} do
      # 14 × (10 + 4090) = 57400 bytes in the workspace, and 8012 of BIG and AGENT_BIG.
      for i <- 10..23, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))
      set!(scope, :workspace, "BIG", String.duplicate("b", 4000))
      own = set!(scope, site, "BIG", "x")

      # Its 4 bytes, and its copy's 10, in place of the workspace's 8012 leave room, which
      # the repository fills: (5 + 4053) + (11 + 4053) for OWN_1 and AGENT_OWN_1.
      set!(scope, site, "OWN_1", String.duplicate("o", 4053))
      assert Resolution.size(resolve!(scope, site)).bytes == 65_536

      # Deleted, the workspace's BIG would take the repository to 73534 bytes.
      assert {:error, %Ecto.Changeset{} = changeset} = Variables.delete_variable(scope, own)
      assert error(changeset, :value) == "would raise a target's variables above 64 KiB"
      assert Repo.reload!(own)
      assert values(scope, site)["BIG"] == "x"
      assert deleted_entries() == 0
    end

    test "a repository past 63 names is brought back by deletions that take a name away",
         %{scope: scope, site: site} do
      for i <- 1..53, do: set!(scope, :workspace, "W#{i}", "")
      plain = set!(scope, :workspace, "PLAIN", "")
      set!(scope, :workspace, "BIG", String.duplicate("b", 100))
      big = set!(scope, site, "BIG", "x")
      for i <- 1..8, do: set!(scope, site, "T#{i}", "")
      [_t9, _t10, own] = around_checks!(scope, site, ["T9", "T10", "T11"])
      assert Resolution.size(resolve!(scope, site)).names == 66

      # Its own BIG, deleted, gives back the workspace's longer value, and its copy's:
      # larger, and still past 63.
      assert {:error, %Ecto.Changeset{} = changeset} = Variables.delete_variable(scope, big)
      assert error(changeset, :name) == @too_many
      assert Repo.reload!(big)

      # An unlocked workspace variable and one of the repository's own each take names
      # away and add no byte: let through, though it is still past.
      assert {:ok, _} = Variables.delete_variable(scope, plain)
      assert {:ok, _} = Variables.delete_variable(scope, own)
      assert Resolution.size(resolve!(scope, site)).names == 64
      assert deleted_entries() == 2
    end

    test "a repository over 64 KiB is brought back by deletions that shrink it",
         %{scope: scope, site: site} do
      [first | _] =
        for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))

      own = set!(scope, site, "LAST", String.duplicate("l", 2011))
      around_checks!(scope, site, ["EXTRA_1", "EXTRA_2"], String.duplicate("e", 4096))
      assert Resolution.size(resolve!(scope, site)).bytes == 81_960

      # Each takes bytes away and adds none: let through, though it is still over.
      assert {:ok, _} = Variables.delete_variable(scope, own)
      assert {:ok, _} = Variables.delete_variable(scope, first)
      assert Resolution.size(resolve!(scope, site)).bytes == 73_824
      assert deleted_entries() == 2
    end

    test "one that only shrinks the holders is deleted, at the limit too",
         %{scope: scope, site: site} do
      [first | _] =
        for i <- 10..24, do: set!(scope, :workspace, "AGENT_V_#{i}", String.duplicate("v", 4090))

      own = set!(scope, site, "LAST", String.duplicate("l", 2011))
      assert Resolution.size(resolve!(scope, site)).bytes == 65_536

      # A workspace's variable no repository overrides, and a repository's that overrides
      # nothing: each only takes bytes away.
      assert {:ok, _} = Variables.delete_variable(scope, first)
      assert {:ok, _} = Variables.delete_variable(scope, own)
      assert Resolution.size(resolve!(scope, site)).bytes == 61_500 - 4_100
      assert deleted_entries() == 2
    end
  end

  describe "reading" do
    test "every member reads; a person no longer a member reads nothing", %{
      scope: scope,
      site: site
    } do
      variable = set!(scope, :workspace, "NODE_ENV", "production")

      for level <- [:member, :admin] do
        %{scope: reader} = member_fixture(scope, level)
        assert {:ok, [%Variable{}]} = Variables.list_variables(reader, :workspace)
        assert {:ok, ^variable} = Variables.get_variable(reader, variable.id)
        assert {:ok, %Resolution{}} = Variables.resolve(reader, site)
      end

      %{scope: gone, membership: membership} = member_fixture(scope)
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)

      assert Variables.list_variables(gone, :workspace) == {:error, :forbidden}
      assert Variables.get_variable(gone, variable.id) == {:error, :forbidden}
      assert Variables.resolve(gone, site) == {:error, :forbidden}
    end
  end

  describe "repository overrides" do
    test "name the repositories that set a workspace's name, and those a lock sets aside",
         %{scope: scope, site: site} do
      shop = target!(scope, "example/shop")
      set!(scope, :workspace, "NODE_ENV", "production")
      set!(scope, :workspace, "REGION", "eu-west-1")
      set!(scope, site, "NODE_ENV", "test")
      set!(scope, site, "SITE_ONLY", "yes")
      set!(scope, shop, "REGION", "us-east-1")
      log = set!(scope, :workspace, "LOG_LEVEL", "info")
      set!(scope, shop, "LOG_LEVEL", "debug")
      {:ok, _} = Variables.lock_variable(scope, log)

      %{scope: member} = member_fixture(scope)
      assert {:ok, overrides} = Variables.repository_overrides(member)

      assert Map.keys(overrides) |> Enum.sort() == ["log_level", "node_env", "region"]
      assert [%{target: %Target{path: "example/site"}, state: :own}] = overrides["node_env"]
      assert [%{target: %Target{path: "example/shop"}, state: :own}] = overrides["region"]
      assert [%{target: %Target{path: "example/shop"}, state: :ignored}] = overrides["log_level"]
    end

    test "are out of reach of another organisation and a person no longer a member",
         %{scope: scope, site: site} do
      set!(scope, :workspace, "NODE_ENV", "production")
      set!(scope, site, "NODE_ENV", "test")

      assert Variables.repository_overrides(sign_up_fixture().scope) == {:ok, %{}}

      %{scope: gone, membership: membership} = member_fixture(scope)
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)
      assert Variables.repository_overrides(gone) == {:error, :forbidden}
    end
  end

  describe "who, where and the trail" do
    test "a member reads the variables and changes none", %{scope: scope, site: site} do
      variable = set!(scope, :workspace, "NODE_ENV", "production")
      %{scope: member} = member_fixture(scope)

      assert [%Variable{}] = list!(member, :workspace)
      assert values(member, site) == %{"NODE_ENV" => "production"}

      assert Variables.create_variable(member, :workspace, %{name: "A", value: "b"}) ==
               {:error, :forbidden}

      assert Variables.create_variable(member, site, %{name: "A", value: "b"}) ==
               {:error, :forbidden}

      assert Variables.update_variable(member, variable, %{value: "x"}) == {:error, :forbidden}
      assert Variables.lock_variable(member, variable) == {:error, :forbidden}
      assert Variables.delete_variable(member, variable) == {:error, :forbidden}
    end

    test "an admin changes them", %{scope: scope} do
      %{scope: admin} = member_fixture(scope, :admin)

      assert {:ok, variable} =
               Variables.create_variable(admin, :workspace, %{name: "A", value: "b"})

      assert {:ok, _} = Variables.lock_variable(admin, variable)
    end

    test "another organisation's variables and repositories are out of reach",
         %{scope: scope, site: site} do
      variable = set!(scope, :workspace, "NODE_ENV", "production")
      other = sign_up_fixture().scope

      assert list!(other, :workspace) == []
      assert Variables.list_variables(other, site) == {:error, :not_found}
      assert Variables.resolve(other, site) == {:error, :not_found}
      assert Variables.get_variable(other, variable.id) == {:error, :not_found}
      assert Variables.update_variable(other, variable, %{value: "x"}) == {:error, :not_found}
      assert Variables.delete_variable(other, variable) == {:error, :not_found}

      assert Variables.create_variable(other, site, %{name: "A", value: "b"}) ==
               {:error, :not_found}

      assert {:ok, ^variable} = Variables.get_variable(scope, variable.id)
    end

    test "every change leaves one entry by name, never by value", %{scope: scope, site: site} do
      variable = set!(scope, :workspace, "NODE_ENV", "first-value")
      {:ok, variable} = Variables.update_variable(scope, variable, %{value: "second-value"})
      {:ok, variable} = Variables.update_variable(scope, variable, %{name: "APP_ENV"})
      {:ok, variable} = Variables.lock_variable(scope, variable)
      {:ok, variable} = Variables.unlock_variable(scope, variable)
      {:ok, _} = Variables.delete_variable(scope, variable)
      own = set!(scope, site, "SITE", "site-value")

      entries =
        Repo.all(
          from e in Entry,
            where: e.subject_kind == "variable",
            order_by: [asc: e.inserted_at, asc: e.id]
        )

      assert Enum.all?(entries, &(&1.action == "variable.edit"))

      assert Enum.map(entries, &{&1.details["change"], &1.details["name"]}) == [
               {"created", "NODE_ENV"},
               {"updated", "NODE_ENV"},
               {"updated", "APP_ENV"},
               {"locked", "APP_ENV"},
               {"unlocked", "APP_ENV"},
               {"deleted", "APP_ENV"},
               {"created", "SITE"}
             ]

      [_created, value_changed, renamed | _] = entries
      assert value_changed.details["value_changed"] == true
      assert value_changed.before == %{}
      assert {renamed.before, renamed.after} == {%{"name" => "NODE_ENV"}, %{"name" => "APP_ENV"}}
      assert List.last(entries).details["target_id"] == own.target_id
      assert List.last(entries).details["level"] == "target"

      kept = Jason.encode!(Enum.map(entries, &[&1.before, &1.after, &1.details]))
      for value <- ["first-value", "second-value", "site-value"], do: refute(kept =~ value)

      # A change that changes nothing leaves none.
      assert {:ok, _} = Variables.update_variable(scope, own, %{value: "site-value"})
      assert Repo.aggregate(from(e in Entry, where: e.subject_kind == "variable"), :count) == 7
    end

    test "a repository's variables go with it", %{scope: scope, site: site} do
      own = set!(scope, site, "SITE", "x")
      Repo.delete!(site)
      assert Variables.get_variable(scope, own.id) == {:error, :not_found}
    end
  end
end
