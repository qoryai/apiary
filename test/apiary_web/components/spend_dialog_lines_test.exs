defmodule ApiaryWeb.SpendDialogLinesTest do
  use Apiary.DataCase, async: true

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias ApiaryWeb.RichText
  alias ApiaryWeb.SpendDialog

  # The pool of a run's machine in the line on what starts (`SpendDialog.test_line/1`):
  # none, one or several pools serve the workspace.
  test "no pool: a machine; one pool: a machine of the pool; several: a machine of a pool in the workspace" do
    scope = scope_fixture()

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on a machine. The run uses model tokens."

    pool_fixture(scope, name: "build-eu")

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on a machine of build-eu. " <>
               "The run uses model tokens."

    pool_fixture(scope, name: "build-us")

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on a machine of a pool in " <>
               "#{scope.workspace.name}. The run uses model tokens."
  end

  # The line of a run of a stage's workflow (`SpendDialog.run_line/2`): the stage first,
  # then the workflow, as code, and the machine.
  test "a run of a workflow: the stage, then the workflow and the machine" do
    scope = scope_fixture()
    pool_fixture(scope, name: "build-eu")

    line = SpendDialog.run_line({:workflow, "triage-review", "Build"}, scope.workspace)

    assert RichText.plain_text(line) ==
             "Starts Build: a run of triage-review on a machine of build-eu. " <>
               "The run uses model tokens."

    assert {:m, "triage-review"} in line
  end

  # The line of a target's Rebuild (`SpendDialog.build_line/1`): it names the workspace
  # and no pool, as each machine architecture builds its image.
  test "Rebuild: in the workspace, the next run on each machine architecture builds the image again" do
    scope = scope_fixture()

    assert scope.workspace.name == "Main"

    assert SpendDialog.build_line(scope.workspace) ==
             "In Main, the next run on each machine architecture builds the image again first."
  end
end
