defmodule ApiaryWeb.ArtifactLive.TypesTest do
  # Workspace settings › Artifact types (`ApiaryWeb.ArtifactLive.Types`): listed for
  # owners and admins, not for members; the standard types with a switch, the always-on
  # ones marked instead; a type in use kept on with a line why; a custom type added,
  # edited and deleted, one in use kept with a line why; the add form filled from `?name=`
  # when the name is free and well formed; and the section absent with `workflow_model`
  # off. Not async: a test sets the store's folder in the application's environment,
  # which every test reads.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes}
  alias Apiary.Artifacts.Type
  alias Apiary.Organisations.Workspace
  alias Apiary.Repo

  @moduletag needs: :workflow_model

  setup :register_and_log_in_user

  defp types_path(scope, tail \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/settings/artifact-types" <> tail

  # The status a path answers: the instance's gate answers before the router, and a
  # page's gate raises a 404 exception.
  defp status(conn, path) do
    get(conn, path).status
  rescue
    error -> Plug.Exception.status(error)
  end

  defp show!(scope, names) do
    {1, _rows} =
      Repo.update_all(from(w in Workspace, where: w.id == ^scope.workspace.id),
        set: [shown_standard_types: names]
      )
  end

  defp custom!(scope, attrs) do
    {:ok, type} = Artifacts.create_type(scope, scope.workspace, attrs)
    type
  end

  test "lists the standard types without a menu and the custom types with their menu", ctx do
    type =
      custom!(ctx.scope, %{
        "name" => "bid-set",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    assert has_element?(view, "#settings-tab-artifact_types")

    assert has_element?(
             view,
             "#artifact-types-standard-table #artifact-type-walkthrough",
             "Document"
           )

    assert has_element?(
             view,
             "#artifact-types-standard-table #artifact-type-demo-video",
             "200 MiB"
           )

    refute has_element?(view, "#artifact-types-standard-table [id$=-menu]")
    assert has_element?(view, "#artifact-type-#{type.public_id}", "Structured")
    assert has_element?(view, "#artifact-type-#{type.public_id}-menu")
    refute render(view) =~ "Workflows</th>"
  end

  test "marks the types no workspace can hide Always on, and no other type", ctx do
    always_on = ~w(proposal questions review-comments verdict change-description)
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    for name <- always_on,
        do: assert(has_element?(view, "#artifact-type-#{name}", "Always on"), name)

    for name <- Type.standard_names() -- always_on,
        do: refute(has_element?(view, "#artifact-type-#{name}", "Always on"), name)

    assert render(view) =~
             "Qory Apiary ships these types, and their limits cannot be changed. " <>
               "Forms and the stage editor offer only the types that are on."
  end

  defp stored(scope), do: Repo.get!(Workspace, scope.workspace.id).shown_standard_types

  # The default process with `type` among the outputs of its first stage.
  defp with_type(type) do
    document = Processes.default_document("software")
    [first | rest] = document["stages"]
    first = Map.update!(first, "outputs", &(&1 ++ [%{"type" => type, "required" => true}]))
    %{document | "stages" => [first | rest]}
  end

  defp click_switch(view, name),
    do: view |> element("#artifact-type-#{name}-switch") |> render_click()

  test "shows a switch for every standard type but the three marked Always on", ctx do
    show!(ctx.scope, ["mockup"])
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    assert has_element?(view, "#artifact-types-standard th", "On")

    for name <- ~w(proposal questions verdict),
        do: refute(has_element?(view, "#artifact-type-#{name}-switch"), name)

    assert has_element?(view, ~s(#artifact-type-mockup-switch[aria-checked="true"]))
    assert has_element?(view, ~s(#artifact-type-walkthrough-switch[aria-checked="false"]))

    assert has_element?(
             view,
             ~s(label[for="artifact-type-walkthrough-switch"]),
             "Use walkthrough in this workspace"
           )
  end

  test "a click switches a type off and on, and the page shows what is stored", ctx do
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    click_switch(view, "mockup")

    assert has_element?(view, ~s(#artifact-type-mockup-switch[aria-checked="false"]))
    refute "mockup" in stored(ctx.scope)

    click_switch(view, "mockup")

    assert has_element?(view, ~s(#artifact-type-mockup-switch[aria-checked="true"]))
    assert "mockup" in stored(ctx.scope)
  end

  test "keeps a type in use on with a line why, until a change clears the line", ctx do
    show!(ctx.scope, nil)
    {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type("mockup"))

    {:ok, _trial} =
      Processes.save(ctx.scope, ctx.scope.workspace, with_type("screenshot"), trial: true)

    work_item = work_item_fixture(ctx.scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)

    store =
      Path.join(
        System.tmp_dir!(),
        "apiary-types-test-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, store)

    try do
      {:ok, _version} =
        Artifacts.push({:run, run}, work_item, "walkthrough", [
          %{filename: "notes.md", content_type: "text/markdown", binary: "# Notes"}
        ])
    after
      Application.put_env(:apiary, :artifacts_dir, previous)
      File.rm_rf!(store)
    end

    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    for {name, line} <- [
          {"walkthrough",
           "walkthrough cannot be switched off: work items of this workspace have artifacts of this type."},
          {"mockup", "mockup cannot be switched off: the current process uses it."},
          {"screenshot",
           "screenshot cannot be switched off: a process version in use includes it."}
        ] do
      click_switch(view, name)

      assert has_element?(view, ~s(#artifact-type-switch-refused[role="alert"]), line)
      assert has_element?(view, ~s(#artifact-type-#{name}-switch[aria-checked="true"]))
    end

    assert stored(ctx.scope) == nil

    click_switch(view, "demo-video")

    refute has_element?(view, "#artifact-type-switch-refused")
    assert has_element?(view, ~s(#artifact-type-demo-video-switch[aria-checked="false"]))
  end

  describe "a stale tab that shows a refusal" do
    setup ctx do
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, with_type("mockup"))
      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))
      click_switch(view, "mockup")
      assert has_element?(view, "#artifact-type-switch-refused")
      %{view: view}
    end

    test "shows no old line after a switch of a name that is gone", ctx do
      render_click(ctx.view, "switch", %{"id" => "no-such-type"})

      refute has_element?(ctx.view, "#artifact-type-switch-refused")
    end

    test "shows no old line after a switch by a person who lost the level", ctx do
      show!(ctx.scope, nil)

      {1, _rows} =
        Repo.update_all(
          from(m in Apiary.Organisations.Membership, where: m.id == ^ctx.scope.membership.id),
          set: [level: :member]
        )

      click_switch(ctx.view, "demo-video")

      refute has_element?(ctx.view, "#artifact-type-switch-refused")
      assert stored(ctx.scope) == nil
    end
  end

  test "keeps listing a standard type the workspace hides", ctx do
    show!(ctx.scope, ["mockup"])
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

    for name <- Type.standard_names(),
        do: assert(has_element?(view, "#artifact-type-#{name}"), name)
  end

  test "adds a custom type and shows a refused name as the line to fix", ctx do
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/new"))

    html =
      view
      |> form("#artifact-type-form",
        artifact_type: %{name: "Bid Set", base_view: "document", size_mib: "2", max_files: "3"}
      )
      |> render_submit()

    assert html =~
             "Use 1 to 64 lowercase letters, digits and single hyphens, with a letter first and no hyphen last."

    html =
      view
      |> form("#artifact-type-form",
        artifact_type: %{
          name: "walkthrough",
          base_view: "document",
          size_mib: "2",
          max_files: "3"
        }
      )
      |> render_submit()

    assert html =~ "Choose another name: walkthrough is a standard type."

    view
    |> form("#artifact-type-form",
      artifact_type: %{
        name: "demo-findings",
        base_view: "document",
        size_mib: "2",
        max_files: "3"
      }
    )
    |> render_submit()

    assert_patch(view, types_path(ctx.scope))
    assert render(view) =~ "demo-findings added."
    type = Artifacts.type(ctx.scope.workspace, "demo-findings")
    assert {type.size_limit, type.max_files, type.base_view} == {2 * 1_048_576, 3, :document}
  end

  test "adds a type whose name starts with a letter, and refuses another name with the line",
       ctx do
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/new"))

    submit = fn name ->
      view
      |> form("#artifact-type-form",
        artifact_type: %{name: name, base_view: "document", size_mib: "2", max_files: "1"}
      )
      |> render_submit()
    end

    for name <- ["2fa-check", "a--b", "a-", "a" <> String.duplicate("b", 64)] do
      assert submit.(name) =~
               "Use 1 to 64 lowercase letters, digits and single hyphens, with a letter first and no hyphen last.",
             name

      assert Artifacts.type(ctx.scope.workspace, name) == nil
    end

    submit.("a1")
    assert_patch(view, types_path(ctx.scope))
    assert %Type{} = Artifacts.type(ctx.scope.workspace, "a1")
  end

  test "shows the size line for a size too large to read", ctx do
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/new"))

    view |> form("#artifact-type-form", artifact_type: %{base_view: "file"}) |> render_change()

    for size <- ["1e308", "1048577", "1e400"] do
      html =
        view
        |> form("#artifact-type-form",
          artifact_type: %{name: "big-file", base_view: "file", size_mib: size, max_files: "1"}
        )
        |> render_submit()

      assert html =~ "Set a size limit above 0 and at most 1,024 MiB.", size
    end

    html =
      view |> form("#artifact-type-form", artifact_type: %{base_view: "video"}) |> render_change()

    assert html =~ "All files of one version together. At most 2,048 MiB."

    assert Artifacts.type(ctx.scope.workspace, "big-file") == nil
  end

  test "shows the line for a number too long to read", ctx do
    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/new"))
    digits = String.duplicate("9", 4_000_000)

    html =
      view
      |> form("#artifact-type-form",
        artifact_type: %{name: "big-file", base_view: "file", size_mib: digits, max_files: digits}
      )
      |> render_submit()

    assert html =~ "Set a size limit above 0 and at most"
    assert html =~ "Set most files to a whole number from 1 to 20."
    assert Artifacts.type(ctx.scope.workspace, "big-file") == nil
  end

  test "edits a custom type's limits and schema", ctx do
    type =
      custom!(ctx.scope, %{
        "name" => "bid-set",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/#{type.public_id}/edit"))

    html =
      view
      |> form("#artifact-type-form", artifact_type: %{size_mib: "0.5", json_schema: "not json"})
      |> render_submit()

    assert html =~
             "Paste a JSON Schema: one JSON object of at most 64 KiB that Qory Apiary can build."

    view
    |> form("#artifact-type-form",
      artifact_type: %{size_mib: "0.5", json_schema: ~s({"type":"array"})}
    )
    |> render_submit()

    assert_patch(view, types_path(ctx.scope))
    type = Artifacts.type(ctx.scope.workspace, "bid-set")
    assert {type.size_limit, type.json_schema} == {524_288, %{"type" => "array"}}
  end

  test "deletes a custom type, and keeps one in use with a line why", ctx do
    unused = custom!(ctx.scope, %{"name" => "demo-findings", "base_view" => "document"})
    used = custom!(ctx.scope, %{"name" => "bid-set", "base_view" => "document"})

    work_item = work_item_fixture(ctx.scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)

    store =
      Path.join(
        System.tmp_dir!(),
        "apiary-types-test-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, store)

    try do
      {:ok, _version} =
        Artifacts.push({:run, run}, work_item, "bid-set", [%{filename: "a.md", binary: "# A"}])
    after
      Application.put_env(:apiary, :artifacts_dir, previous)
      File.rm_rf!(store)
    end

    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/#{unused.public_id}/delete"))

    assert has_element?(
             view,
             "#artifact-type-#{unused.public_id}-confirm",
             "Runs and people can no longer store artifacts of this type. You cannot undo this."
           )

    view |> element("#artifact-type-delete") |> render_click()
    assert render(view) =~ "demo-findings deleted."
    assert Artifacts.type(ctx.scope.workspace, "demo-findings") == nil

    {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "/#{used.public_id}/delete"))
    view |> element("#artifact-type-delete") |> render_click()

    assert has_element?(
             view,
             "#artifact-type-in-use",
             "bid-set cannot be deleted: work items of this workspace have artifacts of this type."
           )
  end

  describe "the type that the process marks deliver" do
    @line "#artifact-types-set-by-harness"
    @line_text "Set by the harness. To change it, change the harness, then use Update from harness."

    # The current process version marks `submission` `deliver`.
    setup ctx do
      version = Processes.current(ctx.scope.workspace)

      delivered = [
        %{
          "name" => "submission",
          "base_view" => "structured",
          "deliver" => %{"send" => "end_of_run"}
        }
      ]

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [template: Map.put(version.template || %{}, "artifact_types", delivered)]
        )

      submission =
        Artifacts.type(ctx.scope.workspace, "submission") ||
          custom!(ctx.scope, %{
            "name" => "submission",
            "base_view" => "structured",
            "json_schema" => %{"type" => "object"}
          })

      other =
        custom!(ctx.scope, %{
          "name" => "bid-set",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      %{submission: submission, other: other}
    end

    test "shows the badge, no row menu, and the line with a link to Harness settings", ctx do
      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))
      row = "#artifact-type-#{ctx.submission.public_id}"

      assert has_element?(view, row, "Set by the harness")
      refute has_element?(view, "#{row}-menu")
      refute has_element?(view, "#{row} a", "Edit")
      refute has_element?(view, "#{row} a", "Delete")

      # The other custom type keeps its menu and has no badge.
      assert has_element?(view, "#artifact-type-#{ctx.other.public_id}-menu")
      refute has_element?(view, "#artifact-type-#{ctx.other.public_id}", "Set by the harness")

      text = view |> element(@line) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
      assert String.trim(text) == @line_text

      harness = ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/settings/harness"
      assert has_element?(view, ~s(#{@line} a[href="#{harness}"]), "Update from harness")
    end

    test "goes back to the list from the edit and delete paths, and changes nothing", ctx do
      list = types_path(ctx.scope)

      for tail <- ["edit", "delete"] do
        path = types_path(ctx.scope, "/#{ctx.submission.public_id}/#{tail}")

        assert {:error, {:live_redirect, %{to: ^list}}} = live(ctx.conn, path)
        {:ok, view, _html} = live(ctx.conn, list)
        refute has_element?(view, "#artifact-type-form")
        refute has_element?(view, "#artifact-type-delete")
        assert has_element?(view, @line)
      end

      assert unchanged?(ctx)
    end

    test "refuses a save and a delete sent for the type, with no page that offers them", ctx do
      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))

      render_hook(view, "delete", %{"id" => ctx.submission.public_id})
      assert_patch(view, types_path(ctx.scope))
      assert unchanged?(ctx)
      refute render(view) =~ "That type is no longer here."

      # The type becomes one that the process delivers while its form is open.
      version = Processes.current(ctx.scope.workspace)

      set_template!(version, Map.delete(version.template, "artifact_types"))

      {:ok, view, _html} =
        live(ctx.conn, types_path(ctx.scope, "/#{ctx.submission.public_id}/edit"))

      set_template!(version, version.template)

      view
      |> form("#artifact-type-form",
        artifact_type: %{size_mib: "0.5", json_schema: ~s({"type":"array"})}
      )
      |> render_submit()

      assert_patch(view, types_path(ctx.scope))
      assert unchanged?(ctx)
    end

    defp set_template!(version, template) do
      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [template: template]
        )
    end

    defp unchanged?(ctx) do
      type = Artifacts.type(ctx.scope.workspace, "submission")

      {type.size_limit, type.json_schema} ==
        {ctx.submission.size_limit, ctx.submission.json_schema}
    end

    test "shows no badge and no line where no version sets the type", ctx do
      {1, _rows} =
        Repo.update_all(
          from(v in Processes.Version, where: v.workspace_id == ^ctx.scope.workspace.id),
          set: [template: nil]
        )

      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))
      row = "#artifact-type-#{ctx.submission.public_id}"

      assert has_element?(view, "#{row}-menu")
      refute has_element?(view, row, "Set by the harness")
      refute has_element?(view, "#artifact-types-set-by-harness")
    end
  end

  describe "a custom type that the harness defines with a schema and does not deliver" do
    # The current process version has the entry of `submission`, with its schema and no
    # `deliver`, as Update from harness saves it.
    setup ctx do
      version = Processes.current(ctx.scope.workspace)

      entry = %{
        "name" => "submission",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object", "required" => ["summary"]}
      }

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [template: Map.put(version.template || %{}, "artifact_types", [entry])]
        )

      submission =
        Artifacts.type(ctx.scope.workspace, "submission") ||
          custom!(ctx.scope, %{
            "name" => "submission",
            "base_view" => "structured",
            "json_schema" => %{"type" => "object"}
          })

      %{submission: submission, version: version}
    end

    test "shows Set by the harness with no Edit, and refuses an edit", ctx do
      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope))
      row = "#artifact-type-#{ctx.submission.public_id}"

      assert has_element?(view, row, "Set by the harness")
      refute has_element?(view, "#{row}-menu")
      refute has_element?(view, "#{row} a", "Edit")
      assert has_element?(view, "#artifact-types-set-by-harness")

      assert {:error, :set_by_harness} =
               Artifacts.update_type(ctx.scope, ctx.submission, %{"size_limit" => 1000})
    end

    test "shows one line for two types that the harness sets", ctx do
      findings = %{
        "name" => "findings",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      }

      version = Repo.get!(Processes.Version, ctx.version.id)

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [
            template: Map.update!(version.template, "artifact_types", &(&1 ++ [findings]))
          ]
        )

      other = custom!(ctx.scope, findings)
      {:ok, view, html} = live(ctx.conn, types_path(ctx.scope))

      assert has_element?(
               view,
               "#artifact-type-#{ctx.submission.public_id}",
               "Set by the harness"
             )

      assert has_element?(view, "#artifact-type-#{other.public_id}", "Set by the harness")

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#artifact-types-set-by-harness")
             |> Enum.count() == 1

      assert length(String.split(html, "Set by the harness. To change it")) == 2
    end
  end

  describe "?name=" do
    test "opens the add form with a free, well-formed name filled in", ctx do
      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "?name=demo-findings"))

      assert has_element?(
               view,
               ~s(#artifact-type-form input[name="artifact_type[name]"][value="demo-findings"])
             )
    end

    test "opens the form empty for a malformed name or one a type has", ctx do
      custom!(ctx.scope, %{"name" => "bid-set", "base_view" => "document"})

      for name <- ["Bid Set", "bid-set", "walkthrough", "%3Cb%3E"] do
        {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "?name=#{name}"))
        assert has_element?(view, "#artifact-type-form"), name

        assert has_element?(
                 view,
                 ~s(#artifact-type-form input[name="artifact_type[name]"][value=""])
               ),
               name
      end
    end

    test "opens the form empty for a standard type the workspace hides", ctx do
      show!(ctx.scope, ["mockup"])

      {:ok, view, _html} = live(ctx.conn, types_path(ctx.scope, "?name=walkthrough"))

      assert has_element?(
               view,
               ~s(#artifact-type-form input[name="artifact_type[name]"][value=""])
             )
    end
  end

  test "is not listed or opened for a member", ctx do
    %{user: member} = member_fixture(ctx.scope, :member)
    conn = log_in_user(build_conn(), member)

    {:ok, view, _html} =
      live(conn, ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/settings")

    refute has_element?(view, "#settings-tab-artifact_types")
    assert status(conn, types_path(ctx.scope)) in [302, 404]
  end

  test "says so when the reader's role no longer lets them change types", ctx do
    type = custom!(ctx.scope, %{"name" => "demo-findings", "base_view" => "document"})
    %{user: admin, membership: membership} = member_fixture(ctx.scope, :admin)
    conn = log_in_user(build_conn(), admin)
    {:ok, view, _html} = live(conn, types_path(ctx.scope, "/#{type.public_id}/delete"))

    {:ok, _membership} = Apiary.Organisations.set_member_level(ctx.scope, membership.id, :member)
    view |> element("#artifact-type-delete") |> render_click()

    assert render(view) =~
             "Your level no longer lets you change artifact types."

    assert Artifacts.type(ctx.scope.workspace, "demo-findings")
  end

  test "is open to an admin", ctx do
    %{user: admin} = member_fixture(ctx.scope, :admin)
    {:ok, view, _html} = live(log_in_user(build_conn(), admin), types_path(ctx.scope))
    assert has_element?(view, "#artifact-type-add")
  end
end

defmodule ApiaryWeb.ArtifactLive.TypesWithoutWorkflowModelTest do
  # With `workflow_model` off, Artifact types is not listed and its paths are not found.
  # Not async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  defp status(conn, path) do
    get(conn, path).status
  rescue
    error -> Plug.Exception.status(error)
  end

  @tag with_features: Apiary.Features.all() -- [:workflow_model]
  test "the section is not listed and its paths are not found", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/settings")
    refute has_element?(view, "#settings-tab-artifact_types")

    base = "/#{scope.organisation.slug}/#{scope.workspace.slug}/settings/artifact-types"

    for path <- [base, base <> "/new", base <> "?name=bid-set"] do
      assert status(conn, path) == 404, path
    end
  end
end
