defmodule ApiaryPro.MemberVariablesTest do
  # A person's set and unset under their member key at an organisation, whose variables
  # and secrets the edition keeps (`ApiaryPro.Edition`, `organisation_variables/2`,
  # `organisation_secrets/2`), and the key of a suspended account (`ApiaryPro.Suspensions`).
  # The route and the workspace's and target's writes are
  # `ApiaryWeb.Contract.MemberVariablesControllerTest`'s.
  # Not async: the instance's features are the node's, and its tests write through the
  # suite's instance organisation, whose row and owners they lock.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import ApiaryPro.OperatorsFixtures

  alias Apiary.{DiagnosticsSchema, Features, Repo, Secrets}
  alias Apiary.Audit.Entry
  alias ApiaryPro.{OrganisationVariables, Suspensions}
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag with_features: Features.all()
  # The organisation's variables need `secrets`: they run only where both are on.
  @moduletag needs: :organisation_variables

  @secret_value "s3cr3t-example-value"

  setup do
    %{scope: owner} = sign_up_fixture()
    %{access_key: key, secret: seed} = login_key_fixture(owner)
    %{owner: owner, key: key, seed: seed, query: "scope=" <> owner.organisation.slug}
  end

  # The second of the test's first request, then a second earlier for each request after
  # it, whatever the clock does, so two requests alike are signed apart.
  defp time do
    start = Process.get(:request_start) || SignedRequest.now()
    step = Process.get(:request_step, 0)
    Process.put(:request_start, start)
    Process.put(:request_step, step + 1)
    (start - step) |> DateTime.from_unix!() |> DateTime.to_iso8601()
  end

  defp set(ctx, name, secret?, value) do
    body = %{"version" => 1, "time" => time(), "secret" => secret?, "value" => value}
    post_as(ctx, "/v1/variables/" <> name, body)
  end

  defp unset(ctx, name),
    do: post_as(ctx, "/v1/variables/" <> name <> "/unset", %{"version" => 1, "time" => time()})

  defp post_as(ctx, path, body) do
    signed_post(build_conn(), ctx.key.key_id, ctx.seed, body,
      target: path <> "?" <> ctx.query,
      content_type: "application/json"
    )
  end

  defp done!(conn) do
    assert conn.status == 204, conn.resp_body
    assert signed_answer?(conn)
  end

  defp refusal!(conn, status) do
    assert conn.status == status, conn.resp_body
    body = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variables_refusal(), body) == :ok
    body
  end

  defp variable(owner, name) do
    {:ok, variables} = OrganisationVariables.list(owner)
    Enum.find(variables, &(&1.name == name))
  end

  defp secret(owner, name) do
    {:ok, secrets} = Secrets.list_organisation_secrets(owner)
    Enum.find(secrets, &(&1.name == name))
  end

  defp actors(subject_id) do
    Repo.all(
      from e in Entry,
        where: e.subject_id == ^subject_id,
        order_by: e.inserted_at,
        select: {e.action, e.actor_kind, e.actor_id}
    )
  end

  test "a variable of the organisation is set, changed and unset, as the person", ctx do
    person = ctx.owner.user.id

    done!(set(ctx, "REGION", false, "eu-west-1"))
    assert %{id: id, value: "eu-west-1", updated_by_id: ^person} = variable(ctx.owner, "REGION")

    done!(set(ctx, "region", false, "us-east-1"))
    assert %{id: ^id, value: "us-east-1"} = variable(ctx.owner, "REGION")

    done!(unset(ctx, "REGION"))
    assert variable(ctx.owner, "REGION") == nil
    assert refusal!(unset(ctx, "REGION"), 404) == %{"error" => "not_found"}

    edit = "organisation_variable.edit"

    assert [{^edit, :person, ^person}, {^edit, :person, ^person}, {^edit, :person, ^person}] =
             actors(id)
  end

  test "a secret of the organisation is set, given a new value and unset, as the person",
       ctx do
    person = ctx.owner.user.id

    done!(set(ctx, "SITE_TOKEN", true, @secret_value))

    assert %{id: id, values: [%{value_id: nil}], package_source: nil, updated_by_id: ^person} =
             secret(ctx.owner, "SITE_TOKEN")

    done!(set(ctx, "SITE_TOKEN", true, "an0ther-example-value"))
    done!(unset(ctx, "site_token"))
    assert secret(ctx.owner, "SITE_TOKEN") == nil

    write = "secret.write"

    assert [{^write, :person, ^person}, {^write, :person, ^person}, {^write, :person, ^person}] =
             actors(id)
  end

  test "a name the organisation sets as the other kind is refused on the name", ctx do
    done!(set(ctx, "SITE_TOKEN", true, @secret_value))

    conn = set(ctx, "SITE_TOKEN", false, "plain")
    assert %{"error" => "not_saved", "field" => "name"} = refusal!(conn, 422)
    refute conn.resp_body =~ "plain"
    assert variable(ctx.owner, "SITE_TOKEN") == nil
  end

  test "a member who may not edit the organisation's variables is forbidden", ctx do
    %{scope: member} = member_fixture(ctx.owner, :member)
    %{access_key: key, secret: seed} = login_key_fixture(member)
    ctx = %{ctx | key: key, seed: seed}

    assert refusal!(set(ctx, "REGION", false, "eu"), 403) == %{"error" => "forbidden"}
    assert variable(ctx.owner, "REGION") == nil
  end

  test "a suspended account's key is refused, and the person logs in again once it is activated",
       ctx do
    admin = instance_admin_fixture().instance_scope
    {:ok, _} = Suspensions.suspend_account(admin, ctx.owner.user.id)

    conn = set(ctx, "REGION", false, "eu")
    assert conn.status == 401
    assert unsigned_answer?(conn)

    {:ok, _} = Suspensions.activate_account(admin, ctx.owner.user.id)
    assert set(ctx, "REGION", false, "eu").status == 401
    %{access_key: key, secret: seed} = login_key_fixture(ctx.owner)
    done!(set(%{ctx | key: key, seed: seed}, "REGION", false, "eu"))
  end
end
