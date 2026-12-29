defmodule ApiaryWeb.PreparationHostStepsTest do
  # The host's steps around the agent sessions in the Run list
  # (`ApiaryWeb.PreparationComponents`), in a run with a `commit` or a `merge` step: qory's
  # merge before the first session in Bring the work item up to date; after each session,
  # Record the changes, Update from the base, Run the checks, the hooks at its end and the
  # push, after its Save the outputs, in the order they ran; after the last session, once
  # the run has ended with its exit, Before the run ends. A
  # run marked lost keeps them in the last session, and none of them running. A run with
  # neither kind keeps its push in Save the outputs.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Apiary.Runs.Preparation
  alias ApiaryWeb.PreparationComponents

  @dispatched ~U[2026-12-09 09:00:00.000000Z]

  defp at(seconds), do: DateTime.add(@dispatched, round(seconds * 1000), :millisecond)

  # A step's or a session's place among the run's events: the tenths of seconds from
  # `dispatched` to its start.
  defp sequence(seconds), do: round(seconds * 10)

  defp machine do
    %{
      dispatch_id: "dp_0123456789abcdef",
      pool: %{id: "np_0123456789abcdef", name: "build-pool", place: :workspace},
      queued_at: nil,
      machine_type: nil,
      requested_at: DateTime.add(@dispatched, -4, :second),
      requested_ms: 3_000,
      started_as: nil,
      release_reason: nil,
      handed_over_at: @dispatched,
      ended_at: nil,
      end: nil,
      started: %{
        state: "succeeded",
        started_at: @dispatched,
        ended_at: at(40),
        duration_ms: 40_000
      }
    }
  end

  defp step(number, kind, name, started, changes \\ %{}) do
    Map.merge(
      %{
        number: number,
        name: name,
        sent_name: String.downcase(name),
        kind: kind,
        state: "succeeded",
        exit_code: 0,
        started_at: at(started),
        exited_at: at(started + 0.5),
        started_sequence: sequence(started),
        exited_sequence: sequence(started + 0.5),
        duration_ms: 500,
        helper: false,
        output: %{lines: [], truncated: false}
      },
      changes
    )
  end

  defp lines(texts) do
    lines =
      for {text, n} <- Enum.with_index(texts, 1), do: %{number: n, at: at(605), text: text}

    %{lines: lines, truncated: false}
  end

  defp session(n, started, ended) do
    %{
      session: n,
      sequence: sequence(started),
      started_at: at(started),
      end: %{
        result_at: nil,
        outcome: nil,
        turns: nil,
        duration_ms: nil,
        cost_usd: nil,
        exited_at: at(ended),
        state: "succeeded",
        reason: nil,
        exit_code: 0,
        model: nil
      }
    }
  end

  @push "Push work/3 to git.example.com/acme/shop"

  # A run with two agent sessions, from 100 s to 600 s and from 700 s to 900 s: qory's
  # merge before the first, then after each a commit, a merge and the push.
  defp preparation(changes \\ %{}) do
    sessions = [session(1, 100, 600), session(2, 700, 900)]

    %{
      machine: machine(),
      steps: [
        step(1, "fetch", "Fetch git.example.com/acme/shop", 41),
        step(3, "join", "Join session 1", 99),
        step(7, "join", "Join session 2", 699)
      ],
      after_session: [
        step(2, "merge", "Merge main into work/3", 50),
        step(4, "commit", @push, 601),
        step(5, "merge", "Merge main into work/3", 602),
        step(6, "push", @push, 603),
        step(8, "commit", @push, 901),
        step(9, "merge", "Merge main into work/3", 902),
        step(10, "push", @push, 903)
      ],
      log_pruned_at: nil,
      session_started_at: at(100),
      session_end: List.last(sessions).end,
      sessions: sessions,
      stopped: nil
    }
    |> Map.merge(changes)
  end

  # The Run list of a run that ended with its exit at 910 s; `alive: true` for a run that
  # is alive, `lost: true` for one marked lost, with no exit.
  defp section(preparation, opts \\ []) do
    alive = Keyword.get(opts, :alive, false)
    lost = Keyword.get(opts, :lost, false)

    render_component(&PreparationComponents.run_list/1,
      preparation: preparation,
      alive: alive,
      run_state: if(lost, do: "lost"),
      run_exited_at: if(not alive and not lost, do: at(910))
    )
    |> LazyHTML.from_fragment()
  end

  # The states of every row of the list.
  defp states(html),
    do: html |> LazyHTML.query("[data-state]") |> LazyHTML.attribute("data-state")

  defp names(html, selector) do
    html |> LazyHTML.query(selector) |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  # The rows directly in the section, and directly in the step with the key `key`.
  @section "#prepare-machine > ol > li > details > summary .q-prep-name"
  defp rows(key), do: "#prepare-machine-#{key} > .q-xb > ol > li > details > summary .q-prep-name"

  test "the labels of a commit and a merge, in the general words and in a software workspace" do
    commit = step(4, "commit", @push, 601)
    merge = step(5, "merge", "Merge main into work/3", 602)

    Gettext.with_locale(ApiaryWeb.Gettext, "en", fn ->
      assert Preparation.row_name(commit) == "Record the changes"
      assert Preparation.row_name(merge) == "Update from the base"
    end)

    Gettext.with_locale(ApiaryWeb.Gettext, "en@software", fn ->
      assert Preparation.row_name(commit) == "Commit the changes"
      assert Preparation.row_name(merge) == "Merge the base"
    end)

    # qory names a commit as its push and a merge by its branches: the row shows neither.
    assert Preparation.step_detail(commit) == nil
    assert Preparation.step_detail(merge) == nil
  end

  test "both catalogues name the rows of the host's steps" do
    html = Gettext.with_locale(ApiaryWeb.Gettext, "en", fn -> section(preparation()) end)

    assert names(html, rows("update")) == ["Update from the base"]
    assert names(html, rows("run-end")) == ["Record the changes", "Update from the base", @push]

    html = Gettext.with_locale(ApiaryWeb.Gettext, "en@software", fn -> section(preparation()) end)

    assert names(html, rows("update")) == ["Merge the base"]
    assert names(html, rows("run-end")) == ["Commit the changes", "Merge the base", @push]
  end

  test "once the run has ended, each session ends with its host's steps, the last session's in Before the run ends" do
    html = section(preparation())

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Start session 1",
             "Start session 2",
             "Before the run ends",
             "Stop the run"
           ]

    # qory's merge before the first session is in no Prepare machine.
    assert names(html, rows("prepare")) == ["Clone the repository"]

    assert names(html, rows("session")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base",
             @push
           ]

    assert names(html, rows("session-2")) == ["Prepare the session", "Run the agent"]

    for key <- ["update", "run-end"] do
      [group] = html |> LazyHTML.query("#prepare-machine-#{key}") |> Enum.to_list()
      assert LazyHTML.attribute(group, "data-state") == ["succeeded"]
      assert LazyHTML.attribute(group, "open") == [""]
    end

    # Save the outputs has no push: the session saved no version, so it has no row.
    assert html |> LazyHTML.query("#prepare-machine-session-outputs") |> Enum.empty?()
  end

  test "while the run is alive, the last session's host's steps stay in that session" do
    html = section(preparation(), alive: true)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Start session 1",
             "Start session 2"
           ]

    assert names(html, rows("session-2")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base",
             @push
           ]
  end

  test "a run marked lost while a merge after its last session ran keeps that session's host's steps, the merge cancelled" do
    merge =
      step(9, "merge", "Merge main into work/3", 902, %{
        state: "running",
        exit_code: nil,
        exited_at: nil,
        exited_sequence: nil,
        duration_ms: nil
      })

    preparation =
      preparation(%{after_session: Enum.take(preparation().after_session, 5) ++ [merge]})

    html = section(preparation, lost: true)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Start session 1",
             "Start session 2"
           ]

    assert names(html, rows("session-2")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base"
           ]

    assert html |> LazyHTML.query("#prepare-machine-step-9") |> LazyHTML.attribute("data-state") ==
             ["cancelled"]

    refute "running" in states(html)
    refute LazyHTML.text(html) =~ "Running"
  end

  test "a run marked lost with no step running keeps the last session's host's steps in that session" do
    html = section(preparation(), lost: true)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Start session 1",
             "Start session 2"
           ]

    assert names(html, rows("session-2")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base",
             @push
           ]

    assert html
           |> LazyHTML.query("#prepare-machine-session-2")
           |> LazyHTML.attribute("data-state") ==
             ["succeeded"]

    refute "running" in states(html)
  end

  test "a merge that stopped on a conflict is green, its output names the files" do
    conflict =
      step(9, "merge", "Merge main into work/3", 902, %{
        output:
          lines([
            "Auto-merging lib/shop/orders.ex",
            "CONFLICT (content): Merge conflict in lib/shop/orders.ex",
            "Automatic merge failed; fix conflicts and then commit the result."
          ])
      })

    preparation = preparation()

    preparation = %{
      preparation
      | after_session: List.replace_at(preparation.after_session, 5, conflict)
    }

    html = section(preparation)

    [row] = html |> LazyHTML.query("#prepare-machine-step-9") |> Enum.to_list()
    assert LazyHTML.attribute(row, "data-state") == ["succeeded"]

    assert row |> LazyHTML.text() =~ "CONFLICT (content): Merge conflict in lib/shop/orders.ex"

    assert html |> LazyHTML.query("#prepare-machine-run-end") |> LazyHTML.attribute("data-state") ==
             ["succeeded"]
  end

  test "a failed commit after the last session fails Before the run ends, with its line" do
    commit = step(8, "commit", @push, 901, %{state: "failed", exit_code: 1})

    preparation =
      preparation(%{
        after_session: Enum.take(preparation().after_session, 4) ++ [commit]
      })

    html = section(preparation)

    assert names(html, rows("run-end")) == ["Commit the changes"]

    assert html |> LazyHTML.query("#prepare-machine-run-end") |> LazyHTML.attribute("data-state") ==
             ["failed"]

    # A new row once it failed, open, with its line under it.
    [row] = html |> LazyHTML.query("#prepare-machine-step-8-failed") |> Enum.to_list()
    assert LazyHTML.attribute(row, "open") == [""]

    assert html |> LazyHTML.query("#prepare-machine-step-8-failed-cause") |> LazyHTML.text() ==
             "Commit the changes failed with exit code 1."

    # The header's line, and no failed preparation.
    assert Preparation.push_line(preparation) == "Commit the changes failed with exit code 1."
    assert Preparation.push_failed?(preparation)
  end

  test "a failed merge after a session has its line under its output" do
    merge = step(5, "merge", "Merge main into work/3", 602, %{state: "failed", exit_code: 1})

    preparation =
      preparation(%{after_session: Enum.take(preparation().after_session, 2) ++ [merge]})

    html = section(preparation)

    assert html
           |> LazyHTML.query("#prepare-machine-session #prepare-machine-step-5-failed")
           |> Enum.count() == 1

    assert html |> LazyHTML.query("#prepare-machine-step-5-failed-cause") |> LazyHTML.text() ==
             "Merge the base failed with exit code 1."
  end

  test "a session that has not started with a step keeps the last session's host's steps in it" do
    # Session 3's join failed: it never started, so the host's steps after session 2 stay
    # in session 2, and no Before the run ends follows.
    join = step(11, "join", "Join session 3", 999, %{state: "failed", exit_code: 1})
    preparation = preparation()
    preparation = %{preparation | steps: preparation.steps ++ [join]}

    html = section(preparation)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Start session 1",
             "Start session 2",
             "Start session 3",
             "Stop the run"
           ]

    assert names(html, rows("session-2")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base",
             @push
           ]
  end

  test "a run with no session has its merge and the merge's push in Bring the work item up to date" do
    preparation =
      preparation(%{
        steps: [step(1, "fetch", "Fetch git.example.com/acme/shop", 41)],
        after_session: [
          step(2, "merge", "Merge main into work/3", 50),
          step(3, "push", @push, 51)
        ],
        session_started_at: nil,
        session_end: nil,
        sessions: []
      })

    html = section(preparation)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Bring the work item up to date",
             "Stop the run"
           ]

    assert names(html, rows("update")) == ["Merge the base", @push]
  end

  # A run with one agent session, from 100 s to 600 s, that saved a version, with the tests
  # and `changes` to their step between the merge and the push.
  defp checked(changes \\ %{}) do
    preparation(%{
      steps: [
        step(1, "fetch", "Fetch git.example.com/acme/shop", 41),
        step(2, "join", "Join session 1", 99),
        step(5, "after", "After", 603, changes)
      ],
      after_session: [
        step(3, "commit", @push, 601),
        step(4, "merge", "Merge main into work/3", 602),
        step(6, "push", @push, 604)
      ],
      outputs: [%{type: "proposal", number: 1, at: at(500)}],
      sessions: [session(1, 100, 600)]
    })
  end

  defp state(html, key),
    do: html |> LazyHTML.query("#prepare-machine-#{key}") |> LazyHTML.attribute("data-state")

  test "the tests between the merge and the push stand between them, not in Save the outputs" do
    html = section(checked())

    assert names(html, rows("session")) == [
             "Prepare the session",
             "Run the agent",
             "Save the outputs"
           ]

    assert names(html, rows("session-outputs")) == []

    assert names(html, rows("run-end")) == [
             "Commit the changes",
             "Merge the base",
             "Run the checks",
             @push
           ]
  end

  test "red tests fail Before the run ends alone, and their row opens" do
    preparation = checked(%{state: "failed", exit_code: 1})
    html = section(preparation)

    assert names(html, rows("run-end")) == [
             "Commit the changes",
             "Merge the base",
             "Run the checks",
             @push
           ]

    assert state(html, "run-end") == ["failed"]
    assert state(html, "session") == ["succeeded"]
    assert state(html, "session-outputs") == ["succeeded"]

    [row] = html |> LazyHTML.query("#prepare-machine-step-5-failed") |> Enum.to_list()
    assert LazyHTML.attribute(row, "open") == [""]
    assert html |> LazyHTML.query("#prepare-machine-step-5-failed-cause") |> Enum.empty?()
    assert PreparationComponents.failed_outputs(preparation) == [5]
  end

  test "a run marked lost while its tests ran has them cancelled" do
    running = %{
      state: "running",
      exit_code: nil,
      exited_at: nil,
      exited_sequence: nil,
      duration_ms: nil
    }

    preparation = checked(running)
    preparation = %{preparation | after_session: Enum.take(preparation.after_session, 2)}
    html = section(preparation, lost: true)

    assert state(html, "session > .q-xb > ol > li > #prepare-machine-step-5") == ["cancelled"]
    refute "running" in states(html)
  end

  test "the tests after each of two sessions stand with that session's host's steps" do
    preparation = preparation()

    tests = [step(11, "after", "After", 602.5), step(12, "after", "After", 902.5)]
    html = section(%{preparation | steps: preparation.steps ++ tests})

    assert names(html, rows("session")) == [
             "Prepare the session",
             "Run the agent",
             "Commit the changes",
             "Merge the base",
             "Run the checks",
             @push
           ]

    assert names(html, rows("session-2")) == ["Prepare the session", "Run the agent"]

    assert names(html, rows("run-end")) == [
             "Commit the changes",
             "Merge the base",
             "Run the checks",
             @push
           ]
  end

  test "the tests before the first session stand after the merge, not under Prepare machine" do
    preparation = preparation()
    tests = step(11, "after", "After", 51)
    push = step(12, "push", @push, 52)

    html =
      section(%{
        preparation
        | steps: preparation.steps ++ [tests],
          after_session: [push | preparation.after_session]
      })

    assert names(html, rows("prepare")) == ["Clone the repository"]
    assert names(html, rows("update")) == ["Merge the base", "Run the checks", @push]
  end

  test "red tests before the first session fail Bring the work item up to date, not Prepare machine" do
    tests = step(3, "after", "After", 51, %{state: "failed", exit_code: 1})

    preparation =
      preparation(%{
        steps: [step(1, "fetch", "Fetch git.example.com/acme/shop", 41), tests],
        after_session: [step(2, "merge", "Merge main into work/3", 50)],
        session_started_at: nil,
        session_end: nil,
        sessions: []
      })

    html = section(preparation)

    assert names(html, rows("prepare")) == ["Clone the repository"]
    assert names(html, rows("update")) == ["Merge the base", "Run the checks"]
    assert state(html, "prepare") == ["succeeded"]
    assert state(html, "update") == ["failed"]
    assert PreparationComponents.failed_outputs(preparation) == [3]
  end

  test "a hook at a session's end stands before the push, one at its start under Prepare machine" do
    preparation = checked()

    hooks = [
      step(7, "host", "Hook licences at start", 60),
      step(8, "host", "Hook licences at end", 603.7, %{state: "failed", exit_code: 1})
    ]

    preparation = %{preparation | steps: preparation.steps ++ hooks}
    html = section(preparation)

    assert names(html, rows("prepare")) == ["Clone the repository", "Hook licences at start"]
    assert names(html, rows("session-prepare")) == ["Start the agent"]

    assert names(html, rows("run-end")) == [
             "Commit the changes",
             "Merge the base",
             "Run the checks",
             "Hook licences at end",
             @push
           ]

    # A failed hook keeps its row, so the page need not send the row's events again.
    assert state(html, "step-8") == ["failed"]
    assert PreparationComponents.failed_outputs(preparation) == []
  end

  test "a run with neither kind keeps its tests in Save the outputs and its hook in the session" do
    preparation =
      preparation(%{
        steps: [
          step(1, "fetch", "Fetch git.example.com/acme/shop", 41),
          step(2, "join", "Join session 1", 99),
          step(3, "after", "After", 599),
          step(4, "host", "Hook licences at end", 601)
        ],
        after_session: [step(5, "push", @push, 602)],
        sessions: [session(1, 100, 600)]
      })

    html = section(preparation)

    assert names(html, rows("session-prepare")) == ["Start the agent", "Hook licences at end"]
    assert names(html, rows("session-outputs")) == ["Run the checks", @push]
    assert html |> LazyHTML.query("#prepare-machine-run-end") |> Enum.empty?()
  end

  test "a failed push after a session has no line, as in Save the outputs" do
    push = step(10, "push", @push, 903, %{state: "failed", exit_code: 1})
    preparation = preparation()

    preparation = %{
      preparation
      | after_session: List.replace_at(preparation.after_session, 6, push)
    }

    html = section(preparation)

    assert html
           |> LazyHTML.query("#prepare-machine-run-end #prepare-machine-step-10-failed")
           |> Enum.count() == 1

    assert html |> LazyHTML.query("#prepare-machine-step-10-failed-cause") |> Enum.empty?()
  end

  test "a run with neither kind keeps its push in Save the outputs" do
    preparation =
      preparation(%{
        after_session: [step(10, "push", @push, 903)],
        outputs: [],
        steps: [step(1, "fetch", "Fetch git.example.com/acme/shop", 41)],
        sessions: [session(1, 100, 900)]
      })

    html = section(preparation)

    assert names(html, @section) == [
             "Request machine",
             "Start machine",
             "Prepare machine",
             "Start session 1",
             "Stop the run"
           ]

    assert names(html, rows("session-outputs")) == [@push]
    assert html |> LazyHTML.query("#prepare-machine-step-10-cause") |> Enum.empty?()
  end

  test "a lost run with neither kind keeps a push with no exit running, as on main" do
    push =
      step(10, "push", @push, 903, %{
        state: "running",
        exit_code: nil,
        exited_at: nil,
        exited_sequence: nil,
        duration_ms: nil
      })

    preparation =
      preparation(%{
        after_session: [push],
        outputs: [],
        steps: [step(1, "fetch", "Fetch git.example.com/acme/shop", 41)],
        sessions: [session(1, 100, 900)]
      })

    html = section(preparation, lost: true)

    assert names(html, rows("session-outputs")) == [@push]

    assert html |> LazyHTML.query("#prepare-machine-step-10") |> LazyHTML.attribute("data-state") ==
             ["running"]
  end
end
