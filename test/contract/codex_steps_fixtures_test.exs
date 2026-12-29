defmodule Apiary.Contract.CodexStepsFixturesTest do
  # The steps of a Codex run, from the fixtures beside Forager's Codex descriptor at the
  # commit in `.forager-contract-ref` (`runtimes/codex/fixtures`): posted as a gateway posts
  # them, they are stored as received, and each call, prompt and subagent is an item of the
  # run's timeline, as Claude Code's are. The batch ends with an `after` step outside every
  # session, whose log line has `step` and no `session`.
  use ApiaryWeb.ConnCase, async: true

  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Ecto.Query

  alias Apiary.Repo
  alias Apiary.Runs.{Event, Projector, Record, Run}

  @moduletag :contract

  # The events of the Codex fixture `name`, `{type, data}` each, with the session's number,
  # which Forager's session adds.
  defp expected(name) do
    [contract_dir(), "runtimes/codex/fixtures", name, "expected", "events.jsonl"]
    |> Path.join()
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(fn line ->
      %{"type" => "dev.qory." <> type, "data" => data} = Jason.decode!(line)
      {type, Map.put(data, "session", 1)}
    end)
  end

  # Posts a run of one Codex session with `events` and an `after` step after it, projects
  # it and returns it.
  defp codex_run!(scope, events) do
    %{access_key: key, secret: secret} = contract_key_fixture(scope)
    {subject, [started]} = first_events()

    rest =
      [{"session.started", %{"session" => 1, "runtime" => "codex", "command" => "codex"}}] ++
        events ++
        [
          {"session.exited", %{"session" => 1, "state" => "succeeded", "exit_code" => 0}},
          {"run.step_started", %{"step" => 1, "name" => "after", "kind" => "after"}},
          {"run.log",
           %{"stream" => "stdout", "bytes" => Base.encode64("2 tests\n"), "step" => 1}},
          {"run.step_exited",
           %{"step" => 1, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 100}},
          {"run.exited", %{"state" => "succeeded", "exit_code" => 0, "duration_ms" => 1000}}
        ]

    batch = [
      started
      | for({{type, data}, n} <- Enum.with_index(rest, 3), do: wire_event(subject, n, type, data))
    ]

    assert build_conn() |> signed_post(key.key_id, secret, batch) |> response(202)

    run =
      Repo.one!(
        from r in Run, where: r.workspace_id == ^scope.workspace.id and r.node_run_id == ^subject
      )

    stored = Repo.all(from e in Event, where: e.run_id == ^run.id, order_by: e.sequence)
    assert Enum.map(stored, & &1.data) == Enum.map(batch, & &1["data"])

    {:ok, run} = Projector.project(run)
    run
  end

  defp items(scope, run), do: Record.items(scope, run, Record.timeline(scope, run).items)

  setup do
    %{scope: scope_fixture()}
  end

  test "each call of a Codex session is one item with its input and response", %{scope: scope} do
    items = items(scope, codex_run!(scope, expected("tools")))

    assert [%{text: "Add a note."}] = Enum.filter(items, &(&1.kind == :prompt))

    calls = Enum.filter(items, &(&1.kind == :tool))
    assert Enum.map(calls, & &1.tool) == ~w(Bash apply_patch view_image mcp__docs__search)
    assert Enum.all?(calls, &(&1.status == :finished))
    # Codex reports no time for a call: it is the time between the call's two events.
    assert Enum.all?(calls, &is_integer(&1.duration_ms))
    assert Enum.all?(calls, &match?([%{label: "input"}, %{label: "response"}], &1.wells))
  end

  test "a call whose end Codex does not report has no end", %{scope: scope} do
    calls =
      scope
      |> items(codex_run!(scope, expected("tools-without-end")))
      |> Enum.filter(&(&1.kind == :tool))

    assert Enum.map(calls, &{&1.tool, &1.status}) ==
             [{"Bash", :finished}, {"Bash", :no_end}, {"apply_patch", :no_end}]
  end

  test "a subagent's calls are on its lane", %{scope: scope} do
    items = items(scope, codex_run!(scope, expected("subagents")))

    assert [%{agent_id: reader}, %{agent_type: "default"}] =
             Enum.filter(items, &(&1.kind == :subagent_started))

    assert [%{id: "main"}, %{id: ^reader}, %{id: ^reader}] =
             for(%{kind: :tool, lane: lane} <- items, do: lane)

    assert Enum.count(items, &(&1.kind == :subagent_finished)) == 2
  end

  test "an after step outside every session is a step of the run with its log", %{scope: scope} do
    run = codex_run!(scope, [])

    assert [%{step: 1, kind: "after", state: "succeeded", exit_code: 0}] =
             Record.steps(scope, run)

    assert [%{stream: "stdout", bytes: "2 tests\n"}] = Record.step_log(scope, run, 1)
  end
end
