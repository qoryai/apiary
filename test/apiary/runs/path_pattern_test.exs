defmodule Apiary.Runs.PathPatternTest do
  use ExUnit.Case, async: true

  alias Apiary.Runs.PathPattern

  @run "4f4d5746-95d1-4104-82a9-f4faa2c3a542"

  describe "of/1" do
    test "an id is named after the segment before it, in the singular" do
      assert PathPattern.of("/v1/runs/#{@run}/work-item") == "/v1/runs/{run}/work-item"

      assert PathPattern.of("/v1/runs/#{@run}/artifacts/av_t4ps1xf3r0s65ebs/files/proposal.md") ==
               "/v1/runs/{run}/artifacts/{artifact}/files/proposal.md"

      assert PathPattern.of(
               "/v2/a2821c4abc332987/e090eff24d467007/targets/725ab5c19dc08835/blobs/sha256:69245854ad5855991d16224f6abf55855d2d73922785206adea9c5c5988434a0"
             ) == "/v2/{v2}/{id}/targets/{target}/blobs/{blob}"

      assert PathPattern.of("/v1/repositories/#{@run}/branches/#{@run}") ==
               "/v1/repositories/{repository}/branches/{branch}"

      assert PathPattern.of("/v1/statuses/#{@run}/caches/#{@run}") ==
               "/v1/statuses/{status}/caches/{cache}"
    end

    test "the forms of id: digits, a UUID, a prefixed id, hex of 16 or more, a digest" do
      for id <- [
            "41",
            @run,
            "av_t4ps1xf3r0s65ebs",
            "725ab5c19dc08835",
            "sha256:707ad7e061a871d06bb8bc6ef2d0b8ea9b75402b106bfc31fae0b3e0806740e9"
          ] do
        assert PathPattern.of("/items/" <> id) == "/items/{item}", id
      end
    end

    test "what is no id stays" do
      for path <- [
            "/v1/messages",
            "/v1/messages/count_tokens",
            "/8wonders/website.git/info/refs",
            "/v2/shared/runtimes/claude/manifests/2.1.337",
            "/commits/9f86d081",
            "/items/av_files"
          ] do
        assert PathPattern.of(path) == path
      end
    end

    test "GitHub's numbers are ids" do
      assert PathPattern.of("/repos/acme/shop/pulls/41") == "/repos/acme/shop/pulls/{pull}"

      assert PathPattern.of("/repos/acme/shop/issues/41/comments") ==
               "/repos/acme/shop/issues/{issue}/comments"
    end

    test "an id with no word before it is {id}" do
      assert PathPattern.of("/#{@run}") == "/{id}"
      assert PathPattern.of("/items/#{@run}/#{@run}") == "/items/{item}/{id}"
      assert PathPattern.of("") == ""
    end
  end

  describe "rule_path/1" do
    test "a pattern with an id names its path up to the first id, then *" do
      assert PathPattern.rule_path("/v1/runs/{run}/artifacts/{artifact}") == "/v1/runs/*"
      assert PathPattern.rule_path("/repos/acme/shop/pulls/{pull}") == "/repos/acme/shop/pulls/*"
      assert PathPattern.rule_path("/{id}") == "/*"
    end

    test "a pattern with no id names its whole path" do
      assert PathPattern.rule_path("/v1/messages") == "/v1/messages"
      assert PathPattern.rule_path("/simple/requests/") == "/simple/requests/"
    end

    test "a path the policy cannot say, or one with a *, names none" do
      assert PathPattern.rule_path("/a*") == nil
      assert PathPattern.rule_path("/a b") == nil
    end
  end

  describe "sql_regex/1" do
    test "matches the paths of the pattern and no other" do
      digest = "sha256:69245854ad5855991d16224f6abf55855d2d73922785206adea9c5c5988434a0"

      for path <- [
            "/v1/runs/#{@run}/artifacts/av_t4ps1xf3r0s65ebs/files/proposal.md",
            "/repos/acme/shop/pulls/41",
            "/v2/a2821c4abc332987/e090eff24d467007/blobs/#{digest}",
            "/acme/shop.git/info/refs"
          ] do
        regex = path |> PathPattern.of() |> PathPattern.sql_regex() |> Regex.compile!()
        assert Regex.match?(regex, path), path
      end

      regex = "/repos/acme/shop.git/pulls/{pull}" |> PathPattern.sql_regex() |> Regex.compile!()
      refute Regex.match?(regex, "/repos/acme/shopXgit/pulls/41")
      refute Regex.match?(regex, "/repos/acme/shop.git/pulls/41/files")
      refute Regex.match?(regex, "/repos/acme/shop.git/pulls/head")
    end
  end

  describe "group/1" do
    test "sums the counts of the paths of each pattern, the highest first" do
      other = "72a41797-6aee-478d-a185-a5d147049ad3"

      assert PathPattern.group([
               {"/v1/runs/#{@run}/artifacts", 3},
               {"/v1/runs/#{@run}/work-item", 2},
               {"/v1/runs/#{other}/artifacts", 1},
               {"/v1/runs/#{other}/work-item", 1},
               {"/v1/messages", 3}
             ]) == [
               {"/v1/runs/{run}/artifacts", 4},
               {"/v1/messages", 3},
               {"/v1/runs/{run}/work-item", 3}
             ]
    end

    test "an empty path has no pattern" do
      assert PathPattern.group([{"", 5}, {"/a", 1}]) == [{"/a", 1}]
      assert PathPattern.group([{"", 5}]) == []
    end
  end
end
