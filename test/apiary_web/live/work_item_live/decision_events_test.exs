defmodule ApiaryWeb.WorkItemLive.DecisionEventsTest do
  # Each act of the work item page is known to the decision that a member makes in a
  # program on their computer: `ApiaryWeb.WorkItemLive.Decision` has it, or it is left out
  # on purpose. An act that the page adds fails here until it is in this list.
  use ExUnit.Case, async: true

  @before_compile Apiary.TestSetup

  @moduletag needs: [:workflow_model, :factory]

  @show "lib/apiary_web/live/work_item_live/show.ex"

  @events %{
    # Acts of the decision, or labels of what is on the page only.
    "close" => :in_decision,
    "comment_round" => :in_decision,
    "confirm" => :in_decision,
    "explore_again" => :in_decision,
    "named_round" => :in_decision,
    "send" => :in_decision,
    "stage_approve" => :in_decision,
    "stage_check" => :in_decision,
    "stage_move" => :in_decision,
    "stage_resolve" => :in_decision,
    "start_at" => :in_decision,
    # What a person does on the page alone: undoes a take in, starts another process,
    # cancels a run, posts a comment again that did not reach the ticket.
    "cancel_run" => :left_out,
    "post_again" => :left_out,
    "side_start" => :left_out,
    "undo" => :left_out,
    # Takes the work item back from the member who has it: a program hands it back with a
    # call of its own.
    "ask_leave" => :left_out,
    "keep_with_member" => :left_out,
    "leave_member" => :left_out,
    # A reply to one comment: a program has one comment for the whole stage.
    "reply" => :left_out,
    # What the page opens and keeps before an act.
    "answer_draft" => :left_out,
    "answer_recover" => :left_out,
    "ask_cancel_run" => :left_out,
    "ask_close" => :left_out,
    "ask_delete_comment" => :left_out,
    "ask_move_back" => :left_out,
    "cancel_question" => :left_out,
    "feedback_go" => :left_out,
    "feedback_recover" => :left_out,
    "film_line" => :left_out,
    "keep_running" => :left_out,
    "mockup-areas" => :left_out,
    "mockup-comment" => :left_out,
    "mockup-shown" => :left_out,
    "open_fold" => :left_out,
    "open_frame" => :left_out,
    "page_draft" => :left_out,
    "show_earlier_comments" => :left_out,
    "spend_cancel" => :left_out,
    "spend_confirm" => :left_out,
    "spend_version" => :left_out,
    "stage_escalation_change" => :left_out,
    "stage_move_change" => :left_out
  }

  defp literal({:=, _, [event, _name]}), do: literal(event)
  defp literal(event) when is_binary(event), do: [event]
  defp literal(_variable), do: []

  test "every act of the page is in the decision, or left out on purpose" do
    ast = @show |> File.read!() |> Code.string_to_quoted!()

    # The names in the page's two lists, and those that a clause of `handle_event/3` has.
    {_ast, lists} =
      Macro.prewalk(ast, %{clauses: []}, fn
        {:@, _, [{name, _, [value]}]} = node, lists when name in [:actions, :stage_events] ->
          {events, _binding} = Code.eval_quoted(value)
          {node, Map.put(lists, name, events)}

        {:handle_event, _, [event, _params, {_, _, _}]} = node, lists ->
          {node, Map.update!(lists, :clauses, &(literal(event) ++ &1))}

        node, lists ->
          {node, lists}
      end)

    assert %{actions: [_ | _], stage_events: [_ | _], clauses: [_ | _]} = lists
    events = lists |> Map.values() |> Enum.concat() |> Enum.uniq()

    assert events -- Map.keys(@events) == [], """
    #{Enum.join(events -- Map.keys(@events), ", ")}: add the act to
    lib/apiary_web/live/work_item_live/decision.ex and to @events here, or say in @events
    why it is left out.
    """

    assert Map.keys(@events) -- events == [], """
    #{Enum.join(Map.keys(@events) -- events, ", ")}: the page has no such act any more. Take
    it out of @events here, and out of lib/apiary_web/live/work_item_live/decision.ex.
    """
  end
end
