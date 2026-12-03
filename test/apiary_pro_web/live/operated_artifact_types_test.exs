defmodule ApiaryProWeb.OperatedArtifactTypesTest do
  # The line under the Artifact types table for a type that the process marks `deliver`,
  # in a workspace that an operator operates, while
  # `ApiaryPro.Flags.operator_infrastructure?/0` is on: the organisation's owners and admins
  # read to ask the operator, with no link, and the operator's people read the core's line,
  # with Update from harness as a link to Harness settings.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures, only: [join_fixture: 2, member_fixture: 2]
  import ApiaryPro.OperatorsFixtures

  alias Apiary.{Artifacts, Features, Organisations, Processes}
  alias Apiary.Repo
  alias ApiaryPro.Flags

  @moduletag with_features: Features.all()

  @line "#artifact-types-set-by-harness"
  @operator_step "Set by the harness. To change it, ask the operator of this workspace."
  @harness_step "Set by the harness. To change it, change the harness, then use Update from harness."

  # The workspace's process marks the type `submission` `deliver`, and the workspace has
  # that type. The flag is on, so the operator's people change the process and
  # its artifact types there (`ApiaryPro.Flags.operator_infrastructure?/0`).
  setup do
    Flags.put_operator_infrastructure(false)
    operator = operator_fixture()
    operated = operated_fixture(operator.scope, "Acme")
    owner_scope = operated.owner.scope
    version = Processes.current(operated.workspace)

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

    Artifacts.type(operated.workspace, "submission") ||
      Artifacts.create_type(owner_scope, operated.workspace, %{
        "name" => "submission",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    Flags.put_operator_infrastructure(true)
    %{operator: operator, operated: operated}
  end

  defp page(user, operated) do
    conn = log_in_user(build_conn(), user)
    live(conn, ~p"/#{operated.organisation}/#{operated.workspace}/settings/artifact-types")
  end

  test "the organisation's owner reads to ask the operator, with no link", ctx do
    {:ok, view, _html} = page(ctx.operated.owner.user, ctx.operated)

    assert has_element?(view, @line, @operator_step)
    refute has_element?(view, @line, "Update from harness")
    refute has_element?(view, "#{@line} a")
  end

  test "an admin of the organisation reads the same", ctx do
    admin = organisation_member_fixture(ctx.operated, :admin)
    {:ok, view, _html} = page(admin.user, ctx.operated)

    assert has_element?(view, @line, @operator_step)
    refute has_element?(view, "#{@line} a")
  end

  test "the operator's person reads the core's line, with the link", ctx do
    {:ok, view, _html} = page(ctx.operator.user, ctx.operated)

    assert has_element?(view, @line, @harness_step)
    refute has_element?(view, @line, "ask the operator")

    harness = ~p"/#{ctx.operated.organisation}/#{ctx.operated.workspace}/settings/harness"
    assert has_element?(view, ~s(#{@line} a[href="#{harness}"]), "Update from harness")
  end

  test "with the flag off, the organisation's owner reads the core's line", ctx do
    Flags.put_operator_infrastructure(false)
    {:ok, view, _html} = page(ctx.operated.owner.user, ctx.operated)

    assert has_element?(view, @line, @harness_step)
    refute has_element?(view, @line, "ask the operator")
  end

  # A person of the operator, at `operator_level`, made an admin of the organisation.
  defp user_of_operator_person_who_is_org_admin(ctx, operator_level) do
    Flags.put_operator_infrastructure(false)
    %{user: user} = member_fixture(ctx.operator.scope, operator_level)
    %{membership: joined} = join_fixture(ctx.operated.owner.scope, user)
    {:ok, _} = Organisations.set_member_level(ctx.operated.owner.scope, joined.id, :admin)
    Flags.put_operator_infrastructure(true)
    user
  end

  test "a person who is an admin of both reads to ask the operator, as their levels tie", ctx do
    user = user_of_operator_person_who_is_org_admin(ctx, :admin)
    {:ok, view, _html} = page(user, ctx.operated)

    assert has_element?(view, @line, @operator_step)
    refute has_element?(view, "#{@line} a")
  end

  test "an owner of the operator who is an admin of the organisation reads the link", ctx do
    user = user_of_operator_person_who_is_org_admin(ctx, :owner)
    {:ok, view, _html} = page(user, ctx.operated)

    assert has_element?(view, @line, @harness_step)
    refute has_element?(view, @line, "ask the operator")
  end
end
