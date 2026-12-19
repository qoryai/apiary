defmodule Apiary.Runs.PathPatternTest do
  use ExUnit.Case, async: true

  alias Apiary.Runs.PathPattern

  describe "of/1" do
    test "an id is named after the segment before it, in the singular" do
      assert PathPattern.of("/repos/acme/shop/pulls/41") == "/repos/acme/shop/pulls/{pull}"

      assert PathPattern.of("/repos/acme/shop/issues/37/comments") ==
               "/repos/acme/shop/issues/{issue}/comments"

      assert PathPattern.of("/v1/runs/rn_6fvqdn2yna7n5mtt/artifacts/av_k2p8w5r1zt6n") ==
               "/v1/runs/{run}/artifacts/{artifact}"

      assert PathPattern.of("/v1/repositories/12/branches/9") ==
               "/v1/repositories/{repository}/branches/{branch}"

      assert PathPattern.of("/v1/statuses/7/caches/8") == "/v1/statuses/{status}/caches/{cache}"
    end

    test "the four kinds of id: digits, a UUID, hex of 7 or more, a prefixed id" do
      for id <- [
            "41",
            "0d5055a4-23b2-43c1-80d1-cf750164562e",
            "9f86d081",
            "DEADBEEF00",
            "rn_6fvqdn2yna7n5mtt"
          ] do
        assert PathPattern.of("/items/" <> id) == "/items/{item}", id
      end
    end

    test "what is no id stays" do
      for path <- [
            "/v1/messages",
            "/simple/requests/",
            "/acme/shop.git/info/refs",
            "/v2/cafe12",
            "/files/proposal.md",
            "/items/av_files",
            "/react-dom"
          ] do
        assert PathPattern.of(path) == path
      end
    end

    test "an id with no word before it is {id}" do
      assert PathPattern.of("/41") == "/{id}"
      assert PathPattern.of("/items/41/42") == "/items/{item}/{id}"
      assert PathPattern.of("") == ""
    end
  end

  describe "group/1" do
    test "sums the counts of the paths of each pattern, the highest first" do
      assert PathPattern.group([
               {"/repos/acme/shop/pulls/41", 3},
               {"/repos/acme/shop/issues/41/comments", 2},
               {"/repos/acme/shop/pulls/38", 1},
               {"/repos/acme/shop/issues/37/comments", 1},
               {"/zen", 3}
             ]) == [
               {"/repos/acme/shop/pulls/{pull}", 4},
               {"/repos/acme/shop/issues/{issue}/comments", 3},
               {"/zen", 3}
             ]
    end

    test "an empty path has no pattern" do
      assert PathPattern.group([{"", 5}, {"/a", 1}]) == [{"/a", 1}]
      assert PathPattern.group([{"", 5}]) == []
    end
  end
end
