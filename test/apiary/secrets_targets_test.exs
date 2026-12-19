defmodule Apiary.SecretsTargetsTest do
  use Apiary.DataCase, async: true

  @moduletag needs: :secrets

  import Apiary.OrganisationsFixtures

  alias Apiary.Secrets
  alias Apiary.Audit.Entry
  alias Apiary.Secrets.{DataKey, Secret, Value}

  @value "example-target-value-0123456789"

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

  defp create!(scope, name, holder) do
    {:ok, secret} = Secrets.create_secret(scope, %{name: name, value: @value}, holder)
    secret
  end

  test "a target's secret is listed and read at the target alone", %{scope: scope, site: site} do
    shop = target!(scope, "acme/shop")
    workspace = create!(scope, "API_TOKEN", :workspace)
    own = create!(scope, "SITE_TOKEN", site)

    assert own.target_id == site.id
    assert own.workspace_id == scope.workspace.id

    assert {:ok, [%Secret{name: "API_TOKEN"}]} = Secrets.list_secrets(scope)
    assert {:ok, [%Secret{name: "SITE_TOKEN"}]} = Secrets.list_secrets(scope, site)
    assert {:ok, []} = Secrets.list_secrets(scope, shop)

    assert {:ok, %Secret{name: "SITE_TOKEN"}} = Secrets.get_secret(scope, own.public_id, site)
    assert {:error, :not_found} = Secrets.get_secret(scope, own.public_id)
    assert {:error, :not_found} = Secrets.get_secret(scope, workspace.public_id, site)
    assert {:error, :not_found} = Secrets.get_secret(scope, own.public_id, shop)
  end

  test "a name is unique at the target whatever its case, and may be the workspace's",
       %{scope: scope, site: site} do
    create!(scope, "API_TOKEN", :workspace)
    create!(scope, "API_TOKEN", site)
    create!(scope, "API_TOKEN", target!(scope, "acme/shop"))

    assert {:error, changeset} =
             Secrets.create_secret(scope, %{name: "api_token", value: @value}, site)

    assert {"is already set here, compared without case", _} = changeset.errors[:name]
  end

  test "a target of another workspace is not found", %{scope: scope} do
    other = sign_up_fixture().scope
    theirs = target!(other, "acme/theirs")

    assert {:error, :not_found} =
             Secrets.create_secret(scope, %{name: "X", value: @value}, theirs)

    assert {:error, :not_found} = Secrets.list_secrets(scope, theirs)
    assert Repo.aggregate(Secret, :count) == 0
  end

  test "its value is kept under the workspace's data key, and revealed for a run of its target alone",
       %{scope: scope, site: site} do
    secret = create!(scope, "SITE_TOKEN", site)
    value = Repo.one!(from v in Value, where: v.secret_id == ^secret.id)

    assert %DataKey{workspace_id: workspace_id} = Repo.get!(DataKey, value.data_key_id)
    assert workspace_id == scope.workspace.id
    refute value.ciphertext =~ @value

    assert Secrets.reveal_for_sealing(scope.workspace, secret.public_id, nil) ==
             {:error, :not_found}

    place = %{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      target_id: site.id
    }

    fingerprint = :crypto.hash(:sha256, value.nonce <> value.ciphertext)
    assert Secrets.reveal_run_secret(place, secret.id) == {:ok, @value, fingerprint}

    # Read for a run of another target, or of none, it is not found.
    shop = target!(scope, "acme/shop")

    assert Secrets.reveal_run_secret(%{place | target_id: shop.id}, secret.id) ==
             {:error, :not_found}

    assert Secrets.reveal_run_secret(%{place | target_id: nil}, secret.id) == {:error, :not_found}
  end

  test "it is changed and deleted as a workspace's, and the trail says its target",
       %{scope: scope, site: site} do
    secret = create!(scope, "SITE_TOKEN", site)

    assert {:ok, %Secret{note: "For the site"}} =
             Secrets.update_secret(scope, secret, %{note: "For the site"})

    assert {:ok, _deleted} = Secrets.delete_secret(scope, secret)

    details =
      Repo.all(
        from e in Entry,
          where: e.subject_id == ^secret.id,
          order_by: [asc: e.inserted_at, asc: e.id],
          select: e.details
      )

    assert [%{"change" => "created", "level" => "target", "target_id" => target_id} | _] =
             details

    assert target_id == site.id
    assert length(details) == 3
  end

  @tag needs: [:secrets, :factory]
  test "it takes hosts, as a workspace's secret does", %{scope: scope, site: site} do
    assert {:ok, secret} =
             Secrets.create_secret(
               scope,
               %{
                 name: "REGISTRY_TOKEN",
                 value: @value,
                 package_source: %{hosts: ["registry.example.com"], scheme: "bearer"}
               },
               site
             )

    assert %Apiary.Secrets.PackageSource{
             hosts: ["registry.example.com"],
             paths: nil,
             reads_only: false
           } = secret.package_source

    assert {:ok, [listed]} = Secrets.list_secrets(scope, site)
    assert listed.package_source.hosts == ["registry.example.com"]

    assert {:ok, changed} =
             Secrets.mark_package_source(scope, secret, %{
               hosts: ["registry.example.com"],
               paths: ["/v2/*"],
               scheme: "bearer",
               reads_only: true
             })

    assert %{paths: ["/v2/*"], reads_only: true} = changed.package_source
    assert {:ok, unmarked} = Secrets.unmark_package_source(scope, changed)
    assert unmarked.package_source == nil

    # A secret of several values takes none, at the target as at the workspace.
    assert {:error, %Ecto.Changeset{} = several} =
             Secrets.create_secret(
               scope,
               %{
                 name: "SEVERAL",
                 values: [
                   %{value_id: "one", value: "value-one"},
                   %{value_id: "two", value: "value-two"}
                 ],
                 package_source: %{hosts: ["registry.example.com"], scheme: "bearer"}
               },
               site
             )

    assert errors_on(several).package_source == [
             "A secret with hosts takes one value. Remove the others."
           ]
  end

  test "it goes with its target", %{scope: scope, site: site} do
    create!(scope, "SITE_TOKEN", site)
    Repo.delete!(site)

    assert Repo.aggregate(Secret, :count) == 0
    assert Repo.aggregate(Value, :count) == 0
  end
end
