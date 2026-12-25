defmodule Apiary.WorkItems.PlaceNameTest do
  # The name of a work item's place (`Apiary.WorkItems.PlaceName`): what a number and a
  # title become, and the first name that no other work item of the organisation has.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches.WritePlace
  alias Apiary.WorkItems.PlaceName

  @moduletag needs: :factory

  defp next(workspace, number, title),
    do: Repo.transact(fn -> {:ok, PlaceName.next(workspace, number, title)} end) |> elem(1)

  describe "format/2" do
    test "is the number and the title's words, in a to z, 0 to 9 and single dashes" do
      long = String.duplicate("a", 50)

      for {title, name} <- [
            {"Show the shop's opening hours in the footer",
             "6-show-the-shops-opening-hours-in-the-footer"},
            {"Fix 2 of 10 prices", "6-fix-2-of-10-prices"},
            # Accents, composed and combining, and apostrophes go; the letter stays.
            {"Café menü À la carte", "6-cafe-menu-a-la-carte"},
            {"Cafe\u0301 I\u0307zmir", "6-cafe-izmir"},
            {"Straße GRÖẞE Größe", "6-strasse-grosse-grosse"},
            {"Don't, don\u2019t, don\u02BCt", "6-dont-dont-dont"},
            # A letter or a digit of another script is neither.
            {"Цена ٣٤ price ４ १", "6-price"},
            {"価格を直す", "6"},
            {"٣٤", "6"},
            {"\u212Aelvin", "6-kelvin"},
            {" -- !? ", "6"},
            {"", "6"},
            # At most 8 words.
            {"a b c d e f g h i j", "6-a-b-c-d-e-f-g-h"},
            # At most 50 characters after the number, in whole words.
            {long, "6-" <> long},
            {long <> "b", "6-" <> long},
            {long <> " b", "6-" <> long},
            {"ab " <> String.duplicate("c", 47), "6-ab-" <> String.duplicate("c", 47)},
            {"ab " <> String.duplicate("c", 48) <> " d", "6-ab"},
            # What git refuses in a branch name, and what a shell reads.
            {"../../a..b~1^2:x?*[y]\\z", "6-a-b-1-2-x-y-z"},
            {"HEAD@{1}", "6-head-1"},
            {"refs/heads/main.lock", "6-refs-heads-main-lock"},
            {"one\ntwo\r\n\tthree\u0000\u007F\u200B\u202E", "6-one-two-three"},
            {"$(rm -rf /) `id` && \"x\"", "6-rm-rf-id-x"},
            {"--force-", "6-force"}
          ] do
        assert PlaceName.format(6, title) == name, inspect(title)
      end
    end

    test "has only the characters of a name, whatever the title" do
      for char <-
            Enum.concat([0..0xFF, 0x300..0x36F, 0x660..0x669, 0x2000..0x20FF, 0xFF00..0xFF5E]) do
        title = <<char::utf8, ?a, char::utf8, char::utf8, ?b, char::utf8>>
        assert PlaceName.format(12, title) =~ ~r/\A12(-[a-z0-9]+)*\z/, inspect(title)
      end
    end
  end

  describe "next/3" do
    test "is the first free name in the organisation, and the plain one in another" do
      %{scope: scope, workspace: first, organisation: organisation} = sign_up_fixture()
      %{scope: elsewhere} = sign_up_fixture()
      [second, third, fourth] = for _ <- 1..3, do: workspace_fixture(organisation)

      assert work_item_fixture(scope, title: "Keep the price").place_name == "1-keep-the-price"

      # A title that spells the second name has it first.
      assert work_item_fixture(workspace_scope(scope.user, second), title: "Keep the price 2").place_name ==
               "1-keep-the-price-2"

      assert work_item_fixture(workspace_scope(scope.user, third), title: "Keep the price").place_name ==
               "1-keep-the-price-3"

      assert next(fourth, 1, "Keep the price") == "1-keep-the-price-4"
      assert next(first, 2, "Keep the price") == "2-keep-the-price"
      assert next(elsewhere.workspace, 1, "Keep the price") == "1-keep-the-price"
    end

    test "gives a number alone its suffix too" do
      %{scope: scope, organisation: organisation} = sign_up_fixture()
      assert work_item_fixture(scope, title: "価格").place_name == "1"
      assert next(workspace_fixture(organisation), 1, "価格") == "1-2"
    end

    # The rows of `write_places` outlive the workspace whose work item wrote them.
    test "takes no name whose place a run of the organisation wrote" do
      %{workspace: workspace, organisation: organisation} = sign_up_fixture()
      %{workspace: elsewhere} = sign_up_fixture()

      for {collection, path} <- [
            {"R_1", "qory/1-keep-the-price"},
            {"R_2", "qory/1-keep-the-price-2"},
            {"R_2", "2-keep-the-price"}
          ] do
        Repo.insert!(%WritePlace{
          organisation_id: organisation.id,
          collection: collection,
          path: path
        })
      end

      assert next(workspace, 1, "Keep the price") == "1-keep-the-price-3"
      assert next(workspace, 2, "Keep the price") == "2-keep-the-price"
      assert next(elsewhere, 1, "Keep the price") == "1-keep-the-price"
    end
  end
end
