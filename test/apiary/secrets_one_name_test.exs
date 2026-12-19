defmodule Apiary.SecretsOneNameTest do
  # A stored secret's name and a variable's are one name across the levels
  # (`Apiary.Variables.Resolution`): a lower level's overrides a higher one's, whichever
  # kind each is, and a lock holds for both.
  use Apiary.DataCase, async: true

  @moduletag needs: :secrets

  import Apiary.OrganisationsFixtures

  alias Apiary.{Secrets, Variables}
  alias Apiary.Audit.Entry
  alias Apiary.Variables.Resolution

  @locked_above "is locked above, so it cannot be set here"
  @set_here "is already set here, compared without case"

  setup do
    owner = sign_up_fixture()
    %{scope: owner.scope, site: target!(owner.scope, "acme/site")}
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

  defp variable!(scope, holder, name, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(scope, holder, Map.merge(%{name: name, value: "v"}, attrs))

    variable
  end

  defp secret!(scope, holder, name) do
    {:ok, secret} = Secrets.create_secret(scope, %{name: name, value: "s"}, holder)
    secret
  end

  defp error(changeset), do: elem(changeset.errors[:name], 0)

  test "a target's secret overrides the workspace's variable, which no run of it receives",
       %{scope: scope, site: site} do
    variable!(scope, :workspace, "API_URL")
    secret!(scope, site, "API_URL")

    assert Variables.for_run(scope.workspace, site) == %{}
    assert Variables.for_run(scope.workspace) == %{"API_URL" => "v", "AGENT_API_URL" => "v"}

    {:ok, resolution} = Variables.resolve(scope, site)
    assert %{kind: :secret, set_by: :target, value: nil} = Resolution.entry(resolution, "API_URL")
    # The secret counts once toward a run's limit, and adds no byte.
    assert Resolution.size(resolution) == %{names: 1, bytes: 0}

    # The workspace's page reads the target's secret as its own value of the name.
    assert {:ok, %{"api_url" => [%{state: :own}]}} = Variables.repository_overrides(scope)
  end

  # A row written past the save's checks, as rows of both kinds of one name at one level
  # are: a save refuses the pair.
  defp held_variable!(scope, name) do
    Repo.insert!(%Apiary.Variables.Variable{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      name: name,
      value: "v"
    })
  end

  test "a variable at the level of a secret of the same name is the one in force",
       %{scope: scope, site: site} do
    secret!(scope, :workspace, "API_URL")
    held_variable!(scope, "API_URL")

    assert Variables.for_run(scope.workspace, site) == %{
             "API_URL" => "v",
             "AGENT_API_URL" => "v"
           }
  end

  test "a workspace's locked secret sets aside a target's variable and refuses new ones",
       %{scope: scope, site: site} do
    variable!(scope, site, "TOKEN")
    secret = secret!(scope, :workspace, "TOKEN")
    assert Variables.for_run(scope.workspace, site) == %{"TOKEN" => "v", "AGENT_TOKEN" => "v"}

    assert {:ok, %{locked: true} = secret} = Secrets.lock_secret(scope, secret)
    assert Variables.for_run(scope.workspace, site) == %{}

    assert %{set_by: :workspace, locked_by: :workspace, ignored: [:target]} =
             Resolution.entry(elem(Variables.resolve(scope, site), 1), "TOKEN")

    assert {:error, changeset} =
             Variables.create_variable(scope, target!(scope, "acme/shop"), %{
               name: "token",
               value: "v"
             })

    assert error(changeset) == @locked_above

    assert {:error, changeset} =
             Secrets.create_secret(
               scope,
               %{name: "TOKEN", value: "s"},
               target!(scope, "acme/docs")
             )

    assert error(changeset) == @locked_above

    # Unlocked, the target's variable is in force again.
    assert {:ok, %{locked: false}} = Secrets.unlock_secret(scope, secret)
    assert Variables.for_run(scope.workspace, site) == %{"TOKEN" => "v", "AGENT_TOKEN" => "v"}

    changes =
      Repo.all(
        from e in Entry,
          where: e.subject_id == ^secret.id,
          order_by: [asc: e.inserted_at, asc: e.id],
          select: e.details["change"]
      )

    assert changes == ["created", "locked", "unlocked"]

    # Activity says each change in a line of its own.
    sentences =
      Repo.all(
        from e in Entry,
          where: e.subject_id == ^secret.id,
          order_by: [asc: e.inserted_at, asc: e.id]
      )
      |> Enum.map(&ApiaryWeb.Activity.Describer.Core.sentence(Apiary.Audit.action(&1), &1, %{}))

    assert sentences == [
             "Created a stored secret",
             "Locked a secret",
             "Unlocked a secret"
           ]
  end

  test "a workspace's locked variable refuses a target's secret of its name, new or renamed",
       %{scope: scope, site: site} do
    variable!(scope, :workspace, "TOKEN", %{locked: true})

    assert {:error, changeset} =
             Secrets.create_secret(scope, %{name: "token", value: "s"}, site)

    assert error(changeset) == @locked_above

    other = secret!(scope, site, "OTHER")
    assert {:error, changeset} = Secrets.update_secret(scope, other, %{name: "TOKEN"})
    assert error(changeset) == @locked_above
  end

  test "a workspace's locked secret holds beside its variable of the same name",
       %{scope: scope, site: site} do
    {:ok, _locked} = Secrets.lock_secret(scope, secret!(scope, :workspace, "PAIR"))
    held_variable!(scope, "PAIR")

    assert {:error, changeset} =
             Variables.create_variable(scope, site, %{name: "PAIR", value: "v"})

    assert error(changeset) == @locked_above
  end

  test "a workspace's lock sets aside the target's AGENT_ name, which is still saved",
       %{scope: scope, site: site} do
    variable!(scope, :workspace, "TOKEN", %{locked: true})
    variable!(scope, site, "AGENT_TOKEN")

    assert Variables.for_run(scope.workspace, site) == %{"TOKEN" => "v", "AGENT_TOKEN" => "v"}

    {:ok, _secret} = Secrets.lock_secret(scope, secret!(scope, :workspace, "KEY"))
    variable!(scope, site, "AGENT_KEY")

    refute Map.has_key?(Variables.for_run(scope.workspace, site), "AGENT_KEY")
  end

  test "a name is one at a level: a secret and a variable of it refuse each other",
       %{scope: scope, site: site} do
    variable!(scope, :workspace, "TOKEN")

    assert {:error, changeset} = Secrets.create_secret(scope, %{name: "token", value: "s"})
    assert error(changeset) == @set_here

    secret!(scope, site, "KEY")

    assert {:error, changeset} =
             Variables.create_variable(scope, site, %{name: "Key", value: "v"})

    assert error(changeset) == @set_here

    # Each at another level is an override.
    assert %{name: "TOKEN"} = secret!(scope, site, "TOKEN")
    assert %{name: "KEY"} = variable!(scope, :workspace, "KEY")
  end

  test "a name spelled otherwise by the other kind in the chain is refused",
       %{scope: scope, site: site} do
    secret!(scope, site, "API_URL")

    assert {:error, changeset} =
             Variables.create_variable(scope, :workspace, %{name: "Api_Url", value: "v"})

    assert {"is %{name} elsewhere in this workspace: use the same spelling", [name: "API_URL"]} =
             changeset.errors[:name]

    variable!(scope, :workspace, "Region")

    assert {:error, changeset} =
             Secrets.create_secret(scope, %{name: "REGION", value: "s"}, site)

    assert {"is %{name} elsewhere in this workspace: use the same spelling", [name: "Region"]} =
             changeset.errors[:name]
  end

  test "a target's secret is not locked", %{scope: scope, site: site} do
    secret = secret!(scope, site, "TOKEN")
    assert {:error, :not_found} = Secrets.lock_secret(scope, secret)
    refute Repo.reload!(secret).locked
  end

  test "a target's secret that overrides a workspace's variable adds no name to the target",
       %{scope: scope, site: site} do
    for i <- 1..62, do: variable!(scope, :workspace, "W#{i}")
    variable!(scope, :workspace, "BIG")

    assert {:error, _changeset} =
             Variables.create_variable(scope, site, %{name: "MORE", value: ""})

    # The secret takes BIG's place: the target sets 63 still, and a new name is refused.
    assert %{name: "BIG"} = secret!(scope, site, "BIG")
    assert {:error, changeset} = Secrets.create_secret(scope, %{name: "MORE", value: "s"}, site)
    assert error(changeset) =~ "variables and secrets"
  end
end
