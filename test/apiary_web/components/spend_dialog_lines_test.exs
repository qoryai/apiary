defmodule ApiaryWeb.SpendDialogLinesTest do
  use Apiary.DataCase, async: true

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias ApiaryWeb.RichText
  alias ApiaryWeb.SpendDialog

  # The pool of a run's machine in the line on what starts (`SpendDialog.test_line/1`):
  # none, one or several pools serve the workspace.
  test "no pool: a machine; one pool: the pool; several: a machine of a pool in the workspace" do
    scope = scope_fixture()

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on a machine."

    pool_fixture(scope, name: "build-eu")

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on build-eu."

    pool_fixture(scope, name: "build-us")

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on a machine of a pool in " <>
               "#{scope.workspace.name}."
  end

  # The instance's pool, where it serves the workspace, in the words the pages use.
  test "the instance's pool: the Qory Pool" do
    scope = scope_fixture()
    instance_pool_fixture(name: "pool")

    assert SpendDialog.test_line(scope.workspace) ==
             "Starts a run of qory's hello example on the Qory Pool."

    line = SpendDialog.run_line({:workflow, "analyze-feedback", "Build"}, scope.workspace)
    assert RichText.plain_text(line) == "Starts Build on the Qory Pool."
  end

  # The line of a run of a stage's workflow (`SpendDialog.run_line/2`): the stage, then
  # the machine.
  test "a run of a workflow: the stage, then the machine" do
    scope = scope_fixture()
    pool_fixture(scope, name: "build-eu")

    line = SpendDialog.run_line({:workflow, "analyze-feedback", "Build"}, scope.workspace)

    assert RichText.plain_text(line) == "Starts Build on build-eu."
  end

  # The line of a process that Request changes starts (`SpendDialog.process_line/2`): the
  # workflow's name, else its id.
  test "a process that starts besides at take in: its workflow's name, else its id" do
    names = %{"analyze-feedback" => "Analyze feedback"}

    assert SpendDialog.process_line("analyze-feedback", names) == "Runs Analyze feedback."
    assert SpendDialog.process_line("fix-failed-checks", names) == "Runs fix-failed-checks."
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
