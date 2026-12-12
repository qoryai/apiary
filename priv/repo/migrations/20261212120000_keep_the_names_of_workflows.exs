defmodule Apiary.Repo.Migrations.KeepTheNamesOfWorkflows do
  use Ecto.Migration

  # The name a harness gives each workflow, which screens show in place of its id:
  #
  #   * `workspaces.declared_names`, JSON, the name of each workflow of the workspace's
  #     snapshot, by id (`Apiary.Processes.declared_snapshot/1`). NULL until the next read
  #     of the harness.
  #   * `stacks.workflow_name`, the name of the workflow saved on the Harness page. NULL
  #     where none was kept.
  #
  # Adding a column with no default rewrites no row.
  def change do
    alter table(:workspaces) do
      add :declared_names, :map
    end

    alter table(:stacks) do
      add :workflow_name, :text
    end
  end
end
