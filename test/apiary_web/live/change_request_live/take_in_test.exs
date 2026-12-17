defmodule ApiaryWeb.ChangeRequestLive.TakeInTest do
  # The Take in page of a change request (`ApiaryWeb.ChangeRequestLive.TakeIn`): what it
  # shows of the change request and of the comment on it, as text; who picks the stage the
  # work starts at, and what the take in starts; the form, and Take in, which leads to the
  # work item, or says why nothing was taken in; one that a run cannot write to; and who
  # it is for, and the ids that lead back to the list.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo}
  alias Apiary.ChangeRequests.Link
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :workflow_model

  defmodule NotStartStage do
    @moduledoc """
    Take in refuses the stage the person chose (`:not_start_stage`), as where the process
    that picks the start went or the stage left meanwhile; the rest is checked as before.
    """
    def check(_scope, :"work_item.take_in", _subject), do: {:error, :not_start_stage}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  # The stages of `process!/1` that the work can start at.
  @draft "st_6ns22c4pav"
  @check "st_m1mqbeywdg"

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = ticket_connection_fixture(scope)

    Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
      set: [
        title: "Forge",
        change_kinds: ["pull-request"],
        change_nouns: %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}
      ]
    )

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      title: "example/shop",
      target_system: "code.example.com",
      target_path: "example/shop"
    })

    process!(scope)
    %{connection: connection}
  end

  defp seen!(ctx, attrs \\ []) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      Keyword.merge(
        [
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          path: "example/shop",
          external_ref: "#44",
          write_path: "fix"
        ],
        attrs
      )
    )
  end

  defp comment!(row, text, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: row.organisation_id,
          adapter_id: row.adapter_id,
          change_request_id: row.id,
          kind: "change.review_commented",
          key: "k#{System.unique_integer([:positive])}",
          state: :open,
          summary: "A line.",
          comment_author_name: "Riley Example",
          comment_text: text,
          comment_url: "https://code.example.com/example/shop/pull/44#c1",
          reported_at: DateTime.add(DateTime.utc_now(), -20, :minute)
        },
        attrs
      )
    )
  end

  # A process with the first stage, one that only people work on, and the stages of
  # `later`, each `{id, name, workflow}`.
  @later [{@draft, "Draft", "draft-it"}, {@check, "Check", "check-it"}]

  defp process!(scope, later \\ @later) do
    stage = fn id, name, sequence ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "outputs" => [],
        "sequence" => sequence,
        "gate" => %{"kind" => "person", "approvers" => "members"}
      }
    end

    [first | _rest] = Processes.default_document("software")["stages"]

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" =>
          [first, stage.("st_p9w5cvh311", "Talk", [])] ++
            for({id, name, workflow} <- later, do: stage.(id, name, [%{"workflow" => workflow}]))
      })
  end

  # Resolve conflicts and Triage, processes that start on a conflict and on new feedback;
  # Triage picks the stage the work starts at.
  defp starts!(scope) do
    Apiary.StagesFixtures.starts_fixture(
      scope.workspace,
      [
        %{
          "id" => "conflicts",
          "workflow" => "resolve",
          "when" => %{"event" => "change.conflicted"}
        },
        %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      ],
      "triage"
    )
  end

  defp list(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/change-requests"
  defp page(scope, id), do: list(scope) <> "/#{id}/take-in"

  defp open(ctx, change_request) do
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, change_request.public_id))
    view
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  describe "the change request" do
    test "its line, title, collection, who opened it and when, and its text", ctx do
      seen =
        seen!(ctx,
          title: "Show the delivery date",
          author_name: "Riley Example",
          # Under an hour, the age names no day, so it reads the same at any time of day.
          created_at: DateTime.add(DateTime.utc_now(:second), -30, :minute),
          body: "The email **now** has the date.",
          body_format: "markdown"
        )

      view = open(ctx, seen)
      assert text(view, "h1") == "Take in pull request #44"
      assert page_title(view) =~ "Take in pull request #44"
      assert has_element?(view, "#nav-change_requests[aria-current]")
      assert has_element?(view, "nav a[href='#{list(ctx.scope)}']", "Change requests")

      box = "#take-in-change-request"
      assert has_element?(view, "#{box} .lucide-git-pull-request-draft")
      assert has_element?(view, "#{box} a[href='#{seen.url}'][target=_blank]", "#44")
      assert text(view, "#{box} .q-crl-title") == "Show the delivery date"

      assert text(view, "#{box} .q-crl-sub") ==
               "example/shop · Riley Example opened it 30 minutes ago"

      assert has_element?(view, "#{box}-text-formatted strong", "now")
      assert has_element?(view, "#{box}-text-show-written", "Show as written")
    end

    test "with no author, time, text or comment: each is left out", ctx do
      for body <- [nil, " \n"] do
        seen = seen!(ctx, external_ref: "#45", body: body)
        view = open(ctx, seen)
        assert text(view, "#take-in-change-request .q-crl-sub") == "example/shop"
        refute has_element?(view, "#take-in-change-request .q-crl-text")
        refute has_element?(view, "#take-in-comment")
        refute render(view) =~ "no description"
        Repo.delete!(seen)
      end
    end

    test "in the integration's word, or the general one where it has none", ctx do
      table = "| a |\n|---|\n| b |"
      seen = seen!(ctx, body: table, body_format: "markdown")
      assert has_element?(open(ctx, seen), "table[aria-label='Table in the pull request']")

      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [change_kinds: nil, change_nouns: nil]
      )

      view = open(ctx, seen)
      assert text(view, "h1") == "Take in change request #44"
      assert has_element?(view, "table[aria-label='Table in the change request']")
    end

    test "people's texts are text, and an unsafe address is no link", ctx do
      seen =
        seen!(ctx,
          title: "<b>Bold</b> title",
          url: "javascript:alert(1)",
          author_name: "Riley <i>Example</i>",
          created_at: DateTime.add(DateTime.utc_now(:second), -1, :hour),
          body: "<script>body()</script>[x](javascript:alert(2))",
          body_format: "text"
        )

      comment!(seen, "Finish <script>comment()</script>\u202Ethis.",
        comment_author_name: "Riley <i>Example</i>"
      )

      {:ok, view, html} = live(ctx.conn, page(ctx.scope, seen.public_id))
      assert text(view, ".q-crl-title") == "<b>Bold</b> title"
      assert text(view, ".q-crl-sub") =~ "Riley <i>Example</i> opened it"
      assert text(view, "#take-in-change-request-text") =~ "<script>body()</script>"
      assert text(view, "#take-in-comment") =~ "Finish <script>comment()</script>this."
      refute html =~ "<script>body"
      refute html =~ "<script>comment"
      refute html =~ "<i>Example"
      refute has_element?(view, "#main a[href^=javascript]")
    end
  end

  test "the newest open comment, under its integration's name, on a linked one too", ctx do
    seen = seen!(ctx)
    comment!(seen, "Older.", reported_at: DateTime.add(DateTime.utc_now(), -1, :hour))
    comment!(seen, "@qory finish this.\nOrders abroad have no date.")

    work_item =
      work_item_fixture(ctx.scope, connection_id: ctx.connection.id, external_ref: "t-1")

    Repo.insert!(%Link{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      change_request_id: seen.id,
      evidence: :key
    })

    # A link takes nothing in: the form is there.
    view = open(ctx, seen)
    assert has_element?(view, "#take-in-form")
    assert has_element?(view, "h2", "Comment on Forge")

    assert text(view, "#take-in-comment p .text-muted") ==
             "Riley Example commented 20 minutes ago:"

    assert text(view, "#take-in-comment") =~ "@qory finish this. Orders abroad have no date."
    refute render(view) =~ "Older."
  end

  describe "one that a work item was taken in from" do
    # The work item taken in from `seen`, with `changes`.
    defp taken_in!(scope, seen, changes) do
      work_item = source_work_item_fixture(scope, seen)
      :ok = Apiary.StagesFixtures.update_work_item!(work_item.id, changes)
      Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    end

    defp closed(scope), do: [state: :closed, closed_at: DateTime.utc_now()] ++ by(scope)
    defp by(scope), do: [closed_by_id: scope && scope.user.id]

    # Closed by Qory Apiary, its last stage done.
    defp done(scope) do
      version = Processes.current(scope.workspace)

      closed(nil) ++
        [
          stage_id: List.last(version.document["stages"])["id"],
          stage_state: :done,
          stage_round: 1,
          stage_entry: 0
        ]
    end

    test "leads to that work item while it is live, and once it is done", ctx do
      for {changes, n} <- Enum.with_index([[], done(ctx.scope)]) do
        seen = seen!(ctx, external_ref: "##{n}", write_path: nil)
        work_item = taken_in!(ctx.scope, seen, changes)
        to = ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work/#{work_item.number}"

        assert {:error, {:live_redirect, %{to: ^to}}} =
                 live(ctx.conn, page(ctx.scope, seen.public_id))
      end
    end

    test "has the form once a member closed it or undid its take in", ctx do
      for {changes, n} <- Enum.with_index([closed(ctx.scope), closed(nil), [state: :undone]]) do
        seen = seen!(ctx, external_ref: "##{n}")
        taken_in!(ctx.scope, seen, changes)
        assert has_element?(open(ctx, seen), "#take-in-form")
      end
    end

    test "leads back to the list where another workspace took it in, whatever its state", ctx do
      workspace = workspace_fixture(ctx.scope.organisation)
      inside = workspace_scope(ctx.scope.user, workspace)
      to = list(ctx.scope)

      for {changes, n} <- Enum.with_index([[], [state: :undone], closed(ctx.scope)]) do
        seen = seen!(ctx, external_ref: "##{n}")
        taken_in!(inside, seen, changes)

        assert {:error, {:live_redirect, %{to: ^to}}} =
                 live(ctx.conn, page(ctx.scope, seen.public_id))
      end
    end
  end

  describe "where the work starts" do
    test "a workflow picks it, from the stages after the first that have a workflow", ctx do
      starts!(ctx.scope)
      seen = seen!(ctx)

      view = open(ctx, seen)
      # The stack declares no name for the workflow: the page names it by its id.
      assert text(view, "#take-in-start") == "triage-review picks the start: Draft or Check."
      assert text(view, "#take-in-line") == "Take in starts a run on a machine."
      refute has_element?(view, "input[type=radio]")

      # The line names the pool that serves the workspace.
      pool_fixture(ctx.scope, name: "build-eu")
      assert text(open(ctx, seen), "#take-in-line") == "Take in starts a run on build-eu."
    end

    test "with no such workflow the member does, the last stage chosen", ctx do
      pool_fixture(ctx.scope, name: "build-eu")
      view = open(ctx, seen!(ctx))

      assert has_element?(view, "fieldset legend", "Start at")

      assert [{"Draft", @draft, false}, {"Check", @check, true}] ==
               view
               |> render()
               |> LazyHTML.from_document()
               |> LazyHTML.query("fieldset label:has(input[type=radio])")
               |> Enum.map(fn label ->
                 input = LazyHTML.query(label, "input")
                 [value] = LazyHTML.attribute(input, "value")
                 {label |> LazyHTML.text() |> String.trim(), value, checked?(input)}
               end)

      refute has_element?(view, "#take-in-start")
      assert text(view, "#take-in-line") == "Take in starts a run on build-eu."
    end

    test "with no later stage that has a workflow, it leads back to the list", ctx do
      process!(ctx.scope, [])
      seen = seen!(ctx)
      to = list(ctx.scope)

      back = fn ->
        assert {:error, {:live_redirect, %{to: ^to}}} =
                 live(ctx.conn, page(ctx.scope, seen.public_id))
      end

      back.()
      # A workflow that would pick the start has none to pick.
      starts!(ctx.scope)
      back.()
    end

    defp checked?(input), do: LazyHTML.attribute(input, "checked") != []
  end

  describe "the form" do
    test "keeps what the member types and chooses", ctx do
      view = open(ctx, seen!(ctx))

      assert text(view, "label[for=take_in_instructions]") == "Instructions (optional)"
      refute has_element?(view, "#take_in_instructions[placeholder]")
      units = 2 * WorkItem.max_instruction()
      assert has_element?(view, "#take_in_instructions[maxlength='#{units}']")
      assert has_element?(view, "#take-in-cancel[href='#{list(ctx.scope)}']", "Cancel")
      assert has_element?(view, "#take-in-form button#take-in-submit[type=submit]", "Take in")

      typed = %{"take_in" => %{"instructions" => "Check <b>abroad</b>.", "stage" => @draft}}
      view |> element("#take-in-form") |> render_change(typed)
      assert text(view, "#take_in_instructions") == "Check <b>abroad</b>."
      assert has_element?(view, "input[value=#{@draft}][checked]")
    end

    test "a value that is none of the form's is not kept", ctx do
      view = open(ctx, seen!(ctx))

      for params <- [
            %{"take_in" => %{"instructions" => %{"a" => "b"}, "stage" => "st_p9w5cvh311"}},
            %{"take_in" => %{"stage" => ["x"]}},
            %{"take_in" => "x"},
            %{}
          ] do
        render_change(view, "change", params)
        assert text(view, "#take_in_instructions") == ""
        assert has_element?(view, "input[value=#{@check}][checked]")
      end
    end
  end

  describe "Take in" do
    defp submit(view, params \\ %{}),
      do: view |> element("#take-in-form") |> render_submit(%{"take_in" => params})

    defp work_path(scope, number),
      do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

    test "makes the work item with what the member typed, and leads to it", ctx do
      starts!(ctx.scope)
      seen = seen!(ctx)
      comment!(seen, "@qory finish this.")
      view = open(ctx, seen)

      assert {:error, {:live_redirect, %{to: to}}} = submit(view, %{"instructions" => "Abroad."})

      assert %WorkItem{number: number, stage_id: nil} =
               work_item = Apiary.Stages.at_row(Repo.one!(WorkItem))

      assert to == work_path(ctx.scope, number)
      assert work_item.source_change_request_id == seen.id
      assert work_item.first_instruction == "Abroad."
      assert work_item.source_comment == "@qory finish this."
    end

    test "starts at the stage the member chose", ctx do
      view = open(ctx, seen!(ctx))
      assert {:error, {:live_redirect, _to}} = submit(view, %{"stage" => @draft})

      assert %WorkItem{stage_id: @draft, start_stage_id: @draft} =
               Apiary.Stages.at_row(Repo.one!(WorkItem))
    end

    test "says why where the change request closed or was taken in meanwhile", ctx do
      starts!(ctx.scope)

      closed = seen!(ctx, external_ref: "#1")
      view = open(ctx, closed)
      Repo.update!(Ecto.Changeset.change(closed, state: :closed, ended_at: DateTime.utc_now()))
      submit(view)
      assert text(view, "#take-in-note[role=alert]") == "This pull request is no longer open."

      taken = seen!(ctx, external_ref: "#2")
      view = open(ctx, taken)
      work_item = source_work_item_fixture(ctx.scope, taken)
      submit(view)

      assert text(view, "#take-in-note") ==
               "Already taken in as work item ##{work_item.number}."

      elsewhere = seen!(ctx, external_ref: "#3")
      view = open(ctx, elsewhere)
      inside = workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation))
      source_work_item_fixture(inside, elsewhere)
      submit(view, %{"instructions" => "Kept."})
      assert text(view, "#take-in-note") == "Already taken in."
      assert text(view, "#take_in_instructions") == "Kept."
      assert Repo.aggregate(WorkItem, :count) == 2
    end

    test "shows one that a run can no longer write to as such", ctx do
      starts!(ctx.scope)
      seen = seen!(ctx)
      view = open(ctx, seen)
      Repo.update!(Ecto.Changeset.change(seen, write_path: nil))
      submit(view)

      assert has_element?(view, "#take-in-refused p", "Qory can't change this pull request.")
      refute has_element?(view, "#take-in-form")
      refute Repo.exists?(WorkItem)
    end

    test "names the change request in a refusal the Backlog also has", ctx do
      starts!(ctx.scope)

      # The integration names no word for its change requests.
      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [change_nouns: %{}]
      )

      view = open(ctx, seen!(ctx))

      Repo.update_all(from(c in Apiary.Adapters.Collection, where: c.external_ref == "R_shop"),
        set: [target_system: nil, target_path: nil]
      )

      submit(view)

      assert text(view, "#take-in-note") ==
               "Ask an admin to check Forge in Organisation settings › Integrations. " <>
                 "Forge sent a repository for this change request that is not valid, so it was not taken in."

      refute Repo.exists?(WorkItem)
    end

    test "draws the form again where the process that picks the start is gone", ctx do
      starts!(ctx.scope)
      view = open(ctx, seen!(ctx))
      assert has_element?(view, "#take-in-start")
      # The process is saved again without the processes that start besides.
      process!(ctx.scope)
      submit(view)

      assert has_element?(view, "input[value=#{@check}][checked]")
      refute has_element?(view, "#take-in-note")
      refute Repo.exists?(WorkItem)
    end

    test "says so where no stage is left to start at", ctx do
      view = open(ctx, seen!(ctx))
      process!(ctx.scope, [])
      submit(view, %{"stage" => @check})

      assert text(view, "#take-in-note[role=alert]") ==
               "The process has no stage to take this into."

      refute Repo.exists?(WorkItem)
    end

    test "says so where the stage chosen can't start the work and no stage is left", ctx do
      view = open(ctx, seen!(ctx))
      process!(ctx.scope, [])
      # The stage left between the take in's check and the page's read of the stages.
      :ok = Apiary.Edition.put_test_stub(__MODULE__.NotStartStage)
      submit(view, %{"stage" => @check})

      assert text(view, "#take-in-note[role=alert]") ==
               "The process has no stage to take this into."

      refute Repo.exists?(WorkItem)
    end

    test "says so where the member may no longer take an item in", ctx do
      view = open(ctx, seen!(ctx))
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.TakesNothingIn)
      submit(view, %{"stage" => @check})
      assert text(view, "#take-in-note[role=alert]") == "You can't take this in."
      refute Repo.exists?(WorkItem)
    end

    test "puts an instruction a run would refuse under its field", ctx do
      view = open(ctx, seen!(ctx))
      submit(view, %{"instructions" => "Stop\u0007here.", "stage" => @check})
      assert has_element?(view, "#take_in_instructions-error", "control characters")
      refute Repo.exists?(WorkItem)
    end
  end

  test "one that a run cannot write to can't be taken in", ctx do
    seen = seen!(ctx, write_path: nil, body: "Retry it once.")
    comment!(seen, "@qory finish this.")

    view = open(ctx, seen)
    assert text(view, "#take-in-change-request") =~ "Retry it once."

    assert has_element?(view, "#take-in-refused[role=note] p", "Can't take in")
    assert has_element?(view, "#take-in-refused p", "Qory can't change this pull request.")

    assert has_element?(
             view,
             "#take-in-back[href='#{list(ctx.scope)}']",
             "Back to change requests"
           )

    refute has_element?(view, "#take-in-form")
    refute has_element?(view, "#take-in-comment")
  end

  test "one that would write to its collection's default branch can't be taken in", ctx do
    Repo.update_all(from(c in Apiary.Adapters.Collection, where: c.external_ref == "R_shop"),
      set: [default_ref: "main"]
    )

    view = open(ctx, seen!(ctx, write_path: "main"))
    assert has_element?(view, "#take-in-refused p", "Qory can't change this pull request.")
    refute has_element?(view, "#take-in-form")
  end

  describe "who it is for" do
    test "a member, with the feature of the workflow model", ctx do
      seen = seen!(ctx)
      %{user: member} = member_fixture(ctx.scope, :member)
      conn = log_in_user(build_conn(), member)
      {:ok, view, _html} = live(conn, page(ctx.scope, seen.public_id))
      assert has_element?(view, "#take-in-form")
      assert ApiaryWeb.Features.gate(ApiaryWeb.ChangeRequestLive.TakeIn) == :workflow_model
    end

    test "not found to a person who may not take an item in, and to anyone else", ctx do
      seen = seen!(ctx, title: "Retry a declined card once")
      path = page(ctx.scope, seen.public_id)

      %{user: outsider} = sign_up_fixture()
      conn = build_conn() |> log_in_user(outsider) |> get(path)
      assert conn.status == 404
      refute conn.resp_body =~ "declined card"

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.TakesNothingIn)
      assert {:ok, _list, _html} = live(ctx.conn, list(ctx.scope))
      assert_raise ApiaryWeb.NotFound, fn -> live(ctx.conn, path) end
    end

    test "any other id leads back to the list", ctx do
      work_item =
        work_item_fixture(ctx.scope, connection_id: ctx.connection.id, external_ref: "t-1")

      run =
        change_request_fixture(work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          url: "https://code.example.com/example/shop/pull/31"
        )

      closed = seen!(ctx, state: :closed, ended_at: ~U[2026-11-22 08:00:00.000000Z])

      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_elsewhere",
        workspace_id: workspace_fixture(ctx.scope.organisation).id
      })

      elsewhere = seen!(ctx, external_ref: "#46", collection: "R_elsewhere")

      %{scope: theirs} = sign_up_fixture()
      connection = ticket_connection_fixture(theirs)
      source_collection_fixture(theirs, connection, %{external_ref: "R_shop"})
      other = seen!(%{scope: theirs, connection: connection})

      to = list(ctx.scope)

      for id <-
            Enum.map([run, closed, elsewhere, other], & &1.public_id) ++
              ["cr_0000000000000000", "x"] do
        assert {:error, {:live_redirect, %{to: ^to}}} = live(ctx.conn, page(ctx.scope, id))
      end
    end
  end

  describe "Take in on Change requests" do
    defp take_in_link(row), do: "#change-request-#{row.public_id}-take-in"

    test "leads from a row to its Take in page, until a work item holds it", ctx do
      seen = seen!(ctx)
      {:ok, view, _html} = live(ctx.conn, list(ctx.scope))

      assert view |> element(take_in_link(seen)) |> render() =~
               page(ctx.scope, seen.public_id)

      {:ok, work_item} =
        Apiary.WorkItems.take_in_change_request(ctx.scope, seen.public_id, %{stage: @draft})

      {:ok, view, _html} = live(ctx.conn, list(ctx.scope))
      refute has_element?(view, take_in_link(seen))

      assert has_element?(
               view,
               "#change-request-#{seen.public_id} .q-crl-links",
               "##{work_item.number}"
             )

      {:ok, _closed} = Apiary.WorkItems.close(ctx.scope, work_item)
      {:ok, view, _html} = live(ctx.conn, list(ctx.scope))
      assert has_element?(view, take_in_link(seen))
    end

    test "is not there for a member who may not take an item in", ctx do
      seen = seen!(ctx)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.TakesNothingIn)
      {:ok, view, _html} = live(ctx.conn, list(ctx.scope))
      assert has_element?(view, "#change-request-#{seen.public_id}")
      refute has_element?(view, take_in_link(seen))
    end

    test "is not there where no stage can start the work", ctx do
      process!(ctx.scope, [])
      seen = seen!(ctx)
      {:ok, view, _html} = live(ctx.conn, list(ctx.scope))
      assert has_element?(view, "#change-request-#{seen.public_id}")
      refute has_element?(view, take_in_link(seen))
    end
  end
end
