defmodule ApiaryWeb.ActivityChangeRequestHandOverTest do
  # The Activity line of `change_request.hand_over`: a change request's entry written
  # again because its work item was handed over for review, or moved back before that
  # (`Apiary.Artifacts.Handover`). Its label is offered in the filter, in the same words in
  # every domain, and its sentence says which, in the engine's words and in the software
  # domain's.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Audit.Entry
  alias ApiaryWeb.Activity.Describer.Core

  @moduletag needs: :factory

  defp entry(handed_over),
    do: %Entry{
      action: "change_request.hand_over",
      actor_kind: :instance,
      details: %{"handed_over" => handed_over, "change_request_id" => "av_7k2m9q4v1x8z3c5d"},
      subject_kind: "work_item",
      subject_id: Ecto.UUID.generate()
    }

  defp said(handed_over),
    do: Core.sentence(:"change_request.hand_over", entry(handed_over), %{})

  # The engine's words: the catalogue of English with no domain.
  defp in_engine_words(fun), do: Gettext.with_locale(ApiaryWeb.Gettext, "en", fun)

  test "the label, offered in the filter" do
    %{scope: scope} = sign_up_fixture()

    in_engine_words(fn ->
      assert Core.label(:"change_request.hand_over") == "Change request handover"
    end)

    assert Core.offered?(scope, :"change_request.hand_over")
  end

  test "the sentence for each value" do
    in_engine_words(fn ->
      assert said(true) == "The change request is handed over for review"
      assert said(false) == "The change request is no longer handed over for review"
    end)

    assert Core.sentence(:"change_request.hand_over", %{entry(true) | details: %{}}, %{}) == nil
  end

  test "the software domain's words" do
    Gettext.with_locale(ApiaryWeb.Gettext, "en@software", fn ->
      assert Core.label(:"change_request.hand_over") == "Change request handover"
      assert said(true) == "The pull request is handed over for review"
      assert said(false) == "The pull request is no longer handed over for review"
    end)
  end
end
