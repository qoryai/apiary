defmodule Apiary.Variables.AgentTest do
  use ExUnit.Case, async: true

  alias Apiary.Variables.Agent

  describe "name/1" do
    test "is the name without AGENT_, removed once" do
      assert Agent.name("AGENT_TEST_USER") == "TEST_USER"
      assert Agent.name("AGENT__X") == "_X"
      assert Agent.name("AGENT_x") == "x"
      assert Agent.name("AGENT_AGENT_X") == "AGENT_X"
    end

    test "is nil without the upper-case prefix, and for a name a save refuses" do
      for name <- ["TEST_USER", "agent_x", "Agent_X", "AGENTX", "MY_AGENT_X"],
          do: assert(Agent.name(name) == nil, name)

      for name <- ["AGENT_", "AGENT_1X", "AGENT_QORY_X", "AGENT_qory_x", "AGENT_X-Y"],
          do: assert(Agent.name(name) == nil, name)
    end
  end

  describe "refusal/1" do
    test "refuses AGENT_ alone, a digit after it, and a name reserved for Forager after it" do
      assert Agent.refusal("AGENT_") == :no_name
      assert Agent.refusal("AGENT_1X") == :not_a_name
      assert Agent.refusal("AGENT_9") == :not_a_name
      assert Agent.refusal("AGENT_QORY_X") == :reserved
      assert Agent.refusal("AGENT_QORY_") == :reserved
      assert Agent.refusal("AGENT_qory_x") == :reserved
    end

    test "allows every other name, the lower-case prefix included" do
      for name <- [
            "AGENT_TEST_USER",
            "AGENT__1",
            "AGENT_AGENT_X",
            "AGENT_GITHUB_TOKEN",
            "agent_",
            "agent_1x",
            "Agent_QORY_X",
            "AGENT",
            "TEST_USER"
          ],
          do: assert(Agent.refusal(name) == nil, name)
    end
  end

  describe "left_out?/1" do
    test "is true for an AGENT_ name whose name without the prefix is on Forager's deny list" do
      for name <- [
            "AGENT_GITHUB_TOKEN",
            "AGENT_PATH",
            "AGENT_http_proxy",
            "AGENT_ANTHROPIC_API_KEY"
          ],
          do: assert(Agent.left_out?(name), name)
    end

    test "is false for any other name" do
      for name <- ["AGENT_TEST_USER", "GITHUB_TOKEN", "agent_github_token", "AGENT_", "AGENT_1X"],
          do: refute(Agent.left_out?(name), name)
    end
  end
end
