defmodule ApiaryWeb.WorkItemLive.VerifyTabTest do
  # The tab of a stage with a `verification` output (`ApiaryWeb.WorkItemLive.VerifyTab`):
  # each acceptance criterion with its state, observed line and proof, the member who
  # accepted the stage's escalation, and one Scenarios frame with each
  # scenario's film or pictures in scenario order, of the verified commit, without a
  # withdrawn name; and what to look at, on the gate card.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Findings, Processes, Repo, Stages, WorkItems}
  alias Apiary.Artifacts.Verification
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Target
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.ArtifactComponents
  alias ApiaryWeb.WorkItemLive.VerifyTab
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @verify "st_m1mqbeywdg"

  @commit String.duplicate("c", 40)
  @older String.duplicate("d", 40)

  @mp4 <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>

  @ac1 "After a reload, the total still includes the voucher."
  @ac2 "On a phone, the voucher line fits the payment step."
  @ac3 "An expired voucher leaves the total unchanged."

  @criteria %{
    "summary" => "The checkout takes a voucher.",
    "criteria" => [
      %{"id" => "ac-1", "text" => @ac1, "check" => "Demo: Reload the payment step"},
      %{"id" => "ac-2", "text" => @ac2, "check" => "Demo: Pay on a phone"},
      %{"id" => "ac-3", "text" => @ac3, "check" => "Tests"}
    ]
  }

  @verification %{
    "target_version" => @commit,
    "criteria_version" => 1,
    "matrix" => [
      %{
        "criterion" => "ac-1",
        "state" => "met",
        "evidence" => "Film: demo-video scenario-1 v1, step 2 passed."
      },
      %{
        "criterion" => "ac-3",
        "state" => "not_met",
        "evidence" => "Locked check `tests/voucher.test.ts` failed: 2 of 3 tests passed."
      }
    ],
    "failed_scenarios" => [],
    "model_families" => ["claude", "deepseek"]
  }

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope} do
    for {name, view} <- [
          {"demo-evidence", "file"},
          {"demo-script", "file"}
        ] do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{"name" => name, "base_view" => view})
    end

    save_process!(scope, ~w(verification demo-video screenshot demo-evidence walkthrough))
    :ok
  end

  # The process Explore, Shape, then Verify, whose outputs are `outputs`, none required.
  defp save_process!(scope, outputs) do
    [explore | _rest] = Processes.default_document("software")["stages"]
    gate = %{"kind" => "person", "approvers" => "members"}

    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "stages" => [
          explore,
          %{"id" => @shape, "name" => "Shape", "sequence" => [], "outputs" => [], "gate" => gate},
          %{
            "id" => @verify,
            "name" => "Verify",
            "sequence" => [%{"workflow" => "verify-a-ticket"}],
            "outputs" => Enum.map(outputs, &%{"type" => &1, "required" => false}),
            "gate" => gate
          }
        ]
      })

    version
  end

  # A work item at Verify's gate, whose run of Verify pushed what `push` pushes, with the
  # run of the queue and the work item, then passed: at the gate, or, with the state
  # `:waiting_answers`, with the questions that the run asked still open.
  defp at_verify_gate!(scope, push, state \\ :at_gate) do
    {:ok, work_item} = WorkItems.take_in(scope, backlog_ticket_fixture(scope).public_id)

    work_item =
      Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)) |> end_run!(understood_result())

    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

    work_item =
      work_item
      |> then(&Apiary.Stages.at_row(Repo.get!(WorkItem, &1.id)))
      |> end_run!(fn run, _registered ->
        push.(run, Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)))

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => "passed"},
            stage_id: run.stage_id
          )
      end)

    assert %WorkItem{stage_id: @verify, stage_state: ^state} = work_item
    work_item
  end

  defp push!(run, work_item, type, name, files) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        work_item,
        type,
        for(
          {filename, binary} <- files,
          do: %{filename: filename, content_type: "application/octet-stream", binary: binary}
        ),
        name: name,
        stage_id: run.stage_id
      )

    version
  end

  defp steps(titles),
    do:
      for(
        {title, i} <- Enum.with_index(titles, 1),
        do: %{"step" => i, "title" => title, "expected" => "Result #{i} of #{title}."}
      )

  # A scenario's film or pictures, and its demo evidence of `commit`.
  defp scenario!(run, work_item, n, kind, commit \\ @commit) do
    name = "scenario-#{n}"
    titles = ["Open #{name}", "Reload #{name}"]

    {type, files} =
      case kind do
        :film ->
          {"demo-video",
           [
             {"#{name}.mp4", @mp4},
             {"#{name}.vtt", "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nOpen\n"}
           ]}

        :pictures ->
          {"screenshot", [{"#{name}-step-2.png", @png}, {"#{name}-step-1.png", @png}]}
      end

    media = push!(run, work_item, type, name, files)

    evidence = %{
      "scenario" => name,
      "title" => "Title of #{name}",
      "commit" => commit,
      "planned" => if(kind == :film, do: "film", else: "pictures"),
      "evidence" => if(kind == :film, do: "film", else: "pictures"),
      "verdict" => "passed",
      "script" => %{"type" => "demo-script", "name" => name, "version" => 1},
      "media" => %{"type" => type, "name" => name, "version" => media.number},
      "steps" => steps(titles)
    }

    push!(run, work_item, "demo-evidence", name, [{"#{name}.json", Jason.encode!(evidence)}])
    media
  end

  # The run's acceptance criteria `@criteria`, then its verification `document`.
  defp verification!(run, work_item, document \\ @verification) do
    push!(run, work_item, "acceptance-criteria", "main", [
      {"acceptance-criteria.json", Jason.encode!(@criteria)}
    ])

    push!(run, work_item, "verification", "main", [
      {"verification.json", Jason.encode!(document)}
    ])
  end

  # A run of the queue at Verify for `work_item`, of the take in `take_in`, after its
  # newest run.
  defp verify_run!(work_item, take_in) do
    newest = newest_run(work_item)

    %DispatchRun{organisation_id: work_item.organisation_id, workspace_id: work_item.workspace_id}
    |> DispatchRun.queue_changeset(%{
      work_item_id: work_item.id,
      step: newest.step,
      take_in: take_in,
      attempt: newest.attempt + 1,
      of: max(newest.of, newest.attempt + 1),
      queued_at: DateTime.utc_now()
    })
    |> Ecto.Changeset.put_change(:stage_id, @verify)
    |> Repo.insert!()
  end

  # The run, cancelled by a member.
  defp cancel!(scope, run) do
    Apiary.RunEventsFixtures.run_fixture(scope, %{
      dispatch_run_id: run.id,
      cancel_requested_at: DateTime.utc_now()
    })
  end

  defp walkthrough!(run, work_item) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        work_item,
        "walkthrough",
        [
          %{
            filename: "walkthrough.md",
            content_type: "text/markdown",
            binary: "Words of the walkthrough."
          }
        ],
        stage_id: run.stage_id
      )

    version
  end

  # A verification of `@commit` whose matrix is `rows`, each `{criterion, state,
  # evidence}`, with nothing not verified.
  defp matrix(rows) do
    %{
      "target_version" => @commit,
      "criteria_version" => 1,
      "matrix" =>
        for(
          {criterion, state, evidence} <- rows,
          do: %{"criterion" => criterion, "state" => state, "evidence" => evidence}
        ),
      "failed_scenarios" => [],
      "model_families" => ["claude"]
    }
  end

  defp ids(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> hd()))
  end

  defp tab(conn, scope, work_item) do
    {:ok, view, _html} =
      live(
        conn,
        ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/stages/#{@verify}"
      )

    view
  end

  # The tab of Explore, the stage of the proposal.
  defp item_page(conn, scope, work_item) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/explore")

    view
  end

  defp texts(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  describe "the verification" do
    test "each criterion with its text, state and observed line",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)
      view = tab(conn, scope, work_item)
      parts = "#work-item-tab-output-verification-parts"

      assert has_element?(view, "#work-item-tab-output-verification-h", "Verification")

      # The header has the version alone.
      assert texts(view, "#work-item-tab-output-verification-s .q-xp-cap") == ["Version 1"]
      refute render(view) =~ "deepseek"

      # One item per row of the matrix: the criterion's id in upper case and its text from
      # the newest acceptance criteria, its state, then its observed line.
      assert ids(view, "#{parts}-matrix > li") == [
               "#{String.trim_leading(parts, "#")}-matrix-0",
               "#{String.trim_leading(parts, "#")}-matrix-1"
             ]

      assert texts(view, "#{parts}-matrix li [id$=-criterion]") == [
               "AC-1 #{@ac1}",
               "AC-3 #{@ac3}"
             ]

      assert texts(view, "#{parts}-matrix li [id$=-criterion] > span.font-medium") == [
               "AC-1",
               "AC-3"
             ]

      assert texts(view, "#{parts}-matrix .badge") == ["Met", "Not met"]
      assert has_element?(view, "#{parts}-matrix-0 .badge.bg-success-soft", "Met")
      assert has_element?(view, "#{parts}-matrix-1 .badge.bg-error-soft", "Not met")

      assert texts(view, "#{parts}-matrix li [id$=-observed]") == [
               "Film: demo-video scenario-1 v1, step 2 passed.",
               "Locked check `tests/voucher.test.ts` failed: 2 of 3 tests passed."
             ]

      # A row with no proof has no proof line.
      refute has_element?(view, "#{parts}-matrix [id$=-proof]")

      # The page has no Not verified list.
      refute has_element?(view, "#{parts}-not-verified")
      refute render(view) =~ "Not verified"

      # The verified version of the target is not shown.
      refute render(view) =~ @commit
      refute has_element?(view, "#work-item-tab-unfixed")

      refute has_element?(view, "#work-item-tab-output-verification", "1 file")
      refute has_element?(view, "#work-item-tab-output-verification", "verification v1")
      refute has_element?(view, "#{parts}-accepted")
    end

    test "after a member accepted the escalation: who, above the matrix; the state stays",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)

      Repo.insert!(%Escalation{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        stage_id: @verify,
        process_version_id: Processes.version_for(work_item).id,
        round: 1,
        cause: :run_stopped,
        resolution: :accept,
        resolved_by_id: scope.user.id,
        resolved_at: DateTime.add(DateTime.utc_now(), 1, :second),
        inserted_at: DateTime.utc_now()
      })

      view = tab(conn, scope, work_item)
      name = ApiaryWeb.People.short(scope.user.email)

      assert texts(view, "#work-item-tab-output-verification-parts > *") |> hd() ==
               "Accepted as it is by #{name}"

      assert has_element?(
               view,
               "#work-item-tab-output-verification-parts-matrix-1 .badge",
               "Not met"
             )

      refute has_element?(view, "#work-item-stage-gate", "Accepted as it is")
    end

    test "an escalation accepted before the verification shows no member",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)

      Repo.insert!(%Escalation{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        stage_id: @verify,
        process_version_id: Processes.version_for(work_item).id,
        round: 1,
        cause: :run_stopped,
        resolution: :accept,
        resolved_by_id: scope.user.id,
        resolved_at: DateTime.add(DateTime.utc_now(), -3600, :second),
        inserted_at: DateTime.add(DateTime.utc_now(), -3700, :second)
      })

      view = tab(conn, scope, work_item)
      assert has_element?(view, "#work-item-tab-output-verification-parts-matrix")
      refute has_element?(view, "#work-item-tab-output-verification-parts-accepted")
    end

    test "a criterion with no row in the newest acceptance criteria shows its id alone",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(
          scope,
          &verification!(&1, &2, matrix([{"ac-9", "met", "The test passed."}]))
        )

      view = tab(conn, scope, work_item)

      parts = "#work-item-tab-output-verification-parts"
      assert texts(view, "#{parts}-matrix-0-criterion") == ["AC-9"]
      assert texts(view, "#{parts}-matrix-0-observed") == ["The test passed."]
    end
  end

  # A verification of `@commit` whose matrix is `rows`, each row as written, with
  # `sensitive_areas` the areas, absent for nil.
  defp proved(rows, areas \\ nil) do
    %{
      "target_version" => @commit,
      "criteria_version" => 1,
      "matrix" => rows,
      "failed_scenarios" => [],
      "model_families" => ["claude"]
    }
    |> then(&if(areas, do: Map.put(&1, "sensitive_areas", areas), else: &1))
  end

  defp proof(type, file), do: %{"type" => type, "file" => file}
  defp proof_of(file), do: %{type: "evidence-pack", file: file}

  # The pull request type, which the harness record of the process version delivers, as
  # the Qory harness has it.
  defp delivered_pull_request!(scope) do
    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{
        "name" => "pull-request",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    delivered = %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => Apiary.QoryHarnessFixture.pull_request_schema()
    }

    {_n, _rows} =
      Repo.update_all(
        from(v in Processes.Version, where: v.workspace_id == ^scope.workspace.id),
        set: [template: %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}]
      )

    :ok
  end

  # The run's pull request, titled "Show math in the note", for the target
  # example-org/example-site.
  defp pull_request!(run, work_item) do
    commit = %{
      "collection" => "example-org/example-site",
      "address" => %{"system" => "git.example.com", "path" => String.duplicate("a1", 20)}
    }

    document = %{
      "target" => %{
        "collection" => "example-org/example-site",
        "address" => %{"system" => "git.example.com", "path" => "example-org/example-site"}
      },
      "title" => "Show math in the note",
      "text" => "The note says maths.",
      "commits" => [commit],
      "head" => commit,
      "base" => commit,
      "branch" => "qory/wi_example",
      "base_branch" => "main",
      "steps" => [%{"commit" => String.duplicate("a1", 20), "step" => "deliverable:d-1"}],
      "draft" => true
    }

    {:ok, version} =
      Artifacts.push(
        {:run, run},
        work_item,
        "pull-request",
        [
          %{
            filename: "pull-request.json",
            content_type: "application/json",
            binary: Jason.encode!(document)
          }
        ],
        name: Apiary.Artifacts.Delivery.name("example-org/example-site"),
        stage_id: run.stage_id
      )

    version
  end

  describe "the proof" do
    test "a film plays in place and a picture shows whole, each with Full screen; an observed line",
         %{conn: conn, scope: scope} do
      document =
        proved([
          %{
            "criterion" => "ac-1",
            "state" => "met",
            "proof" => [proof("demo-video", "scenario-1.mp4")]
          },
          %{
            "criterion" => "ac-2",
            "state" => "person",
            "proof" => [
              proof("screenshot", "scenario-2-step-1.png"),
              proof("screenshot", "scenario-2-step-2.png")
            ]
          },
          %{
            "criterion" => "ac-3",
            "state" => "met",
            "evidence" => "An expired voucher leaves the total at 40.",
            "proof" => [proof("screenshot", "scenario-9.png")]
          }
        ])

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          film = scenario!(run, work_item, 1, :film)
          pictures = scenario!(run, work_item, 2, :pictures)
          send(self(), {:media, film, pictures})
          verification!(run, work_item, document)
        end)

      assert_received {:media, film, pictures}
      view = tab(conn, scope, work_item)
      row = "#work-item-tab-output-verification-parts-matrix"
      path = &ArtifactComponents.file_path(scope, work_item.number, &1.public_id, &2)

      # AC-1: the film in the player's box, played in place, with Full screen under it.
      [mp4] = Enum.filter(film.files, &(&1.filename == "scenario-1.mp4"))
      assert mp4.content_type == "video/mp4"

      assert has_element?(
               view,
               ~s|#{row}-0-proof-0.q-player > video[controls] > source[src="#{path.(film, mp4)}"][type="video/mp4"]|
             )

      assert has_element?(
               view,
               ~s|#{row}-0-proof-0 [phx-hook="ArtifactPlayer"] #{row}-0-proof-0-full-screen[data-full-screen]|,
               "Full screen"
             )

      refute has_element?(view, "#{row}-0-observed")

      # AC-2: the person's to judge, with both pictures, each in the player's box at most
      # the frame's width, and Full screen under each.
      assert texts(view, "#{row}-1 .badge") == ["Yours to judge"]
      assert has_element?(view, "#{row}-1 .badge.bg-primary-soft")

      for {name, n} <- [{"scenario-2-step-1.png", 0}, {"scenario-2-step-2.png", 1}] do
        [file] = Enum.filter(pictures.files, &(&1.filename == name))

        assert has_element?(
                 view,
                 ~s|#{row}-1-proof-#{n}.q-player .q-player-stage > img.max-w-full[src="#{path.(pictures, file)}"][alt="Image: #{name}"]|
               )

        assert has_element?(view, "#{row}-1-proof-#{n} #{row}-1-proof-#{n}-full-screen")
      end

      refute has_element?(view, "#{row}-1 img.h-56")

      # AC-3: its observed line; a proof whose file no version has is left out.
      assert texts(view, "#{row}-2-observed") == ["An expired voucher leaves the total at 40."]
      refute has_element?(view, "#{row}-2-proof")
    end

    test "with_proof/4 takes the kind from the content type, not from the artifact type" do
      names = ["clip.webm", "page.webp", "notes.pdf", "chart.svg"]
      types = ["video/webm", "image/webp", "application/pdf", "image/svg+xml"]
      at = ~U[2026-12-01 10:00:00.000000Z]

      version = %{
        public_id: "av_example",
        withdrawn: false,
        cancelled: false,
        run: %{take_in: 1},
        run_id: "run-build",
        inserted_at: at,
        files:
          for({name, type} <- Enum.zip(names, types), do: %{filename: name, content_type: type})
      }

      verified = %{
        number: 1,
        withdrawn: false,
        cancelled: false,
        run: %{take_in: 1},
        run_id: "run-verify",
        inserted_at: DateTime.add(at, 60)
      }

      artifacts = [
        %{type: "evidence-pack", name: "main", versions: [version]},
        %{type: "verification", name: "main", versions: [verified]}
      ]

      rows = [%{criterion: "ac-1", proof: for(name <- names, do: proof_of(name))}]

      assert %{rows: [%{proof: proof}]} = Verification.with_proof(%{rows: rows}, artifacts, 1, 1)

      assert Enum.map(proof, &{&1.file.filename, &1.kind}) == [
               {"clip.webm", :film},
               {"page.webp", :picture},
               {"notes.pdf", :file},
               {"chart.svg", :file}
             ]

      # Only the versions of the take in count.
      assert %{rows: [%{proof: []}]} = Verification.with_proof(%{rows: rows}, artifacts, 2, 1)
    end

    test "a proof the verification's run stores after the verification shows",
         %{conn: conn, scope: scope} do
      document =
        proved([
          %{
            "criterion" => "ac-2",
            "state" => "met",
            "proof" => [proof("screenshot", "scenario-2-step-1.png")]
          }
        ])

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item, document)
          send(self(), {:pictures, scenario!(run, work_item, 2, :pictures)})
        end)

      assert_received {:pictures, pictures}
      [file] = Enum.filter(pictures.files, &(&1.filename == "scenario-2-step-1.png"))
      src = ArtifactComponents.file_path(scope, work_item.number, pictures.public_id, file)
      view = tab(conn, scope, work_item)

      assert has_element?(
               view,
               ~s|#work-item-tab-output-verification-parts-matrix-0-proof-0 img[src="#{src}"]|
             )
    end

    test "after a return, a newer picture leaves the verification's proof as verified",
         %{conn: conn, scope: scope} do
      document =
        proved([
          %{
            "criterion" => "ac-2",
            "state" => "met",
            "proof" => [proof("screenshot", "scenario-2-step-1.png")]
          }
        ])

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          send(self(), {:pictures, scenario!(run, work_item, 2, :pictures)})
          verification!(run, work_item, document)
        end)

      assert_received {:pictures, verified}

      # A later run, such as Build's after a return, pushes a newer picture of that name.
      run = verify_run!(work_item, work_item.take_in)

      newer =
        push!(run, work_item, "screenshot", "scenario-2", [{"scenario-2-step-1.png", @png <> "2"}])

      assert newer.number == 2

      view = tab(conn, scope, work_item)
      row = "#work-item-tab-output-verification-parts-matrix-0-proof-0"
      [file] = Enum.filter(verified.files, &(&1.filename == "scenario-2-step-1.png"))
      src = ArtifactComponents.file_path(scope, work_item.number, verified.public_id, file)

      assert has_element?(view, ~s|#{row} img[src="#{src}"]|)
      refute has_element?(view, ~s|#{row} img[src*="#{newer.public_id}"]|)
    end

    test "the pull request links once, on the gate card, and not under the criteria",
         %{conn: conn, scope: scope} do
      url = "https://git.example.com/example-org/example-site/pull/42"
      :ok = delivered_pull_request!(scope)

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          send(self(), {:pull_request, pull_request!(run, work_item)})
          verification!(run, work_item, @verification)
        end)

      assert_received {:pull_request, version}
      Apiary.DeliveryFixtures.delivered_fixture(scope, version, url)
      view = tab(conn, scope, work_item)

      assert has_element?(
               view,
               ~s(#work-item-stage-gate-line-0 a[href="#{url}"][target="_blank"]),
               "Show math in the note"
             )

      parts = "#work-item-tab-output-verification-parts"
      assert has_element?(view, "#{parts}-matrix")
      refute has_element?(view, ~s(#{parts} a[href="#{url}"]))
      refute has_element?(view, parts, "Show math in the note")
      refute has_element?(view, parts, "Pull request")
    end
  end

  describe "what to look at before an approval" do
    test "the gate card has one line of the area names as written, on every tab",
         %{conn: conn, scope: scope} do
      areas = [
        %{"area" => "dependencies", "files" => ["package.json", "pnpm-lock.yaml"]},
        %{"area" => "iOS app", "files" => ["ios/App/Info.plist"]}
      ]

      document =
        proved([%{"criterion" => "ac-1", "state" => "met", "evidence" => "Done."}], areas)

      work_item = at_verify_gate!(scope, &verification!(&1, &2, document))

      for view <- [tab(conn, scope, work_item), item_page(conn, scope, work_item)] do
        assert texts(view, "#work-item-stage-gate-look-at > li") ==
                 ["Sensitive areas: dependencies, iOS app"]

        refute render(view) =~ "package.json"
      end
    end

    test "the heading, the areas, then each point as plain text",
         %{conn: conn, scope: scope} do
      row = [%{"criterion" => "ac-1", "state" => "met", "evidence" => "Done."}]
      areas = [%{"area" => "sign-in", "files" => ["lib/auth.ex"]}]

      points = [
        "Read the text of the <b>refund</b> mail.",
        "Open [the page](https://shop.example.com/pay)."
      ]

      document = Map.put(proved(row, areas), "look_at", points)
      work_item = at_verify_gate!(scope, &verification!(&1, &2, document))

      view = tab(conn, scope, work_item)
      list = "#work-item-stage-gate-look-at"
      assert texts(view, "#{list}-h") == ["Look at this before you merge"]
      lines = ["Sensitive areas: sign-in" | points]
      assert texts(view, "#{list} > li") == lines
      refute has_element?(view, "#{list} a")
      refute has_element?(view, "#{list} b")
    end

    test "the heading of a workspace with no work on code says accept, not merge",
         %{conn: conn, scope: scope} do
      row = [%{"criterion" => "ac-1", "state" => "met", "evidence" => "Done."}]
      document = Map.put(proved(row), "look_at", ["Read the text of the mail."])
      work_item = at_verify_gate!(scope, &verification!(&1, &2, document))
      Apiary.OrganisationsFixtures.with_domain(scope, "example")

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-stage-gate-look-at-h") ==
               ["Look at this before you accept the work"]
    end

    test "no heading with no area and no point", %{conn: conn, scope: scope} do
      row = [%{"criterion" => "ac-1", "state" => "met", "evidence" => "Done."}]

      for areas <- [[], nil] do
        work_item = at_verify_gate!(scope, &verification!(&1, &2, proved(row, areas)))
        view = tab(conn, scope, work_item)
        assert has_element?(view, "#work-item-stage-gate")
        refute has_element?(view, "#work-item-stage-gate-look-at")
        refute render(view) =~ "Look at this"
      end
    end

    test "a huge change keeps one row per criterion and names the areas alone",
         %{conn: conn, scope: scope} do
      areas =
        for area <- ["dependencies", "secrets", "sign-in and permissions"],
            do: %{
              "area" => area,
              "files" => for(n <- 1..400, do: "#{String.replace(area, " ", "-")}/file-#{n}.txt")
            }

      rows =
        for n <- 1..12,
            do: %{"criterion" => "ac-#{n}", "state" => "met", "evidence" => "Row #{n} holds."}

      work_item = at_verify_gate!(scope, &verification!(&1, &2, proved(rows, areas)))
      view = tab(conn, scope, work_item)

      assert length(ids(view, "#work-item-tab-output-verification-parts-matrix > li")) == 12

      assert texts(view, "#work-item-stage-gate-look-at > li") ==
               ["Sensitive areas: dependencies, secrets, sign-in and permissions"]

      refute render(view) =~ "file-1.txt"
    end
  end

  @proposal_ac2 "AC-2 Demo: on a phone, the voucher line wraps to two lines in the payment step."

  # The question of verify-a-ticket about a criterion that cannot be met: its criterion, its
  # context as two paragraphs, Why and Checked, and the three options the agent writes, the
  # first with the criterion's new wording (`proposal`).
  @ac_question %{
    "question" => "AC-2 can't be met as written",
    "about" => %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-2"},
    "context" =>
      "**Why:** The payment step is 320 px wide on a phone.\n\n**Checked:** The pictures of scenario 2.",
    "options" => [
      %{
        "title" => "Change AC-2",
        "explanation" => "The criterion takes the wording below.",
        "proposal" => @proposal_ac2,
        "recommended" => true
      },
      %{"title" => "Make it met another way", "explanation" => "Write in the note how."},
      %{
        "title" => "Withdraw AC-2",
        "explanation" => "AC-2 stays in the criteria, marked withdrawn by you."
      }
    ]
  }

  # The run of Verify pushes a matrix with AC-1 Met and AC-2 Not met, and asks `questions`.
  defp ac_question_run(questions) do
    fn run, work_item ->
      verification!(
        run,
        work_item,
        matrix([
          {"ac-1", "met", "`tests/total.test.ts` passed."},
          {"ac-2", "not_met", "The voucher line needs 360 px."}
        ])
      )

      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      Apiary.WorkItemsFixtures.push_output!(
        run,
        registered,
        Apiary.WorkItemsFixtures.questions_result(questions)
      )
    end
  end

  defp waiting_at_verify!(scope, questions \\ [@ac_question]),
    do: at_verify_gate!(scope, ac_question_run(questions), :waiting_answers)

  defp questions_page(conn, scope, work_item) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/questions")

    view
  end

  defp answer_of(work_item, id) do
    {_version, document} =
      Apiary.Explore.Questions.newest(Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)))

    Enum.find(document["questions"], &(&1["id"] == id))["answer"]
  end

  defp send_answers(view, work_item, answers) do
    view
    |> element("#work-item-tab-questions-open-form")
    |> render_submit(%{"number" => "#{work_item.number}", "answers" => answers})
  end

  describe "a question about a criterion" do
    test "Change AC-2: with the proposal in a field it labels, on both tabs, and no quote",
         %{conn: conn, scope: scope} do
      work_item = waiting_at_verify!(scope)

      for {view, prefix} <- [
            {tab(conn, scope, work_item), "work-item-tab-questions"},
            {questions_page(conn, scope, work_item), "work-item-questions"}
          ] do
        question = "##{prefix}-question-1"
        field = "#{prefix}-open-answer-1-1"

        # The proposal is in the field, not in a quote: the one quote is the criterion's
        # text under the About line.
        assert texts(view, "#{question} blockquote") == [@ac2]
        assert has_element?(view, "#{question} strong", "Why:")
        assert has_element?(view, "#{question} strong", "Checked:")

        assert texts(view, "#{question} .q-xp-opt-t") == [
                 "Change AC-2:",
                 "Make it met another way",
                 "Withdraw AC-2",
                 "Give your own option"
               ]

        # The field is in the option's box, outside the radio's label, and labelled by the
        # option's words.
        assert has_element?(
                 view,
                 "##{field}-box ##{field}-wording[name='answers[q1][wording]'][aria-labelledby=#{field}-label]",
                 @proposal_ac2
               )

        assert has_element?(view, "label##{field}-label[for=#{field}]", "Change AC-2:")
        # The label is the words alone: its text keeps white space as written.
        assert view |> element("##{field}-label") |> render() =~ ~r/>Change AC-2:<\/label>\z/
        refute has_element?(view, "label textarea")
        assert has_element?(view, "##{field}-box", "Recommended by the agent")
        refute has_element?(view, "##{field}-wording[aria-invalid]")
      end
    end

    test "the label comes from the criterion, not from the option's title", %{
      conn: conn,
      scope: scope
    } do
      options = List.update_at(@ac_question["options"], 0, &Map.put(&1, "title", "Reword it"))
      work_item = waiting_at_verify!(scope, [Map.put(@ac_question, "options", options)])
      view = tab(conn, scope, work_item)

      assert has_element?(view, "#work-item-tab-questions-open-answer-1-1-label", "Change AC-2:")
      refute render(view) =~ "Reword it"

      send_answers(view, work_item, %{"q1" => %{"option" => "1", "wording" => "AC-2 Tests: new."}})

      confirm_spend(view)

      assert %{"option" => "Reword it", "note" => "Change AC-2: AC-2 Tests: new."} =
               answer_of(work_item, "q1")
    end

    test "an answered question shows the chosen option's proposal as a quote in read mode", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)

      send_answers(view, work_item, %{"q1" => %{"option" => "1", "wording" => "AC-2 Tests: new."}})

      confirm_spend(view)

      # The next run runs: the page is in read mode, and the answered question is closed.
      # The quote is the run's wording; the member's wording is in the answer's note.
      view = questions_page(conn, scope, work_item)
      answer = "#work-item-questions-question-1-answer"

      assert texts(view, "#{answer} > span") == [
               "Change AC-2 Recommended by the agent",
               "Change AC-2: AC-2 Tests: new."
             ]

      assert texts(view, "#{answer}-proposal blockquote") == [@proposal_ac2]
      assert has_element?(view, "#{answer}-proposal.q-written")
      assert texts(view, "#work-item-questions-question-1 blockquote") == [@ac2, @proposal_ac2]
    end

    test "an option with no proposal has no field, whatever its title", %{
      conn: conn,
      scope: scope
    } do
      options =
        Enum.map(@ac_question["options"], &Map.delete(&1, "proposal"))
        |> List.update_at(0, &Map.put(&1, "explanation", @proposal_ac2))

      work_item = waiting_at_verify!(scope, [Map.put(@ac_question, "options", options)])
      view = tab(conn, scope, work_item)
      question = "#work-item-tab-questions-question-1"

      refute has_element?(view, "#{question} textarea[name='answers[q1][wording]']")

      assert texts(view, "#{question} .q-xp-opt-t") == [
               "Change AC-2",
               "Make it met another way",
               "Withdraw AC-2",
               "Give your own option"
             ]

      assert has_element?(view, "#{question} .q-xp-opt-e", @proposal_ac2)
    end

    test "a question about the work item has no quote and no field", %{
      conn: conn,
      scope: scope
    } do
      options = Enum.map(@ac_question["options"], &Map.delete(&1, "proposal"))

      question =
        @ac_question
        |> Map.put("about", %{"work_item" => true})
        |> Map.put("options", options)

      work_item = waiting_at_verify!(scope, [question])
      view = tab(conn, scope, work_item)

      refute has_element?(view, "#work-item-tab-questions-question-1 blockquote")
      refute has_element?(view, "#work-item-tab-questions-question-1 textarea[name$='[wording]']")
      assert has_element?(view, "#work-item-tab-questions-question-1 .q-xp-opt-t", "Change AC-2")
    end

    test "the member edits the wording of Change AC-2: the answer stores the edited wording", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      edited = "AC-2 Demo: on a phone, the voucher line shows as an icon in the payment step."

      send_answers(view, work_item, %{
        "q1" => %{"option" => "1", "wording" => edited, "note" => "Ask design."}
      })

      confirm_spend(view)

      assert %{"option" => "Change AC-2", "note" => note} = answer_of(work_item, "q1")
      assert note == "Change AC-2: #{edited}\n\nAsk design."
    end

    @proposal_ac3 "AC-3 Demo: on a phone, the voucher line shows the code in full."

    # A question about the acceptance criteria with no item: its first option proposes the
    # wording of a new criterion.
    @add_question @ac_question
                  |> Map.put("about", %{"type" => "acceptance-criteria", "name" => "main"})
                  |> Map.put("options", [
                    %{
                      "title" => "Add AC-3",
                      "explanation" => "A new criterion with the wording below.",
                      "proposal" => @proposal_ac3
                    },
                    %{"title" => "Leave the criteria", "explanation" => "AC-2 covers it."}
                  ])

    test "the member edits the wording of a new criterion under Add: the answer stores it", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope, [@add_question])
      view = tab(conn, scope, work_item)
      field = "work-item-tab-questions-open-answer-1-1"

      assert has_element?(view, "label##{field}-label[for=#{field}]", "Add:")
      assert has_element?(view, "##{field}-box ##{field}-wording", @proposal_ac3)

      edited = "AC-3 Demo: on a phone, the voucher line shows the first 8 characters."

      send_answers(view, work_item, %{
        "q1" => %{"option" => "1", "wording" => edited, "note" => "Ask design."}
      })

      confirm_spend(view)

      assert %{"option" => "Add AC-3", "note" => note} = answer_of(work_item, "q1")
      assert note == "Add: #{edited}\n\nAsk design."
    end

    test "the agent's wording, its line breaks given as CR LF or CR, is the option alone", %{
      conn: conn,
      scope: scope
    } do
      proposal = "AC-2 Demo: on a phone,\nthe voucher line wraps."
      options = List.update_at(@ac_question["options"], 0, &Map.put(&1, "proposal", proposal))

      for given <- [
            " #{proposal}\n",
            "AC-2 Demo: on a phone,\r\nthe voucher line wraps.",
            "AC-2 Demo: on a phone,\rthe voucher line wraps."
          ] do
        work_item = waiting_at_verify!(scope, [Map.put(@ac_question, "options", options)])
        view = tab(conn, scope, work_item)

        send_answers(view, work_item, %{"q1" => %{"option" => "1", "wording" => given}})
        confirm_spend(view)

        assert %{"option" => "Change AC-2"} = answer = answer_of(work_item, "q1")
        refute Map.has_key?(answer, "note"), inspect(given)
      end
    end

    test "a wording that makes the note too long shows its limit on its field, and sends nothing",
         %{conn: conn, scope: scope} do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      note = String.duplicate("n", 100)
      field = "#work-item-tab-questions-open-answer-1-1-wording"

      send_answers(view, work_item, %{
        "q1" => %{"option" => "1", "wording" => String.duplicate("w", 1_990), "note" => note}
      })

      # 2,000 characters less "Change AC-2: " (13) and the blank line and note (102).
      assert has_element?(
               view,
               "#{field}-error",
               "Shorten the new wording to at most 1,885 characters, or shorten your note."
             )

      assert has_element?(
               view,
               "#{field}[aria-invalid=true][aria-describedby=#{String.trim_leading(field, "#")}-error]"
             )

      refute has_element?(view, "#work-item-tab-questions-open-answer-1-error")
      refute has_element?(view, "#spend-dialog")
      assert answer_of(work_item, "q1") == nil

      # Focus moves to the wording field, not the note's.
      focus = view |> element("#work-item-tab-questions-open-focus-1-1[hidden]") |> render()
      assert focus =~ "#work-item-tab-questions-open-answer-1-1-wording"
    end

    test "Change AC-2 with the field cleared shows its line on the field, and sends nothing", %{
      conn: conn,
      scope: scope
    } do
      for wording <- ["", "  \n "] do
        work_item = waiting_at_verify!(scope)
        view = tab(conn, scope, work_item)
        field = "work-item-tab-questions-open-answer-1-1-wording"

        send_answers(view, work_item, %{
          "q1" => %{"option" => "1", "wording" => wording, "note" => "Ask design."}
        })

        assert has_element?(
                 view,
                 "##{field}-error",
                 "Write the new wording of AC-2, or pick another option."
               )

        assert has_element?(view, "##{field}[aria-invalid=true][aria-describedby=#{field}-error]")
        refute has_element?(view, "#spend-dialog")
        assert answer_of(work_item, "q1") == nil

        # Focus moves to the wording field.
        focus = view |> element("#work-item-tab-questions-open-focus-1-1[hidden]") |> render()
        assert focus =~ "##{field}"
      end
    end

    test "Add: with the field cleared shows its line on the field, and sends nothing", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope, [@add_question])
      view = tab(conn, scope, work_item)
      field = "work-item-tab-questions-open-answer-1-1-wording"

      send_answers(view, work_item, %{"q1" => %{"option" => "1", "wording" => " \n "}})

      assert has_element?(
               view,
               "##{field}-error",
               "Write the wording to add, or pick another option."
             )

      assert has_element?(view, "##{field}[aria-invalid=true][aria-describedby=#{field}-error]")
      refute has_element?(view, "#spend-dialog")
      assert answer_of(work_item, "q1") == nil
    end

    test "a wording with an invisible character shows the error on its field", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)

      send_answers(view, work_item, %{"q1" => %{"option" => "1", "wording" => "AC-2​ new."}})

      assert has_element?(
               view,
               "#work-item-tab-questions-open-answer-1-1-wording-error",
               "Remove the control or invisible characters."
             )

      refute has_element?(view, "#spend-dialog")
    end

    test "an edit of the wording with no option picked picks Change AC-2", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      refute has_element?(view, "#work-item-tab-questions-open-answer-1-1[checked]")

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_change(%{
        "_target" => ["answers", "q1", "wording"],
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"wording" => "AC-2 Tests: new."}}
      })

      assert has_element?(view, "#work-item-tab-questions-open-answer-1-1[checked]")

      # An edit of the note picks nothing.
      other = waiting_at_verify!(scope)
      view = tab(conn, scope, other)

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_change(%{
        "_target" => ["answers", "q1", "note"],
        "number" => "#{other.number}",
        "answers" => %{"q1" => %{"note" => "A note."}}
      })

      refute has_element?(view, "#work-item-tab-questions-open-answer-1-1[checked]")
    end

    test "a wording sent before the page shows its pick is sent as Change AC-2", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      edited = String.duplicate("wording ", 80) <> "end."

      send_answers(view, work_item, %{"q1" => %{"wording" => edited, "note" => ""}})

      assert has_element?(view, "#spend-dialog")
      assert has_element?(view, "#work-item-tab-questions-open-answer-1-1[checked]")
      confirm_spend(view)

      assert {_version, %{"questions" => questions}} = Apiary.Explore.Questions.newest(work_item)
      assert %{"answer" => %{"note" => note}} = Enum.find(questions, &(&1["id"] == "q1"))
      assert note =~ edited
    end

    test "a wording left as the agent wrote it picks nothing", %{conn: conn, scope: scope} do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      field = "#work-item-tab-questions-open-answer-1-1-wording"
      proposed = view |> render() |> LazyHTML.from_document() |> LazyHTML.query(field)

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_change(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"wording" => LazyHTML.text(proposed), "note" => "A note."}}
      })

      refute has_element?(view, "#work-item-tab-questions-open-answer-1-1[checked]")
    end

    # Typing sends drafts: the browser sets a pause after a field's first change, and removes
    # it on blur. The page reads no process version for a draft, however many versions the
    # workspace has.
    test "each text field of the form waits for a pause, and a draft reads no process version",
         %{conn: conn, scope: scope} do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      form = "#work-item-tab-questions-open-form"

      assert has_element?(view, "#{form} textarea[name$='[note]']")
      assert has_element?(view, "#{form} textarea[name$='[wording]']")
      assert has_element?(view, "#{form} textarea[name='comment']")

      refute has_element?(view, "#{form} textarea:not([phx-blur*='phx-debounce'])")
      refute has_element?(view, "#{form} textarea[phx-debounce]")

      test = self()
      handler = make_ref()

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _times, %{source: source}, _config ->
          # Other tests' queries reach this handler too.
          if self() == view.pid, do: send(test, {handler, source})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      view
      |> element(form)
      |> render_change(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "A note."}},
        "comment" => "A comment."
      })

      assert has_element?(view, "#{form} textarea[name='comment']", "A comment.")
      refute_received {^handler, "process_versions"}
    end

    test "the edited wording is one draft with the Questions tab", %{conn: conn, scope: scope} do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)
      edited = "AC-2 Demo: the voucher line shows as an icon."

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_change(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"option" => "1", "wording" => edited}}
      })

      render_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/questions"
      )

      assert has_element?(view, "#work-item-questions-open-answer-1-1[checked]")
      assert has_element?(view, "#work-item-questions-open-answer-1-1-wording", edited)
    end

    test "the matrix row of a criterion with an open question links to it, under the outputs", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)
      view = tab(conn, scope, work_item)

      # Verify's outputs, then the frame Open questions, then the runs fold.
      html = render(view)
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
      assert at.("work-item-tab-output-verification") < at.("work-item-tab-questions-open")
      assert at.("work-item-tab-questions-open") < at.("work-item-record")

      matrix = "#work-item-tab-output-verification-parts-matrix"

      assert texts(view, "#{matrix}-1 .badge") == ["Not met"]
      assert texts(view, "#{matrix}-1-answer") == ["Answer question 1."]

      # The link leads to question 1 in the Open questions frame of Verify's tab, the tab
      # of the stage the questions wait at.
      path =
        ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/stages/#{@verify}"

      assert has_element?(
               view,
               ~s|#{matrix}-1-answer[href="#{path}#work-item-tab-questions-question-1"]|,
               "Answer question 1."
             )

      assert has_element?(view, "#work-item-tab-questions-question-1")

      # AC-1 has no open question: its row has no link.
      refute has_element?(view, "#{matrix}-0 a")
    end

    test "a question about AC-2 shows AC-2's text from the newest criteria as a quote", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_at_verify!(scope)

      for {view, prefix} <- [
            {tab(conn, scope, work_item), "work-item-tab-questions"},
            {questions_page(conn, scope, work_item), "work-item-questions"}
          ] do
        about = "##{prefix}-question-1-about"

        assert texts(view, about) == ["About acceptance criteria, AC-2"]

        # Verify made the criteria, and its tab shows its outputs other than the
        # verification as rows, with no table: the words link to the criteria's page.
        [criteria] = for a <- Artifacts.list(work_item), a.type == "acceptance-criteria", do: a
        [version] = criteria.versions

        path =
          ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/artifacts/#{version.public_id}"

        assert has_element?(view, ~s|#{about} a[href="#{path}"]|, "acceptance criteria")

        assert texts(view, "#{about}-quote blockquote") == [@ac2]
      end
    end
  end

  describe "the scenarios" do
    test "one frame, in scenario order, each film with its steps and each picture with its step",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 10, :film)
          scenario!(run, work_item, 2, :pictures)
          scenario!(run, work_item, 1, :film)
        end)

      view = tab(conn, scope, work_item)

      assert has_element?(view, "#work-item-tab-output-demo-video-h", "Scenarios")
      assert has_element?(view, "#work-item-tab-output-demo-video-s", "Version 1 · 3 scenarios")
      refute has_element?(view, "#work-item-tab-output-screenshot")

      assert texts(view, "#work-item-tab-scenarios h3") == [
               "Scenario 1: Title of scenario-1",
               "Scenario 2: Title of scenario-2",
               "Scenario 10: Title of scenario-10"
             ]

      film = "#work-item-tab-scenarios-scenario-1"
      assert has_element?(view, "#{film} video source[type=\"video/mp4\"]")

      assert has_element?(
               view,
               "#{film} video track[kind=\"captions\"][label=\"scenario-1.vtt\"]"
             )

      refute has_element?(view, "#{film} figcaption")

      # The captions start off: no track is the default one.
      refute has_element?(view, "#{film} video track[default]")
      refute has_element?(view, "#work-item-tab-scenarios video track[default]")

      assert texts(view, "#{film}-steps li") == [
               "Step 1: Open scenario-1 Expected: Result 1 of Open scenario-1.",
               "Step 2: Reload scenario-1 Expected: Result 2 of Reload scenario-1."
             ]

      pictures = "#work-item-tab-scenarios-scenario-2"

      assert texts(view, "#{pictures}-pictures figcaption") == [
               "Step 1: Open scenario-2 Expected: Result 1 of Open scenario-2.",
               "Step 2: Reload scenario-2 Expected: Result 2 of Reload scenario-2."
             ]

      assert [first, second] =
               view
               |> render()
               |> LazyHTML.from_document()
               |> LazyHTML.query("#{pictures}-pictures img")
               |> Enum.map(&(&1 |> LazyHTML.attribute("src") |> hd()))

      assert first =~ "scenario-2-step-1.png"
      assert second =~ "scenario-2-step-2.png"

      # No line says how the pictures were taken or stored.
      refute has_element?(view, "#work-item-tab-scenarios", "390 px")
      refute has_element?(view, "#work-item-tab-scenarios", "file")
      refute has_element?(view, "#work-item-tab-scenarios", "v1")

      # The demo evidence has one row per name, in name order.
      assert texts(view, "#work-item-tab-output-demo-evidence-row li > div") == [
               "demo evidence scenario-1 v1",
               "demo evidence scenario-2 v1",
               "demo evidence scenario-10 v1"
             ]
    end

    test "a Watch button under each film and under each set of pictures opens its page",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :pictures)
        end)

      view = tab(conn, scope, work_item)

      [film, pictures] =
        VerifyTab.queue(work_item, Artifacts.list(work_item), @verify, work_item.take_in)

      path = &ArtifactComponents.version_path(scope, work_item.number, &1.version.public_id)

      # A film: under the player; its link carries the time and speed.
      watch = "#work-item-tab-scenarios-scenario-1-watch"

      assert has_element?(view, ~s(figure video + div #{watch}[href="#{path.(film)}"]), "Watch")
      assert has_element?(view, "#{watch}[phx-hook=WatchHandoff]")
      assert has_element?(view, ~s(#{watch}[data-version="#{film.version.public_id}"]))
      assert has_element?(view, ~s(#{watch}[data-film="0"]))
      assert has_element?(view, "#{watch} .hero-play-micro")

      assert has_element?(
               view,
               ~s(#{watch}[title="Watch this scenario on its page, with the other scenarios beside it"])
             )

      # Pictures: under the row of pictures; no film to read.
      watch = "#work-item-tab-scenarios-scenario-2-watch"
      assert has_element?(view, ~s(#{watch}[href="#{path.(pictures)}"]), "Watch")
      refute has_element?(view, "#{watch}[phx-hook]")
      assert has_element?(view, "#work-item-tab-scenarios-scenario-2-pictures + div #{watch}")

      # The film has no Speed row on the tab.
      refute has_element?(view, "#work-item-tab-scenarios [phx-hook=VideoSpeed]")
    end

    test "only the scenarios of the verified commit", %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :film, @older)
        end)

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 1: Title of scenario-1"]
    end

    test "a withdrawn scenario is not on the tab and not in the approval",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :film)

          for type <- ["demo-video", "demo-evidence"] do
            {:ok, _withdrawal} =
              Artifacts.withdraw({:run, run}, work_item, type,
                name: "scenario-2",
                stage_id: run.stage_id
              )
          end
        end)

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 1: Title of scenario-1"]
      refute has_element?(view, "#work-item-stage-gate-output-demo-video--scenario-2--")
      assert has_element?(view, "#work-item-stage-gate-output-demo-video--scenario-1--")

      view |> form("#work-item-stage-gate-approve") |> render_submit()

      approvals =
        for %{type: "demo-video", name: name, versions: versions} <-
              Stages.artifact_index(work_item),
            into: %{},
            do: {name, Enum.flat_map(versions, & &1.approvals)}

      assert [_approval] = approvals["scenario-1"]
      assert approvals["scenario-2"] == []
    end

    test "a stage with no demo evidence: each film with its demo script's steps",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          push!(run, work_item, "demo-video", "scenario-3", [{"scenario-3.mp4", @mp4}])

          script = %{
            "scenario" => "scenario-3",
            "title" => "Title of scenario-3",
            "steps" => steps(["Open the cart"])
          }

          push!(run, work_item, "demo-script", "scenario-3", [
            {"scenario-3.json", Jason.encode!(script)}
          ])
        end)

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 3: Title of scenario-3"]

      assert texts(view, "#work-item-tab-scenarios-demo-video-scenario-3-steps li") == [
               "Step 1: Open the cart Expected: Result 1 of Open the cart."
             ]
    end

    test "the pictures of the locked checks are no scenario, and show in their criterion's row",
         %{conn: conn, scope: scope} do
      document =
        proved([
          %{
            "criterion" => "ac-1",
            "state" => "met",
            "proof" => [proof("screenshot", "logo.png")]
          }
        ])

      checks = &push!(&1, &2, "screenshot", "checks", [{"logo.png", @png}])

      # With no other film or picture, there is no Scenarios frame.
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          checks.(run, work_item)
          verification!(run, work_item, document)
        end)

      view = tab(conn, scope, work_item)
      picture = "#work-item-tab-output-verification-parts-matrix-0-proof-0 img"
      assert has_element?(view, ~s|#{picture}[alt="Image: logo.png"]|)
      refute has_element?(view, "#work-item-tab-scenarios")
      refute has_element?(view, "#work-item-tab-output-screenshot")
      refute has_element?(view, "#work-item-tab-output-demo-video")

      artifacts = Artifacts.list(work_item)
      assert VerifyTab.documents(artifacts, @verify, work_item.take_in) == []
      assert VerifyTab.queue(work_item, artifacts, @verify, work_item.take_in) == []

      # A second version of the checks' pictures is not the Scenarios frame's version, and a
      # film with the same name is a scenario.
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          checks.(run, work_item)
          checks.(run, work_item)
          push!(run, work_item, "demo-video", "checks", [{"checks.mp4", @mp4}])
          push!(run, work_item, "screenshot", "scenario-1", [{"step-1.png", @png}])

          for name <- ~w(checks scenario-1),
              do: push!(run, work_item, "demo-script", name, [{"#{name}.json", "{}"}])

          verification!(run, work_item, document)
        end)

      view = tab(conn, scope, work_item)
      artifacts = Artifacts.list(work_item)
      queue = VerifyTab.queue(work_item, artifacts, @verify, work_item.take_in)
      assert Enum.map(queue, & &1.key) == ["screenshot-scenario-1", "demo-video-checks"]
      assert length(VerifyTab.documents(artifacts, @verify, work_item.take_in)) == 2

      assert texts(view, "#work-item-tab-output-demo-video-s .q-xp-cap") == [
               "Version 1 · 2 scenarios"
             ]

      assert has_element?(view, ~s|#{picture}[alt="Image: logo.png"]|)
    end

    test "with no scenario of the verified commit, no Scenarios frame", %{
      conn: conn,
      scope: scope
    } do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film, @older)
        end)

      view = tab(conn, scope, work_item)

      assert has_element?(view, "#work-item-tab-output-verification")
      refute has_element?(view, "#work-item-tab-output-demo-video")
    end
  end

  describe "script_scenario/2" do
    test "a script with no title, and steps that are not a list: no title and no steps" do
      assert VerifyTab.script_scenario("scenario-2", %{"steps" => "Pick Cancel booking"}) == %{
               number: 2,
               title: nil,
               steps: [],
               artifact: %{name: "scenario-2"}
             }

      assert %{title: nil, steps: []} =
               VerifyTab.script_scenario("scenario-3", %{"title" => 3, "steps" => %{"a" => 1}})
    end

    test "only steps with a title count, and the number is the script's" do
      data = %{
        "scenario" => "scenario-4",
        "title" => "Cancel",
        "steps" => [%{"title" => "Pick Cancel booking", "expected" => 1}, %{"expected" => "No."}]
      }

      assert VerifyTab.script_scenario("other", data) == %{
               number: 4,
               title: "Cancel",
               steps: [%{title: "Pick Cancel booking", expected: nil}],
               artifact: %{name: "other"}
             }
    end
  end

  describe "queue/4" do
    test "is the scenarios the tab shows: in scenario order, of the verified commit",
         %{scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 10, :film)
          scenario!(run, work_item, 2, :pictures)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 3, :film, @older)
        end)

      queue = VerifyTab.queue(work_item, Artifacts.list(work_item), @verify, work_item.take_in)

      assert Enum.map(queue, &{&1.key, &1.kind, &1.number}) == [
               {"scenario-1", :film, 1},
               {"scenario-2", :pictures, 2},
               {"scenario-10", :film, 10}
             ]

      assert Enum.map(queue, & &1.version.artifact_id) ==
               Enum.map(queue, & &1.artifact.id)
    end

    test "queue/5 returns what it read, and a call with it uses it instead of reading again",
         %{scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      artifacts = Artifacts.list(work_item)

      {[%{key: "scenario-1", title: "Title of scenario-1"}], reads} =
        VerifyTab.queue(work_item, artifacts, @verify, work_item.take_in, %{})

      [evidence] =
        for %{type: "demo-evidence"} = artifact <- artifacts, do: hd(artifact.versions)

      [verification] =
        for %{type: "verification"} = artifact <- artifacts, do: hd(artifact.versions)

      assert reads |> Map.keys() |> Enum.sort() ==
               Enum.sort([{:json, evidence.public_id}, {:json, verification.public_id}])

      # A value in `reads` that the store does not hold is what the call shows, so it read
      # nothing for that version.
      kept = Map.update!(reads, {:json, evidence.public_id}, &Map.put(&1, "title", "Kept"))

      assert {[%{key: "scenario-1", title: "Kept"}], ^kept} =
               VerifyTab.queue(work_item, artifacts, @verify, work_item.take_in, kept)
    end

    test "is empty for another stage and for another take in", %{scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      artifacts = Artifacts.list(work_item)

      assert VerifyTab.queue(work_item, artifacts, @shape, work_item.take_in) == []
      assert VerifyTab.queue(work_item, artifacts, @verify, work_item.take_in + 1) == []
    end
  end

  describe "the findings left unfixed of the stages before" do
    @build "st_6ns22c4pav"

    @points ["The total skips the voucher", "The receipt shows no voucher line"]

    # The process: Explore, then Build with `sequence` and a gate none, then Verify, whose
    # outputs are `outputs`.
    defp build_then_verify!(scope, sequence, outputs) do
      [explore | _rest] = Processes.default_document("software")["stages"]

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{
          "schema" => "qory.process/v1",
          "stages" => [
            explore,
            %{
              "id" => @build,
              "name" => "Build",
              "sequence" => sequence,
              "outputs" => [],
              "gate" => %{"kind" => "none"}
            },
            %{
              "id" => @verify,
              "name" => "Verify",
              "sequence" => [%{"workflow" => "verify-a-ticket"}],
              "outputs" => outputs,
              "gate" => %{"kind" => "person", "approvers" => "members"}
            }
          ]
        })
    end

    # A taken in and confirmed work item at Build, whose run raises a finding of `severity`
    # for each of `points`, pushes `verdict` and ends.
    defp build_raised!(scope, severity, points, verdict) do
      taken_in = taken_in_fixture(scope)

      :ok =
        Target.insert_new(taken_in.organisation_id, taken_in.workspace_id, [
          WorkItem.target(taken_in)
        ])

      work_item =
        Apiary.Stages.at_row(Repo.get!(WorkItem, taken_in.id)) |> end_run!(understood_result())

      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      raised_in_build!(Repo.get!(WorkItem, work_item.id), severity, points, verdict)
    end

    # The work item's run of Build raises a finding of `severity` for each of `points`,
    # pushes `verdict` and ends.
    defp raised_in_build!(work_item, severity, points, verdict) do
      end_run!(work_item, fn run, registered ->
        at_row = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

        events =
          for {point, i} <- Enum.with_index(points, 1) do
            %{
              kind: "raise",
              by: "code-reviewer",
              ref: "r#{i}",
              target_id: Target.dispatched_id(run.workspace_id, run.id),
              stage_id: @build,
              source_kind: "reviewer",
              source_name: "code-reviewer",
              severity: severity,
              place: %{"quote" => "total = price - voucher"},
              point: point,
              problem: "The voucher is lost on a reload.",
              fix: "Read the voucher from the stored basket.",
              proof: "After a reload the total is 50.00, not 45.00."
            }
          end

        {:ok, _answer} =
          Findings.post(at_row, %{run_id: registered.id, dispatch_run_id: run.id}, %{
            bases: [],
            events: events
          })

        {:ok, _version} =
          Stages.Artifacts.push_json({:run, run}, at_row, "verdict", verdict, stage_id: @build)
      end)
    end

    # A work item whose Build reached its round limit with 2 open blocking findings, which
    # a member accepted as they are: Verify's run is queued, and has pushed nothing.
    defp accepted_at_build!(scope) do
      review = %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "review-changes"}]}}

      build_then_verify!(scope, [review], [
        %{"type" => "verification", "required" => false},
        %{"type" => "walkthrough", "required" => false}
      ])

      points = for text <- @points, do: %{"text" => text, "action" => "run_again"}

      work_item =
        build_raised!(scope, "blocking", @points, %{
          "verdict" => "changes-requested",
          "points" => points
        })

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    end

    # Verify's run ends with what `push` pushes, and passes.
    defp verify_passes!(work_item, push) do
      end_run!(work_item, fn run, _registered ->
        push.(run, Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)))

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => "passed"},
            stage_id: run.stage_id
          )
      end)
    end

    defp accepted_line(scope),
      do:
        ~r/\AAccepted as it is in Build by #{Regex.escape(ApiaryWeb.People.short(scope.user.email))}, .+\.\z/

    @accepted [
      "Blocking The total skips the voucher.",
      "Blocking The receipt shows no voucher line."
    ]

    test "while Verify's run has pushed nothing, they are a frame, open, with the accept's line",
         %{conn: conn, scope: scope} do
      work_item = accepted_at_build!(scope)
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      view = tab(conn, scope, work_item)
      frame = "#work-item-tab-unfixed"

      assert has_element?(view, "#{frame}-fold[open]")
      assert texts(view, "#{frame}-h") == ["Findings left unfixed"]
      assert [by] = texts(view, "#{frame}-list-0-by")
      assert by =~ accepted_line(scope)
      assert texts(view, "#{frame}-list-0-list li") == @accepted
      assert has_element?(view, "#{frame}-list-0-0 .badge.bg-error-soft", "Blocking")
      refute has_element?(view, "#{frame}-list-1")
      refute has_element?(view, "#work-item-tab-output-verification")

      # With no output frame, it follows the run line and the running block, and comes
      # before the record of runs.
      html = render(view)
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
      assert at.("work-item-tab-run") < at.("work-item-tab-unfixed")
      assert at.("work-item-tab-wait") < at.("work-item-tab-unfixed")
    end

    test "where the workspace hides verification, the frame follows the last output frame",
         %{conn: conn, scope: scope} do
      work_item = accepted_at_build!(scope)

      # The workspace hides the standard type, as one made from a template that does not
      # list it: Verify's run cannot push a verification.
      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [shown_standard_types: Apiary.Artifacts.Type.standard_names() -- ["verification"]]
        )

      work_item =
        work_item
        |> verify_passes!(fn run, work_item ->
          push!(run, work_item, "walkthrough", "main", [{"walkthrough.md", "# What changed"}])
        end)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      view = tab(conn, scope, work_item)
      html = render(view)
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))

      assert texts(view, "#work-item-tab-unfixed-list-0-list li") == @accepted
      assert at.("work-item-tab-output-walkthrough") < at.("work-item-tab-unfixed")
      assert at.("work-item-tab-unfixed") < at.("work-item-record")
    end

    test "after Verify's run pushed a verification, they stay a frame of their own",
         %{conn: conn, scope: scope} do
      work_item = scope |> accepted_at_build!() |> verify_passes!(&verification!/2)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      view = tab(conn, scope, work_item)
      assert has_element?(view, "#work-item-tab-output-verification-parts-matrix")
      assert texts(view, "#work-item-tab-unfixed-list-0-list li") == @accepted

      html = render(view)
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
      assert at.("work-item-tab-output-verification") < at.("work-item-tab-unfixed")
    end

    test "on a stage with no verification output, an open non-blocking finding has no line",
         %{conn: conn, scope: scope} do
      build_then_verify!(scope, [%{"workflow" => "review-changes"}], [])

      work_item =
        build_raised!(scope, "non-blocking", ["The total rounds the voucher down"], %{
          "verdict" => "passed"
        })

      assert %WorkItem{stage_id: @verify} = work_item

      view = tab(conn, scope, work_item)
      frame = "#work-item-tab-unfixed"

      assert texts(view, "#{frame}-h") == ["Findings left unfixed"]
      refute has_element?(view, "#{frame}-list-0-by")

      assert texts(view, "#{frame}-list-0-list li") == [
               "Not blocking The total rounds the voucher down."
             ]

      refute render(view) =~ "Accepted as it is in"
    end

    test "while Build loops again, Verify's tab lists none of Build's open findings; after, it does",
         %{conn: conn, scope: scope} do
      review = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "review-changes"}]}}
      build_then_verify!(scope, [review], [])

      work_item =
        scope
        |> build_raised!("non-blocking", [], %{"verdict" => "passed"})
        |> verify_passes!(fn _run, _work_item -> :ok end)

      # A member moves the work item back to Build, whose first round asks for changes.
      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      point = "The total rounds the voucher down"

      work_item =
        raised_in_build!(work_item, "non-blocking", [point], %{
          "verdict" => "changes-requested",
          "points" => [%{"text" => point, "action" => "run_again"}]
        })

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      refute has_element?(tab(conn, scope, work_item), "#work-item-tab-unfixed")

      work_item = raised_in_build!(work_item, "non-blocking", [], %{"verdict" => "passed"})
      assert %WorkItem{stage_id: @verify} = work_item

      assert texts(tab(conn, scope, work_item), "#work-item-tab-unfixed-list-0-list li") == [
               "Not blocking The total rounds the voucher down."
             ]
    end

    test "with no findings left unfixed, Verify's tab has no frame for them", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope, fn _run, _work_item -> :ok end)
      view = tab(conn, scope, work_item)

      refute has_element?(view, "#work-item-tab-output-verification")
      refute has_element?(view, "#work-item-tab-unfixed")
    end
  end

  describe "a version a cancelled run wrote" do
    test "after an approval, it shows no newer version", %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)
      newest = newest_run(work_item)

      run =
        %DispatchRun{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id
        }
        |> DispatchRun.queue_changeset(%{
          work_item_id: work_item.id,
          step: newest.step,
          take_in: newest.take_in,
          attempt: newest.attempt + 1,
          of: max(newest.of, newest.attempt + 1),
          queued_at: DateTime.utc_now()
        })
        |> Repo.insert!()

      {:ok, %{number: 2}} =
        Stages.Artifacts.push(
          {:run, run},
          work_item,
          "proposal",
          [
            %{
              filename: "proposal.md",
              content_type: "text/markdown",
              binary: understood_result()["message"]
            }
          ],
          stage_id: @explore
        )

      view = item_page(conn, scope, work_item)
      assert has_element?(view, "#work-item-marks-proposal-main-m", "Approved v1; v2 is newer")

      Apiary.RunEventsFixtures.run_fixture(scope, %{
        dispatch_run_id: run.id,
        cancel_requested_at: DateTime.utc_now()
      })

      view = item_page(conn, scope, work_item)
      assert has_element?(view, "#work-item-artifact-list", "proposal v1")
      refute has_element?(view, "#work-item-marks-proposal-main-m")
      refute has_element?(view, "#work-item-marks", "Changed after approval")
    end

    test "the tab's frame and its summary show the version before it",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          walkthrough!(run, work_item)
        end)

      run = verify_run!(work_item, work_item.take_in)
      %{number: 2} = walkthrough!(run, work_item)
      cancel!(scope, run)

      view = tab(conn, scope, work_item)

      assert has_element?(view, "#work-item-tab-output-walkthrough-s", "Version 1")
      assert has_element?(view, "#work-item-tab-output-walkthrough-row", "walkthrough v1")
      assert has_element?(view, "#work-item-record-fold > summary", "walkthrough v1")
      refute has_element?(view, "#work-item-record-fold > summary", "walkthrough v2")
      refute has_element?(view, "#work-item-tab-output-walkthrough-row", "walkthrough v2")
    end

    test "a frame marks a name with no version that counts, and no other name",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      run = verify_run!(work_item, work_item.take_in)
      scenario!(run, work_item, 2, :film)
      cancelled = cancel!(scope, run)

      row = "#work-item-tab-output-demo-evidence-row li"

      assert conn |> tab(scope, work_item) |> texts(row) == [
               "demo evidence scenario-1 v1",
               "demo evidence scenario-2 v1 cancelled, not counted"
             ]

      # The run's push failed, and no member cancelled it.
      cancelled
      |> Ecto.Changeset.change(
        cancel_requested_at: nil,
        state: "failed",
        reason: "push_head_changed"
      )
      |> Repo.update!()

      assert conn |> tab(scope, work_item) |> texts(row) == [
               "demo evidence scenario-1 v1",
               "demo evidence scenario-2 v1 not pushed, not counted"
             ]

      # The Scenarios frame leaves the scenario out.
      assert conn |> tab(scope, work_item) |> texts("#work-item-tab-scenarios h3") ==
               ["Scenario 1: Title of scenario-1"]
    end

    test "the only version of its type has no frame and no summary piece",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)

      run = verify_run!(work_item, work_item.take_in)
      %{number: 1} = walkthrough!(run, work_item)
      cancel!(scope, run)

      view = tab(conn, scope, work_item)

      refute has_element?(view, "#work-item-tab-output-walkthrough-s")
      refute has_element?(view, "#work-item-record-fold > summary", "walkthrough")
    end
  end

  describe "verification/1 and criteria/1" do
    test "read the JSON documents; a value of another shape is nil" do
      assert Verification.verification(@verification) == %{
               commit: @commit,
               rows: [
                 %{
                   criterion: "ac-1",
                   state: :met,
                   evidence: "Film: demo-video scenario-1 v1, step 2 passed.",
                   proof: []
                 },
                 %{
                   criterion: "ac-3",
                   state: :not_met,
                   evidence: "Locked check `tests/voucher.test.ts` failed: 2 of 3 tests passed.",
                   proof: []
                 }
               ],
               areas: []
             }

      # A version stored in an earlier format, with not_verified, reads the same way.
      earlier =
        Map.put(@verification, "not_verified", [
          %{"criterion" => "ac-2", "reason" => "The run could not measure the line."}
        ])

      assert Verification.verification(earlier) == Verification.verification(@verification)

      # A row has a proof, an observed line, or both, and the state person; the document
      # has the sensitive areas.
      proved = %{
        "target_version" => @commit,
        "matrix" => [
          %{
            "criterion" => "ac-2",
            "state" => "person",
            "proof" => [%{"type" => "screenshot", "file" => "scenario-2-step-1.png"}]
          }
        ],
        "sensitive_areas" => [%{"area" => "dependencies", "files" => ["package.json"]}],
        "failed_scenarios" => [],
        "model_families" => ["claude"]
      }

      assert Verification.verification(proved) == %{
               commit: @commit,
               rows: [
                 %{
                   criterion: "ac-2",
                   state: :person,
                   evidence: nil,
                   proof: [%{type: "screenshot", file: "scenario-2-step-1.png"}]
                 }
               ],
               areas: ["dependencies"]
             }

      assert %{summary: "The checkout takes a voucher.", criteria: [first | _rest]} =
               Verification.criteria(@criteria)

      assert first == %{
               id: "ac-1",
               text: @ac1,
               check: "Demo: Reload the payment step",
               removed: nil
             }

      for value <- ["## Matrix\n\n| Criterion | State |", nil, %{"matrix" => "x"}, []] do
        assert Verification.verification(value) == nil, inspect(value)
        assert Verification.criteria(value) == nil, inspect(value)
      end
    end
  end

  describe "the tab's frames" do
    test "every frame is open; the demo evidence and the walkthrough have their row only",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          walkthrough!(run, work_item)
        end)

      view = tab(conn, scope, work_item)

      for type <- ["verification", "demo-video", "demo-evidence", "walkthrough"] do
        assert has_element?(view, "#work-item-tab-output-#{type}-fold[open]")
      end

      walkthrough = "#work-item-tab-output-walkthrough"
      assert has_element?(view, "#{walkthrough}-s", "Version 1")
      assert has_element?(view, "#{walkthrough}-row", "walkthrough v1")
      refute has_element?(view, walkthrough, "Words of the walkthrough.")
      refute has_element?(view, "#{walkthrough}-text")

      # Each row is its link alone, without the file count and the run.
      for %{type: type, versions: [version | _older]} <- Artifacts.list(work_item),
          type in ["walkthrough", "demo-evidence"] do
        path = ArtifactComponents.version_path(scope, work_item.number, version.public_id)
        assert has_element?(view, ~s(#work-item-tab-output-#{type}-row a[href="#{path}"]))
        refute has_element?(view, "#work-item-tab-output-#{type}-row", "1 file")
        refute has_element?(view, "#work-item-tab-output-#{type}-row", "Run")
      end

      assert has_element?(view, "#work-item-tab-output-demo-evidence-s", "Version 1")
    end

    test "the rows and the tab's Artifacts list show the plain label",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      view = tab(conn, scope, work_item)

      assert has_element?(
               view,
               "#work-item-tab-output-demo-evidence-row",
               "demo evidence scenario-1 v1"
             )

      # The tab's Artifacts list has the same words; the page's other lists and the
      # artifact page keep the type's id.
      assert has_element?(view, "#work-item-artifact-list", "demo video scenario-1 v1")
      refute has_element?(view, "#work-item-artifact-list", "demo-video scenario-1 v1")

      explore = item_page(conn, scope, work_item)
      refute has_element?(explore, "#work-item-artifact-list", "demo video scenario-1 v1")
    end

    test "the tab's Artifacts list links the newest version of each artifact and its run",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :pictures)
        end)

      view = tab(conn, scope, work_item)
      list = "#work-item-record-fold #work-item-artifact-list"

      for %{type: type, versions: [version | _older]} = artifact <- Artifacts.list(work_item),
          type in ["verification", "demo-video", "screenshot", "demo-evidence"] do
        row = "#{list} #work-item-artifact-list-#{artifact.public_id}"
        path = ArtifactComponents.version_path(scope, work_item.number, version.public_id)
        run = ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{version.run.run}"

        assert has_element?(view, ~s(#{row} a[href="#{path}"]))
        assert has_element?(view, ~s(#{row} a[href="#{run}"]), "Run #{version.run.run.number}")
      end
    end

    test "a scenario has space above the line under it, and the last one has neither",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :pictures)
        end)

      view = tab(conn, scope, work_item)

      for id <- ["scenario-1", "scenario-2"] do
        [class] =
          view
          |> render()
          |> LazyHTML.from_document()
          |> LazyHTML.query("#work-item-tab-scenarios-#{id}")
          |> LazyHTML.attribute("class")

        assert class =~ "border-b border-base-300 pb-4 last:border-b-0 last:pb-0"
      end
    end

    test "the gate card lists the films and pictures together, in scenario order",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 10, :film)
          scenario!(run, work_item, 2, :pictures)
          scenario!(run, work_item, 1, :film)
          walkthrough!(run, work_item)
        end)

      view = tab(conn, scope, work_item)

      assert ids(view, "#work-item-stage-gate-outputs li") ==
               Enum.map(
                 ~w(verification demo-video--scenario-1-- screenshot--scenario-2--
                    demo-video--scenario-10-- demo-evidence--scenario-1--
                    demo-evidence--scenario-2-- demo-evidence--scenario-10-- walkthrough),
                 &"work-item-stage-gate-output-#{&1}"
               )

      assert has_element?(
               view,
               "#work-item-stage-gate-output-screenshot--scenario-2--",
               "screenshot scenario-2 v1"
             )
    end
  end

  describe "the matrix's observed lines" do
    test "links each scenario of the Scenarios frame; other text stays text, escaped",
         %{conn: conn, scope: scope} do
      check =
        "Check that the voucher line fits in the pictures of scenario 2, because the run could not measure the line."

      text =
        matrix([
          {"ac-1", "met", "Demo video: scenario 1"},
          {"ac-2", "not_met", check},
          {"ac-3", "met", "Pictures: scenario 7"},
          {"ac-4", "met", "<script>alert(1)</script> <img src=x onerror=alert(2)>"}
        ])

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item, text)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :pictures)
        end)

      view = tab(conn, scope, work_item)
      matrix = "#work-item-tab-output-verification-parts-matrix"

      assert has_element?(
               view,
               ~s|#{matrix}-0-observed a[href="#work-item-tab-scenarios-scenario-1"]|,
               "Demo video: scenario 1"
             )

      assert has_element?(
               view,
               ~s|#{matrix}-1-observed a[href="#work-item-tab-scenarios-scenario-2"]|,
               "the pictures of scenario 2"
             )

      assert texts(view, "#{matrix}-1-observed") == [check]
      assert has_element?(view, "#work-item-tab-scenarios-scenario-1")
      assert has_element?(view, "#work-item-tab-scenarios-scenario-2")

      assert has_element?(view, "#{matrix}-2-observed", "Pictures: scenario 7")
      refute has_element?(view, "#{matrix}-2 a")

      assert has_element?(view, "#{matrix}-3-observed", "<script>alert(1)</script>")
      refute has_element?(view, "#{matrix} script")
      refute has_element?(view, "#{matrix} img")
    end

    test "is shown on the lines it was written with, met or not, with its links",
         %{conn: conn, scope: scope} do
      lines = "At most 1.70 % of the pixels differ.\nPictures: scenario 2"

      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(
            run,
            work_item,
            matrix([{"ac-1", "met", lines}, {"ac-2", "not_met", lines}])
          )

          scenario!(run, work_item, 2, :pictures)
        end)

      view = tab(conn, scope, work_item)

      for i <- 0..1 do
        observed = "#work-item-tab-output-verification-parts-matrix-#{i}-observed"

        # The text is the line's whole content: the template adds no line of its own.
        assert [line] =
                 view
                 |> render()
                 |> LazyHTML.from_document()
                 |> LazyHTML.query(observed)
                 |> Enum.to_list()

        assert LazyHTML.text(line) == lines
        assert has_element?(view, "#{observed}.whitespace-pre-line")

        assert has_element?(
                 view,
                 ~s|#{observed} a[href="#work-item-tab-scenarios-scenario-2"]|,
                 "Pictures: scenario 2"
               )
      end
    end

    test "evidence_parts/2 links the three phrases whole, and no other text" do
      anchors = %{1 => "a-1", 2 => "a-2"}

      assert VerifyTab.evidence_parts("Demo video: scenario 1", anchors) ==
               [{:link, "Demo video: scenario 1", "a-1"}]

      assert VerifyTab.evidence_parts("Pictures: scenario 2", anchors) ==
               [{:link, "Pictures: scenario 2", "a-2"}]

      assert VerifyTab.evidence_parts(
               "Check that the voucher line fits in the pictures of scenario 2, because the run could not.",
               anchors
             ) ==
               [
                 "Check that the voucher line fits in ",
                 {:link, "the pictures of scenario 2", "a-2"},
                 ", because the run could not."
               ]

      # Another number, another wording and a scenario not listed stay text.
      for text <- [
            "Film: demo-video scenario-1 v1, scenario-12 too.",
            "scenario 2 passed",
            "Demo video: scenario 7",
            "Pictures: scenario 12"
          ] do
        assert VerifyTab.evidence_parts(text, anchors) == [text]
      end

      assert VerifyTab.evidence_parts("Pictures: scenario 2", %{}) == ["Pictures: scenario 2"]
    end

    test "evidence_parts/2 matches the phrases case-sensitively and reads the number as an integer" do
      anchors = %{1 => "a-1", 2 => "a-2"}

      for text <- [
            "demo video: scenario 1",
            "The pictures of scenario 2",
            "pictures: scenario 2"
          ] do
        assert VerifyTab.evidence_parts(text, anchors) == [text]
      end

      assert VerifyTab.evidence_parts("Pictures: scenario 02", anchors) ==
               [{:link, "Pictures: scenario 02", "a-2"}]
    end
  end

  describe "a link to a criterion" do
    @matrix "work-item-tab-output-verification-parts-matrix"

    defp linked(conn, scope, work_item, query, stage \\ @verify) do
      work = ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"
      live(conn, "#{work}/stages/#{stage}?#{query}")
    end

    test "opens the frame and marks the criterion's row, on the first draw and after an update",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)
      {:ok, view, html} = linked(conn, scope, work_item, "criterion=ac-3")

      assert [row] =
               html
               |> LazyHTML.from_document()
               |> LazyHTML.query("[id^=#{@matrix}].q-ruled")
               |> Enum.to_list()

      assert LazyHTML.attribute(row, "id") == ["#{@matrix}-1"]

      for _draw <- 1..2 do
        assert has_element?(view, "#work-item-tab-output-verification-fold[open]")
        assert has_element?(view, ~s|##{@matrix}[phx-hook="RevealRow"]|)
        assert ids(view, "##{@matrix} > li.q-ruled[aria-current=true]") == ["#{@matrix}-1"]
        assert ids(view, "##{@matrix} > li[aria-current]") == ["#{@matrix}-1"]
        send(view.pid, {:work_items_changed, [work_item.public_id]})
      end
    end

    test "opens the folded frame of a type for agents only where it has the criterion",
         %{conn: conn, scope: scope} do
      %{id: id} = Processes.current(scope.workspace)
      agents = [%{"name" => "verification", "audience" => "agents"}]
      record = %{"commit" => String.duplicate("a", 40), "artifact_types" => agents}

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^id), set: [template: record])

      work_item = at_verify_gate!(scope, &verification!/2)
      fold = "#work-item-tab-output-verification-fold"

      for {query, open?} <- [{"", false}, {"criterion=ac-9", false}, {"criterion=ac-3", true}] do
        {:ok, view, _html} = linked(conn, scope, work_item, query)
        assert has_element?(view, fold)
        assert has_element?(view, "#{fold}[open]") == open?
      end
    end

    test "with an unknown or malformed id, or none, shows the page with no row marked",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope, &verification!/2)

      for query <- ["", "criterion=ac-9", "criterion=", "criterion[]=ac-3", "criterion[a]=ac-3"] do
        {:ok, view, _html} = linked(conn, scope, work_item, query)
        assert has_element?(view, "##{@matrix}-1", "AC-3")
        refute has_element?(view, "##{@matrix} [aria-current]")
        refute has_element?(view, "##{@matrix} .q-ruled")
      end
    end
  end

  describe "the scenarios read" do
    test "a cancelled run's verification does not change the verified commit",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      run = verify_run!(work_item, work_item.take_in)
      verification!(run, work_item, %{@verification | "target_version" => @older})
      cancel!(scope, run)

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 1: Title of scenario-1"]
    end

    test "a scenario shows the film its evidence names, not a newer one",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          push!(run, work_item, "demo-video", "scenario-1", [{"scenario-1.mp4", @mp4 <> "2"}])
        end)

      view = tab(conn, scope, work_item)

      [%{versions: versions}] = Enum.filter(Artifacts.list(work_item), &(&1.type == "demo-video"))
      named = Enum.find(versions, &(&1.number == 1))
      path = ArtifactComponents.version_path(scope, work_item.number, named.public_id)

      assert has_element?(view, ~s(#work-item-tab-scenarios-scenario-1-watch[href="#{path}"]))
    end

    test "two scenarios with one film have one element each", %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          film = scenario!(run, work_item, 1, :film)

          evidence = %{
            "scenario" => "scenario-3",
            "title" => "Title of scenario-3",
            "commit" => @commit,
            "media" => %{"type" => "demo-video", "name" => "scenario-1", "version" => film.number},
            "steps" => steps(["Open the cart"])
          }

          push!(run, work_item, "demo-evidence", "scenario-3", [
            {"scenario-3.json", Jason.encode!(evidence)}
          ])
        end)

      view = tab(conn, scope, work_item)

      assert ids(view, "#work-item-tab-scenarios > div") == [
               "work-item-tab-scenarios-scenario-1",
               "work-item-tab-scenarios-scenario-3"
             ]
    end

    test "an earlier take in's names and films stay off the tab", %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
          scenario!(run, work_item, 2, :film)
        end)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [take_in: work_item.take_in + 1]
        )

      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
      run = verify_run!(work_item, work_item.take_in)
      verification!(run, work_item)
      scenario!(run, work_item, 1, :film)

      view = tab(conn, scope, work_item)

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 1: Title of scenario-1"]
      refute has_element?(view, "#work-item-tab-scenarios-scenario-2")

      assert texts(view, "#work-item-tab-output-demo-evidence-row li > div") == [
               "demo evidence scenario-1 v2"
             ]
    end

    test "each JSON document and the accepting member are read once",
         %{conn: conn, scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, work_item ->
          verification!(run, work_item)
          scenario!(run, work_item, 1, :film)
        end)

      view = tab(conn, scope, work_item)
      assigns = :sys.get_state(view.pid).socket.assigns

      [evidence] =
        for %{type: "demo-evidence"} = artifact <- assigns.artifacts,
            do: hd(artifact.versions)

      assert %{"title" => "Title of scenario-1"} =
               assigns.stored_reads[{:json, evidence.public_id}]

      [accepted] = for {:accepted, _, _, _} = key <- Map.keys(assigns.stored_reads), do: key

      # What the page keeps is what it shows again, when the frames are read again.
      :sys.replace_state(view.pid, fn state ->
        update_in(state.socket.assigns, fn assigns ->
          %{
            assigns
            | frame_texts: %{},
              stored_reads:
                assigns.stored_reads
                |> Map.update!({:json, evidence.public_id}, &Map.put(&1, "title", "Kept"))
                |> Map.put(accepted, "kept-member")
          }
        end)
      end)

      send(view.pid, {:artifact_pushed, work_item.id, evidence.public_id})

      assert texts(view, "#work-item-tab-scenarios h3") == ["Scenario 1: Kept"]

      assert has_element?(
               view,
               "#work-item-tab-output-verification-parts-accepted",
               "Accepted as it is by kept-member"
             )
    end
  end

  test "the questions have a row frame, in the order of the stage's outputs",
       %{conn: conn, scope: scope} do
    save_process!(scope, ~w(verification questions walkthrough))

    work_item =
      at_verify_gate!(scope, fn run, work_item ->
        verification!(run, work_item)
        walkthrough!(run, work_item)

        push!(run, work_item, "questions", "main", [
          {"questions.json", Jason.encode!(%{"questions" => []})}
        ])
      end)

    assert Enum.any?(Artifacts.list(work_item), &(&1.type == "questions"))
    view = tab(conn, scope, work_item)

    assert ids(view, "section.q-xp-frame") == [
             "work-item-tab-output-verification",
             "work-item-tab-output-questions",
             "work-item-tab-output-walkthrough"
           ]

    assert has_element?(view, "#work-item-tab-output-questions-row a", "questions v1")
    refute has_element?(view, "#work-item-tab-output-questions-row", "1 file")
  end
end
