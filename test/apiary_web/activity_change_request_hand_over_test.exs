defmodule ApiaryWeb.ActivityChangeRequestHandOverTest do
  # The Activity line of `change_request.hand_over`: a change request's entry written
  # again because its work item was handed over for review, or moved back before that
  # (`Apiary.Artifacts.Handover`). Its label is offered in the filter, in the same words in
  # every domain, and its sentence says which, with the change request in the words of the
  # work item's integration, else "change request", in every domain.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Ecto.Query, only: [from: 2]

  alias Apiary.{Audit, Processes, Repo}
  alias Apiary.Audit.Entry
  alias ApiaryWeb.Activity.Describer.Core

  @moduletag needs: :factory

  defp entry(handed_over, work_item_id \\ Ecto.UUID.generate()),
    do: %Entry{
      action: "change_request.hand_over",
      actor_kind: :instance,
      details: %{"handed_over" => handed_over, "change_request_id" => "av_7k2m9q4v1x8z3c5d"},
      subject_kind: "work_item",
      subject_id: work_item_id
    }

  defp said(handed_over),
    do: Core.sentence(:"change_request.hand_over", entry(handed_over), %{})

  # A work item whose integration calls a change request of the kind `pull-request` a pull
  # request, and whose workspace's current process version delivers that kind.
  defp naming_work_item(scope) do
    work_item = work_item_fixture(scope)
    nouns = %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}

    {1, _rows} =
      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^work_item.adapter_id),
        set: [change_kinds: ["pull-request"], change_nouns: nouns]
      )

    delivered = %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "after_gate"}
    }

    template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
    version = Processes.current(scope.workspace)

    {1, _rows} =
      Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
        set: [template: template]
      )

    work_item
  end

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

  test "the software domain says the same words where the integration has none" do
    Gettext.with_locale(ApiaryWeb.Gettext, "en@software", fn ->
      assert Core.label(:"change_request.hand_over") == "Change request handover"
      assert said(true) == "The change request is handed over for review"
      assert said(false) == "The change request is no longer handed over for review"
    end)
  end

  test "the sentence says the change request in the words of the work item's integration" do
    %{scope: scope} = sign_up_fixture()
    naming = naming_work_item(scope)
    plain = work_item_fixture(scope)
    entries = [entry(true, naming.id), entry(false, naming.id), entry(true, plain.id)]

    names = Audit.names(scope, entries)
    assert names.change_nouns == %{naming.id => %{one: "pull request", other: "pull requests"}}

    # Only the entries of a handover ask for the words.
    other = %{entry(true, naming.id) | action: "work_item.take_in"}
    assert Audit.names(scope, [other]).change_nouns == %{}

    for locale <- ["en", "en@software"] do
      Gettext.with_locale(ApiaryWeb.Gettext, locale, fn ->
        assert Enum.map(entries, &Core.sentence(:"change_request.hand_over", &1, names)) == [
                 "The pull request is handed over for review",
                 "The pull request is no longer handed over for review",
                 "The change request is handed over for review"
               ]
      end)
    end
  end
end
