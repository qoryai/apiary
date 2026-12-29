defmodule Apiary.Stages.PointsTest do
  # The points Core writes for the causes the stage runner sets (`Apiary.Stages.Points`):
  # one sentence on what is wrong, with the action run_again, and a stopped run's fix in
  # `fix` where its cause has one (`Apiary.Stages.StopCause.parts/2`).
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.{Points, StopCause}
  alias Apiary.WorkItems.WorkItem

  setup do
    %{scope: scope} = sign_up_fixture()

    work_item = %WorkItem{
      id: Ecto.UUID.generate(),
      workspace_id: scope.workspace.id,
      organisation_id: scope.organisation.id,
      number: 12,
      target_system: "git.example.com",
      target_path: "acme/web-shop"
    }

    %{work_item: work_item, ws: scope.workspace.name}
  end

  # The point of a run that ended with `cause`, as the stage runner stores it.
  defp stopped(cause, work_item, fields \\ []) do
    run =
      struct(
        %DispatchRun{
          id: Ecto.UUID.generate(),
          workspace_id: work_item.workspace_id,
          organisation_id: work_item.organisation_id,
          state: :ended,
          end_cause: cause
        },
        fields
      )

    {cause, fix} = StopCause.parts(run, work_item)
    Points.run_stopped(cause, fix)
  end

  test "a round limit is one point with the rounds that ran" do
    assert Points.round_limit(3, 3, []) == [
             %{"text" => "The agent used 3 of 3 review rounds.", "action" => "run_again"}
           ]
  end

  test "a round limit of one round says round" do
    assert Points.round_limit(1, 1, []) == [
             %{"text" => "The agent used 1 of 1 review round.", "action" => "run_again"}
           ]

    assert [
             %{
               "text" =>
                 "The agent used 1 of 1 review round, and 1 blocking finding is still open."
             }
           ] =
             Points.round_limit(1, 1, [blocking("A.")])
  end

  test "past the limit, a round limit's point has the rounds that ran and no limit" do
    assert Points.round_limit(4, 3, []) == [
             %{"text" => "The agent used 4 review rounds.", "action" => "run_again"}
           ]

    assert Points.round_limit(2, 1, []) == [
             %{"text" => "The agent used 2 review rounds.", "action" => "run_again"}
           ]

    assert [
             %{
               "text" => "The agent used 4 review rounds, and 2 blocking findings are still open."
             }
           ] =
             Points.round_limit(4, 3, [blocking("A."), blocking("B.")])

    assert [%{"text" => "The agent used 2 review rounds, and 1 blocking finding is still open."}] =
             Points.round_limit(2, 1, [blocking("A.")])

    # At the limit the sentence has it.
    assert [
             %{
               "text" =>
                 "The agent used 3 of 3 review rounds, and 1 blocking finding is still open."
             }
           ] =
             Points.round_limit(3, 3, [blocking("A.")])
  end

  test "a round limit's point lists its open blocking findings with their severity, and no fix" do
    assert [point] = Points.round_limit(3, 3, [blocking("A."), blocking("B.")])

    assert point == %{
             "text" =>
               "The agent used 3 of 3 review rounds, and 2 blocking findings are still open.",
             "action" => "run_again",
             "findings" => [
               %{"severity" => "blocking", "text" => "A."},
               %{"severity" => "blocking", "text" => "B."}
             ]
           }

    assert [point] = Points.round_limit(3, 3, [])
    refute Map.has_key?(point, "findings")
  end

  test "a round limit's point lists 20 findings and counts them all" do
    findings = for n <- 1..21, do: blocking("f#{n}: A.")

    assert [%{"text" => text, "findings" => listed}] = Points.round_limit(3, 3, findings)
    assert text =~ "21 blocking findings"
    assert length(listed) == 20
  end

  test "a return limit's findings are one point each, with their severity" do
    assert Points.findings([blocking("A.")]) == [
             %{"text" => "A.", "action" => "run_again", "severity" => "blocking"}
           ]
  end

  defp blocking(text), do: %{severity: "blocking", text: text}

  test "start_fix/1 has the count of open findings and names no button" do
    assert Points.start_fix(1) == "Read the open finding."
    assert Points.start_fix(2) == "Read the 2 open findings."
  end

  test "a return limit's point is the count alone, with its stage" do
    assert [%{"text" => "Went back 2 times, the limit.", "return_stage" => "Build"} = point] =
             Points.return_limit(2, 2, "Build")

    refute Map.has_key?(point, "fix")
    refute Map.has_key?(point, "without_accept")

    assert [%{"text" => "Went back 1 time, the limit."}] = Points.return_limit(1, 1, "Build")
  end

  test "past the limit, a return limit's point has the returns and no limit" do
    assert [%{"text" => "Went back 3 times.", "return_stage" => "Build"}] =
             Points.return_limit(3, 2, "Build")

    assert [%{"text" => "Went back 2 times."}] = Points.return_limit(2, 1, "Build")
  end

  test "failed checks are one point for each output type, with the type's words" do
    assert Points.check_failed(["spec", "acceptance-criteria"], "Build") == [
             %{
               "text" => "Build wrote no spec.",
               "action" => "run_again",
               "missing_type" => "spec"
             },
             %{
               "text" => "Build wrote no acceptance criteria.",
               "action" => "run_again",
               "missing_type" => "acceptance-criteria"
             }
           ]
  end

  test "a stopped run with no fix has no fix", %{work_item: work_item} do
    assert stopped(:run_ended, work_item) == [
             %{"text" => "The stage ended without a result.", "action" => "run_again"}
           ]

    assert stopped(:lost, work_item) == [
             %{
               "text" => "The stage stopped reporting.",
               "action" => "run_again"
             }
           ]
  end

  test "a stopped run whose cause has a fix keeps the fix apart", %{
    work_item: work_item,
    ws: ws
  } do
    assert stopped(:run_refused, work_item, end_detail: "model_key_missing") == [
             %{
               "text" => "The stage did not start, because no model key is set.",
               "action" => "run_again",
               "fix" => "Owners and admins of #{ws} add a model key on the set-up step Model."
             }
           ]

    assert stopped(:ticket_gone, work_item) == [
             %{
               "text" =>
                 "The stage did not start, because the work item's ticket is no longer in Qory Apiary.",
               "action" => "run_again",
               "fix" => "Close the work item, or take the ticket in again."
             }
           ]
  end

  test "a run that failed after it wrote a proposal names the proposal's version", %{
    work_item: work_item
  } do
    assert Points.run_stopped(StopCause.failed_after_proposal(%DispatchRun{}, work_item, 1), nil) ==
             [
               %{
                 "text" => "The stage failed after it wrote proposal version 1.",
                 "action" => "run_again"
               }
             ]
  end
end
