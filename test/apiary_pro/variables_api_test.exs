defmodule ApiaryPro.VariablesApiTest do
  # The organisation's level in the variable list of a diagnostics key
  # (`Apiary.VariablesApi`), as the edition keeps it (`ApiaryPro.Edition`,
  # `organisation_variables/2`): its variables and its secrets' names, at the organisation
  # and inherited below it; and the set and the unset the edition answers for a member.
  # The route is `ApiaryWeb.Contract.VariablesControllerTest`'s.
  # Not async: the instance's features are the node's.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures

  alias Apiary.{Edition, Features, Secrets, VariablesApi}
  alias ApiaryPro.OrganisationVariables

  @moduletag with_features: Features.all()
  # The organisation's variables need `secrets`: they run only where both are on.
  @moduletag needs: :organisation_variables

  @secret_value "s3cr3t-example-value"

  setup do
    %{scope: owner, organisation: organisation} = sign_up_fixture()

    site =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: organisation.id,
        workspace_id: owner.workspace.id,
        system: "github.example",
        path: "example/site",
        first_seen_at: DateTime.utc_now()
      })

    {:ok, _} =
      OrganisationVariables.create(owner, %{
        name: "API_URL",
        value: "https://api.example.com",
        locked: true
      })

    {:ok, _} = OrganisationVariables.create(owner, %{name: "log_level", value: "info"})

    {:ok, _} =
      Secrets.create_organisation_secret(owner, %{name: "TEST_PASSWORD", value: @secret_value})

    %{owner: owner, organisation: organisation, site: site}
  end

  defp list!(organisation, workspace \\ nil, target \\ nil) do
    {:ok, document} =
      VariablesApi.list(%{organisation: organisation.slug, workspace: workspace, target: target})

    assert Apiary.DiagnosticsSchema.validate(Apiary.DiagnosticsSchema.variables(), document) ==
             :ok

    refute inspect(document) =~ @secret_value
    Enum.map(document["variables"], &{&1["name"], &1["scope"], &1["locked"], &1["value"]})
  end

  test "an organisation lists its variables and its secrets' names", %{organisation: organisation} do
    assert list!(organisation) == [
             {"API_URL", "organisation", true, "https://api.example.com"},
             {"log_level", "organisation", false, "info"},
             {"TEST_PASSWORD", "organisation", false, nil}
           ]
  end

  test "a workspace and a target inherit them, a lock holding against both",
       %{owner: owner, organisation: organisation, site: site} do
    {:ok, _} =
      Apiary.Variables.create_variable(owner, :workspace, %{name: "log_level", value: "debug"})

    {:ok, _} = Apiary.Variables.create_variable(owner, site, %{name: "log_level", value: "warn"})

    assert list!(organisation, owner.workspace.slug) == [
             {"API_URL", "organisation", true, "https://api.example.com"},
             {"log_level", "workspace", false, "debug"},
             {"TEST_PASSWORD", "organisation", false, nil}
           ]

    assert list!(organisation, owner.workspace.slug, site.public_id) == [
             {"API_URL", "organisation", true, "https://api.example.com"},
             {"log_level", "target", false, "warn"},
             {"TEST_PASSWORD", "organisation", false, nil}
           ]
  end

  test "without the feature, an organisation lists nothing", %{organisation: organisation} do
    # The variables are made with the feature on; the instance then runs without it.
    Application.put_env(:apiary, :features, Features.all() -- [:organisation_variables])
    on_exit(fn -> Application.put_env(:apiary, :features, Features.all()) end)
    assert list!(organisation) == []
  end

  describe "the edition's set and unset" do
    test "a set changes the value, keeping the spelling and the lock; a new name is unlocked",
         %{owner: owner, organisation: organisation} do
      assert {:ok, %{name: "API_URL", locked: true, value: "https://api2.example.com"}} =
               Edition.organisation_variables(
                 owner,
                 {:set, "api_url", "https://api2.example.com"}
               )

      assert {:ok, %{name: "REGION", locked: false, value: "eu-west-1"}} =
               Edition.organisation_variables(owner, {:set, "REGION", "eu-west-1"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Edition.organisation_variables(owner, {:set, "test_password", "x"})

      assert changeset.errors[:name]

      assert {"REGION", "organisation", false, "eu-west-1"} in list!(organisation)
    end

    test "an unset deletes the name, and is not found for a name not set",
         %{owner: owner, organisation: organisation} do
      assert {:ok, %{name: "log_level"}} =
               Edition.organisation_variables(owner, {:unset, "LOG_LEVEL"})

      refute Enum.any?(list!(organisation), &(elem(&1, 0) == "log_level"))
      assert Edition.organisation_variables(owner, {:unset, "LOG_LEVEL"}) == {:error, :not_found}
    end

    test "a member who may not edit changes nothing", %{owner: owner, organisation: organisation} do
      member = member_fixture(owner, :member).scope

      assert Edition.organisation_variables(member, {:set, "REGION", "eu"}) ==
               {:error, :forbidden}

      assert Edition.organisation_variables(member, {:unset, "log_level"}) == {:error, :forbidden}
      assert {"log_level", "organisation", false, "info"} in list!(organisation)
    end
  end
end
