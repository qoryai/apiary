defmodule Apiary.ModelKeys.LabelMigrationTest do
  # The migration that adds `secret_values.label`, run down and up again inside the test's
  # transaction, which rolls it all back: down drops the column with the names, up adds it
  # again, empty and nullable, and the rows stay. It changes the schema under every other
  # test, so this is not async.
  use Apiary.DataCase, async: false

  import Apiary.ModelKeysFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Connections

  @moduletag needs: [:factory, :secrets]
  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one.
  @moduletag :capture_log

  @version 20_261_204_090_000
  @migration Apiary.Repo.Migrations.AddALabelToSecretValues
  @options [log: false, migration_lock: false]

  setup_all do
    unless Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_add_a_label_to_secret_values.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp column do
    %{rows: rows} =
      Repo.query!(
        "SELECT data_type, is_nullable FROM information_schema.columns " <>
          "WHERE table_name = 'secret_values' AND column_name = 'label'"
      )

    rows
  end

  test "the label column is nullable text, and down drops it with its names" do
    assert column() == [["text", "YES"]]
    %{scope: scope, workspace: workspace} = sign_up_fixture()

    {:ok, provider, value_id} =
      Connections.add_key(scope, %{
        "provider" => "anthropic",
        "label" => "Night runs",
        "value" => "sk-ant-fixture-key-0123456789-9c2e",
        "applies_to" => "selected",
        "workspace_ids" => [workspace.id]
      })

    assert key_value!(provider, value_id).label == "Night runs"

    assert :ok = Ecto.Migrator.down(Repo, @version, @migration, @options)
    assert column() == []
    assert Repo.aggregate("secret_values", :count) == 1

    assert :ok = Ecto.Migrator.up(Repo, @version, @migration, @options)
    assert column() == [["text", "YES"]]
    assert key_value!(provider, value_id).label == nil
  end
end
