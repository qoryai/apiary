defmodule Apiary.ModelChoicesTest do
  # The model choice at six levels: what each write stores and leaves in the trail, who
  # may write where, every refusal of a save, and what resolves for a run. The resolution
  # itself is `test/apiary/model_choices/resolution_test.exs`.
  use Apiary.DataCase, async: true

  import Apiary.ConnectionsFixtures
  import Apiary.ModelChoicesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Connections, Deletion, ModelChoices, Policy}
  alias Apiary.Audit.Entry
  alias Apiary.Kinds.{Providers, Runtimes}
  alias Apiary.ModelChoices.{ModelChoice, Resolution}
  alias Apiary.Organisations.Workspace

  @moduletag needs: :factory

  # The catalogue's runtime, read from the list rather than named here.
  @runtime hd(Apiary.Kinds.Runtimes.list()).name

  @key "sk-choice-test-0123456789"
  @model "claude-sonnet-5-5"
  @fallback_provider_gone "Choose another provider for this fallback: its provider no " <>
                            "longer exists in this organisation."

  setup do
    %{scope: scope} = sign_up_fixture()

    {:ok, provider} =
      Connections.create_provider(scope, %{
        provider: "anthropic",
        keys: [%{value_id: "main", value: @key}, %{value_id: "spare", value: "sk-spare"}]
      })

    %{scope: scope, provider: provider, target: target!(scope, "acme/shop")}
  end

  # A choice that every level takes: at levels 4 to 6 a save needs every tier.
  defp attrs(provider, more \\ %{}),
    do:
      Map.merge(
        %{
          provider: provider.public_id,
          model: @model,
          effort: "high",
          tiers: every_tier(@model)
        },
        more
      )

  # A later list of Anthropic's models, with Claude Opus 9 alone.
  defp store_opus_9!(effort),
    do:
      store_models!("anthropic", "claude-opus", [
        {"claude-opus-9", "Claude Opus 9", "2027-01-01", effort}
      ])

  defp trail(id),
    do:
      Repo.all(
        from e in Entry,
          where: e.subject_id == ^id,
          order_by: [asc: e.inserted_at, asc: e.id]
      )

  defp errors(result) do
    assert {:error, %Ecto.Changeset{} = changeset} = result
    errors_on(changeset)
  end

  defp second_workspace(scope), do: workspace_fixture(scope.organisation, "Other site")

  describe "a write at each place" do
    test "stores one choice at each of the five places", ctx do
      %{scope: scope, provider: provider, target: target} = ctx

      places = [
        {:organisation, 6, :"provider.write"},
        {:workspace, 5, :"model_choice.write"},
        {{:workspace, "hello"}, 4, :"model_choice.write"},
        {target, 3, :"model_choice.write"},
        {{target, "hello"}, 2, :"model_choice.write"}
      ]

      for {place, level, action} <- places do
        assert {:ok, %ModelChoice{} = choice} =
                 ModelChoices.put_choice(scope, place, attrs(provider))

        assert ModelChoice.level(choice) == level
        assert choice.connection_id == provider.id
        assert {choice.model_id, choice.effort} == {@model, "high"}
        assert choice.chain == "organisation"
        refute choice.locked

        assert [entry] = trail(choice.id)
        assert entry.action == to_string(action)
        assert entry.subject_kind == "model_choice"
        assert entry.details["change"] == "choice_set"
        assert entry.details["level"] == level
        assert entry.after["provider"] == provider.public_id
        refute Map.has_key?(entry.after, "key")
        assert entry.before == nil
        refute inspect(entry, limit: :infinity) =~ @key
      end

      assert Repo.aggregate(ModelChoice, :count) == 5
      assert {:ok, choices} = ModelChoices.list_choices(scope)
      assert length(choices) == 5
    end

    test "names the place in the entry", %{scope: scope, provider: provider, target: target} do
      {:ok, workspace_choice} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      {:ok, workflow_choice} = ModelChoices.put_choice(scope, {target, "hello"}, attrs(provider))
      {:ok, default} = ModelChoices.put_choice(scope, :organisation, attrs(provider))

      assert [%{details: %{"name" => name}}] = trail(workspace_choice.id)
      assert name == scope.workspace.name

      assert [%{details: details}] = trail(workflow_choice.id)
      assert details["name"] == "github.example/acme/shop"
      assert details["workflow"] == "hello"
      assert details["target_id"] == target.id

      assert [%{details: %{"name" => org_name}}] = trail(default.id)
      assert org_name == scope.organisation.name
    end

    test "changes the choice it has, with what it was and what it is", ctx do
      %{scope: scope, provider: provider} = ctx
      {:ok, first} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert {:ok, changed} =
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{effort: "low"}))

      assert changed.id == first.id
      assert changed.effort == "low"
      assert Repo.aggregate(ModelChoice, :count) == 1

      assert [_set, entry] = trail(first.id)
      assert entry.details["change"] == "choice_changed"
      assert entry.before["effort"] == "high"
      assert entry.after["effort"] == "low"
    end

    test "leaves no entry for a save that changes nothing", ctx do
      %{scope: scope, provider: provider} = ctx
      {:ok, first} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert {:ok, same} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert same.id == first.id
      assert length(trail(first.id)) == 1
    end

    test "replaces what the place had, a field left out is cleared", ctx do
      %{scope: scope, provider: provider} = ctx
      {:ok, _first} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert {:ok, choice} =
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: provider.public_id,
                 tiers: every_tier(@model)
               })

      assert {choice.model_id, choice.effort} == {nil, nil}
    end

    test "stores a tier map beside the provider", %{scope: scope, provider: provider} do
      [first | rest] = Resolution.tiers()

      tiers =
        Map.merge(every_tier("claude-opus-5-5"), %{
          first => "claude-haiku-5-5",
          hd(rest) => %{"model" => @model, "effort" => "low"}
        })

      assert {:ok, with_provider} =
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: tiers}))

      # A tier given as a model id alone is stored as an object of that model.
      stored = Map.put(tiers, first, %{"model" => "claude-haiku-5-5"})
      assert with_provider.tiers == stored
    end

    test "takes the params of a form, under string keys", %{scope: scope, provider: provider} do
      assert {:ok, choice} =
               ModelChoices.put_choice(scope, :workspace, %{
                 "provider" => provider.public_id,
                 "model" => @model,
                 "effort" => "",
                 "tiers" => every_tier(@model)
               })

      assert {choice.effort, choice.tiers} == {nil, every_tier(@model)}
    end

    test "removes a choice, and finds none to remove twice", %{scope: scope, provider: provider} do
      {:ok, choice} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert {:ok, %ModelChoice{id: id}} = ModelChoices.delete_choice(scope, :workspace)
      assert id == choice.id
      refute Repo.get(ModelChoice, id)
      assert ModelChoices.delete_choice(scope, :workspace) == {:error, :not_found}

      assert [_set, entry] = trail(id)
      assert entry.details["change"] == "choice_removed"
      assert entry.before["model"] == @model
    end

    test "refuses a workflow that is no workflow name, and a workflow at the default", ctx do
      %{scope: scope, provider: provider} = ctx

      for name <- ["Hello", "hello_world", "-hello", "", "a" <> String.duplicate("b", 55)] do
        assert ModelChoices.put_choice(scope, {:workspace, name}, attrs(provider)) ==
                 {:error, :not_found}
      end

      assert ModelChoices.put_choice(scope, {:organisation, "hello"}, attrs(provider)) ==
               {:error, :not_found}

      assert Repo.aggregate(ModelChoice, :count) == 0

      longest = "a" <> String.duplicate("b", 54)

      assert {:ok, %ModelChoice{workflow: ^longest}} =
               ModelChoices.put_choice(scope, {:workspace, longest}, attrs(provider))
    end
  end

  describe "a lock" do
    test "is set with the save at levels 4 and 5, kept by a later save, and removed", ctx do
      %{scope: scope, provider: provider} = ctx

      for place <- [:workspace, {:workspace, "hello"}] do
        assert {:ok, %{locked: true} = locked} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{locked: true}))

        assert {:ok, %{locked: true}} = ModelChoices.put_choice(scope, place, attrs(provider))

        assert {:ok, %{locked: false}} = ModelChoices.unlock_choice(scope, place)
        assert {:ok, %{locked: false}} = ModelChoices.unlock_choice(scope, place)
        assert {:ok, %{locked: true}} = ModelChoices.lock_choice(scope, place)

        changes = Enum.map(trail(locked.id), & &1.details["change"])
        assert changes == ["choice_set", "choice_unlocked", "choice_locked"]
      end
    end

    test "is not for the other levels", %{scope: scope, provider: provider, target: target} do
      for place <- [:organisation, target, {target, "hello"}] do
        assert {:ok, %{locked: false}} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{locked: true}))

        assert ModelChoices.lock_choice(scope, place) == {:error, :not_found}
      end
    end

    test "needs a choice to lock", %{scope: scope} do
      assert ModelChoices.lock_choice(scope, :workspace) == {:error, :not_found}
    end
  end

  describe "who may write" do
    test "an owner and an admin write at every place, a member at none", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      %{scope: admin} = member_fixture(scope, :admin)
      %{scope: member} = member_fixture(scope)
      places = [:organisation, :workspace, {:workspace, "hello"}, target, {target, "hello"}]

      for place <- places do
        assert {:error, :forbidden} = ModelChoices.put_choice(member, place, attrs(provider))
        assert {:ok, _} = ModelChoices.put_choice(admin, place, attrs(provider))
        assert {:ok, _} = ModelChoices.put_choice(scope, place, attrs(provider, %{effort: "low"}))
        assert {:error, :forbidden} = ModelChoices.delete_choice(member, place)
      end

      assert {:error, :forbidden} = ModelChoices.lock_choice(member, :workspace)
      assert Repo.aggregate(ModelChoice, :count) == 5
    end

    test "a member reads the choices and what they resolve to", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      %{scope: member} = member_fixture(scope)
      {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert {:ok, [%ModelChoice{}]} = ModelChoices.list_choices(member)
      assert {:ok, {:ok, %Resolution{}}} = ModelChoices.resolve(member, target, "hello")
    end

    test "a target of another workspace is not found", ctx do
      %{scope: scope, provider: provider} = ctx
      other = second_workspace(scope)

      stranger =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: other.id,
          system: "github.example",
          path: "acme/other",
          first_seen_at: DateTime.utc_now()
        })

      assert ModelChoices.put_choice(scope, stranger, attrs(provider)) == {:error, :not_found}
      assert ModelChoices.resolve(scope, stranger, "hello") == {:error, :not_found}
    end

    test "any chain but the organisation's is refused, and the organisation's is kept", ctx do
      %{scope: scope, provider: provider} = ctx
      {:ok, kept} = ModelChoices.put_choice(scope, :organisation, attrs(provider))

      for chain <- ["operator", "other"] do
        assert Connections.create_provider(scope, %{
                 provider: "anthropic",
                 chain: chain,
                 keys: [%{value_id: "main", value: @key}]
               }) == {:error, :forbidden}

        assert Connections.list_providers(scope, chain) == {:error, :not_found}
        assert Connections.get_provider(scope, provider.public_id, chain) == {:error, :not_found}

        assert ModelChoices.put_choice(scope, :organisation, attrs(provider), chain) ==
                 {:error, :not_found}

        assert ModelChoices.delete_choice(scope, :organisation, chain) == {:error, :not_found}
        assert ModelChoices.list_choices(scope, chain) == {:error, :not_found}
      end

      assert {:ok, [%ModelChoice{id: id}]} = ModelChoices.list_choices(scope)
      assert id == kept.id
      assert {:ok, [_provider]} = Connections.list_providers(scope)
    end

    test "a provider of another organisation is invalid", ctx do
      %{scope: scope} = ctx
      %{scope: foreign} = sign_up_fixture()

      {:ok, theirs} =
        Connections.create_provider(foreign, %{
          provider: "anthropic",
          keys: [%{value_id: "main", value: "x"}]
        })

      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: theirs.public_id,
                 tiers: every_tier(theirs)
               })
             ) ==
               %{provider: ["is invalid"]}

      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: "con_nothing",
                 tiers: every_tier(@model)
               })
             ) ==
               %{provider: ["is invalid"]}
    end
  end

  describe "a save is refused" do
    test "for a provider that does not apply to the workspace (T19)", ctx do
      %{scope: scope} = ctx
      other = second_workspace(scope)

      {:ok, elsewhere} =
        Connections.create_provider(scope, %{
          provider: "deepseek",
          applies_to: "selected",
          workspace_ids: [other.id],
          keys: [%{value_id: "main", value: "x"}]
        })

      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: elsewhere.public_id,
                 tiers: every_tier(elsewhere)
               })
             ) ==
               %{provider: ["Choose another provider: DeepSeek is not used in this workspace."]}

      # The organisation's default has no workspace to apply to.
      assert {:ok, _} =
               ModelChoices.put_choice(scope, :organisation, %{
                 provider: elsewhere.public_id,
                 tiers: every_tier(elsewhere)
               })

      assert {:ok, _} =
               ModelChoices.put_choice(second_scope(scope, other), :workspace, %{
                 provider: elsewhere.public_id,
                 tiers: every_tier(elsewhere)
               })
    end

    test "at the organisation's default, for a provider whose keys are a workspace's secret",
         ctx do
      %{scope: scope, provider: shared} = ctx

      {:ok, workspace_only} =
        Connections.create_provider(
          scope,
          %{provider: "deepseek", keys: [%{value_id: "main", value: "x"}]},
          :workspace
        )

      assert errors(
               ModelChoices.put_choice(scope, :organisation, %{
                 provider: workspace_only.public_id,
                 tiers: every_tier(workspace_only)
               })
             ) ==
               %{
                 provider: [
                   "To share this provider, add it again with “Available to every workspace in #{scope.organisation.name}” on. Its key is a secret of #{scope.workspace.name}."
                 ]
               }

      assert {:ok, []} = ModelChoices.list_choices(scope)

      # The workspace's choice may name it, and the default a provider of the
      # organisation's secret.
      assert {:ok, _} =
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: workspace_only.public_id,
                 tiers: every_tier(workspace_only)
               })

      assert {:ok, _} =
               ModelChoices.put_choice(scope, :organisation, %{
                 provider: shared.public_id,
                 tiers: every_tier(shared)
               })
    end

    test "for a provider whose key the runtime has no variable for (T21)" do
      {:ok, runtime} = Runtimes.fetch(@runtime)
      {:ok, anthropic} = Providers.fetch("anthropic")
      auth = %{"scheme" => "basic", "username" => "runner"}
      basic = %{anthropic | apis: Enum.map(anthropic.apis, &%{&1 | "auth" => auth})}

      assert {:error, {message, bindings}} = ModelChoices.serves(basic, runtime, "Team models")

      assert message ==
               "Choose another provider for %{runtime}. %{runtime} has no environment variable for %{provider}'s key with the same authentication."

      assert bindings == [runtime: runtime.title, provider: "Team models"]
    end

    test "for a provider of a bearer key, which the runtime reads from its variable", %{
      scope: scope
    } do
      {:ok, router} =
        Connections.create_provider(scope, %{
          provider: "openrouter",
          keys: [%{value_id: "main", value: "x"}]
        })

      assert {:ok, _choice} =
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: router.public_id,
                 tiers: every_tier(router)
               })
    end

    test "for a provider that serves no format the runtime sends (T20)" do
      {:ok, runtime} = Runtimes.fetch(@runtime)
      {:ok, anthropic} = Providers.fetch("anthropic")

      other_format = %{
        anthropic
        | apis: Enum.map(anthropic.apis, &%{&1 | "format" => "openai-chat"})
      }

      assert {:error, {message, bindings}} =
               ModelChoices.serves(other_format, runtime, "Team models")

      assert message ==
               "Choose another provider for %{runtime}. %{provider} serves no request format that %{runtime} sends."

      assert bindings == [runtime: runtime.title, provider: "Team models"]
      assert ModelChoices.serves(anthropic, runtime) == :ok
    end

    test "for an effort the model has not, of the description or any other id (T23, T24)",
         ctx do
      %{scope: scope, provider: provider} = ctx

      assert errors(
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{effort: "turbo"}))
             ) ==
               %{
                 effort: [
                   "Choose one of #{@model}'s effort values: low, medium, high, xhigh, max."
                 ]
               }

      assert errors(
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{model: "acme-large"}))
             ) ==
               %{
                 effort: [
                   "Leave the effort empty: acme-large has no effort values to choose from."
                 ]
               }

      # A model the description does not list is taken by its id, with no effort.
      assert {:ok, %ModelChoice{model_id: "acme-large", effort: nil}} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{model: "acme-large", effort: nil})
               )
    end

    test "for a tier that is not light, balanced or thinking (T15), or a tier effort its model has not",
         ctx do
      %{scope: scope, provider: provider} = ctx
      [_light, middle, _thinking] = Resolution.tiers()

      assert errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{tiers: %{"huge" => @model}})
               )
             ) ==
               %{tiers: ["Use light, balanced or thinking: huge is not a tier."]}

      # `fast` is the earlier name of the tier `balanced`, and is no tier now.
      assert errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{tiers: %{"fast" => @model}})
               )
             ) ==
               %{tiers: ["Use light, balanced or thinking: fast is not a tier."]}

      assert errors(
               ModelChoices.put_choice(
                 scope,
                 ctx.target,
                 attrs(provider, %{
                   tiers: %{middle => %{"model" => "claude-haiku-4-5", "effort" => "low"}}
                 })
               )
             ) == %{
               tiers: [
                 "Leave the effort empty: claude-haiku-4-5 has no effort values to choose from."
               ]
             }

      assert errors(
               ModelChoices.put_choice(
                 scope,
                 ctx.target,
                 attrs(provider, %{tiers: %{middle => %{"model" => @model, "effort" => "nope"}}})
               )
             ) == %{
               tiers: ["Choose one of #{@model}'s effort values: low, medium, high, xhigh, max."]
             }

      # A model of the model list alone is taken, with an effort where it has one.
      assert {:ok, %ModelChoice{tiers: tiers}} =
               ModelChoices.put_choice(
                 scope,
                 ctx.target,
                 attrs(provider, %{
                   tiers: %{middle => %{"model" => "claude-opus-4-8", "effort" => "low"}}
                 })
               )

      assert tiers == %{middle => %{"model" => "claude-opus-4-8", "effort" => "low"}}
    end

    test "for a model id, an effort or a tier entry that breaks its rule (T13, T14)", ctx do
      %{scope: scope, provider: provider} = ctx

      model_rule =
        "Use 1 to 200 ASCII letters, digits and punctuation with no space, starting with a letter or a digit."

      effort_rule =
        "Use 1 to 32 lower-case letters, digits and hyphens, starting with a letter, such as high."

      for {more, field, message} <- [
            {%{model: " m"}, :model, model_rule},
            {%{model: String.duplicate("m", 201)}, :model, model_rule},
            {%{effort: "High"}, :effort, effort_rule},
            {%{effort: String.duplicate("e", 33)}, :effort, effort_rule},
            {%{tiers: %{"balanced" => "a b"}}, :tiers, model_rule},
            {%{tiers: %{"balanced" => %{"effort" => "low"}}}, :tiers, model_rule},
            {%{tiers: %{"balanced" => %{"model" => "m", "effort" => "High"}}}, :tiers,
             effort_rule},
            {%{tiers: %{"balanced" => %{"model" => "m", "other" => "x"}}}, :tiers, model_rule}
          ] do
        assert message in Map.fetch!(
                 errors(ModelChoices.put_choice(scope, :workspace, attrs(provider, more))),
                 field
               ),
               inspect(more)
      end
    end

    test "for a model without a provider, an effort without a model, or nothing", ctx do
      %{scope: scope, provider: provider} = ctx

      assert %{provider: ["can't be blank"]} =
               errors(ModelChoices.put_choice(scope, :workspace, %{model: @model}))

      assert %{provider: ["can't be blank"]} =
               errors(ModelChoices.put_choice(scope, :workspace, %{}))

      assert %{model: ["can't be blank"]} =
               errors(
                 ModelChoices.put_choice(scope, :workspace, %{
                   provider: provider.public_id,
                   effort: "low"
                 })
               )

      assert Repo.aggregate(ModelChoice, :count) == 0
    end
  end

  describe "the tiers" do
    test "are named Thinking, Balanced and Light, in the order the Model page design shows them" do
      assert Enum.map(Enum.reverse(Resolution.tiers()), &ModelChoices.tier_name/1) ==
               ~w(Thinking Balanced Light)
    end

    test "need a provider at every level", %{scope: scope, target: target} do
      for place <- [:organisation, :workspace, {:workspace, "hello"}, target, {target, "hello"}] do
        assert %{provider: ["can't be blank"]} =
                 errors(ModelChoices.put_choice(scope, place, %{tiers: every_tier(@model)}))
      end

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "are all needed at levels 4, 5 and 6: the first missing one is refused", ctx do
      %{scope: scope, provider: provider} = ctx
      # The Model page design shows the tiers from the last of `Resolution.tiers/0` to the
      # first, and the error names the first missing tier in that order, by its page name.
      [light, middle, thinking] = Resolution.tiers()

      for place <- [:organisation, :workspace, {:workspace, "hello"}] do
        two = Map.delete(every_tier(@model), middle)

        assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: two}))) ==
                 %{tiers: ["Choose a model for each tier: Balanced has none."]}

        for none <- [%{}, nil] do
          assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: none}))) ==
                   %{tiers: ["Choose a model for each tier: Thinking has none."]}
        end

        assert errors(ModelChoices.put_choice(scope, place, Map.delete(attrs(provider), :tiers))) ==
                 %{tiers: ["Choose a model for each tier: Thinking has none."]}

        one = Map.take(every_tier(@model), [light])

        assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: one}))) ==
                 %{tiers: ["Choose a model for each tier: Thinking has none."]}

        assert {:ok, %ModelChoice{tiers: tiers}} =
                 ModelChoices.put_choice(scope, place, attrs(provider))

        assert Enum.sort(Map.keys(tiers)) == Enum.sort([light, middle, thinking])
      end
    end

    test "leave out a tier with a blank model, and a blank effort, as a form posts them", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      [light, middle, _thinking] = Resolution.tiers()
      blank = %{"model" => "", "effort" => ""}

      for place <- [:organisation, :workspace, {:workspace, "hello"}] do
        posted = Map.put(every_tier(@model), middle, blank)

        assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: posted}))) ==
                 %{tiers: ["Choose a model for each tier: Balanced has none."]}

        all_blank = Map.new(Resolution.tiers(), &{&1, blank})

        assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: all_blank}))) ==
                 %{tiers: ["Choose a model for each tier: Thinking has none."]}

        # A tier with a model and a blank effort is saved with no effort.
        posted = Map.put(every_tier(@model), light, %{"model" => @model, "effort" => ""})

        assert {:ok, %ModelChoice{tiers: tiers}} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: posted}))

        assert tiers[light] == %{"model" => @model}
      end

      # At level 3 every tier may be blank: the choice has no tiers.
      all_blank = Map.new(Resolution.tiers(), &{&1, blank})

      assert {:ok, %ModelChoice{tiers: nil}} =
               ModelChoices.put_choice(scope, target, attrs(provider, %{tiers: all_blank}))
    end

    test "may be some or none at levels 2 and 3", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      [first | _rest] = Resolution.tiers()

      for place <- [target, {target, "hello"}] do
        assert {:ok, %ModelChoice{tiers: nil}} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: nil}))

        one = Map.take(every_tier(@model), [first])

        assert {:ok, %ModelChoice{tiers: ^one}} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: one}))
      end
    end

    test "are refused for a model of another provider", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      [first, second | _rest] = Resolution.tiers()

      for {place, model} <- [
            {:workspace, "deepseek-flash"},
            {target, "anthropic/claude-opus-5.5"},
            {{target, "hello"}, "acme-small"}
          ] do
        mixed = Map.put(every_tier(@model), second, model)

        assert errors(ModelChoices.put_choice(scope, place, attrs(provider, %{tiers: mixed}))) ==
                 %{
                   tiers: [
                     "Choose models of Anthropic API key: #{model} is not one of its models."
                   ]
                 }
      end

      # The first refused tier's model is named, in the order the Model page design shows
      # the tiers: `second` comes before `first`.
      both =
        Map.merge(every_tier(@model), %{first => "deepseek-flash", second => "acme-small"})

      assert errors(ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: both}))) ==
               %{
                 tiers: [
                   "Choose models of Anthropic API key: acme-small is not one of its models."
                 ]
               }

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "name the first refused tier, or its model, in the Model page design's order",
         ctx do
      %{scope: scope, provider: provider} = ctx
      [light, _middle, thinking] = Resolution.tiers()

      # A model of another provider on the first and the last tier of `Resolution.tiers/0`.
      wrong =
        Map.merge(every_tier(@model), %{light => "deepseek-flash", thinking => "acme-small"})

      assert errors(ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: wrong}))) ==
               %{
                 tiers: [
                   "Choose models of Anthropic API key: acme-small is not one of its models."
                 ]
               }

      # The same two tiers missing: the refusal names the same tier.
      missing = Map.drop(every_tier(@model), [light, thinking])

      assert errors(
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: missing}))
             ) == %{tiers: ["Choose a model for each tier: Thinking has none."]}

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "take a model of OpenRouter's model list that its description lacks, with its effort",
         ctx do
      %{scope: scope} = ctx

      {:ok, router} =
        Connections.create_provider(scope, %{
          provider: "openrouter",
          keys: [%{value_id: "main", value: "x"}]
        })

      gemini = "google/gemini-3.1-pro-preview"
      refute gemini in Enum.map(Connections.provider_models(router), & &1["id"])
      assert %{^gemini => ["low" | _]} = ModelChoices.resolution_provider(router).listed

      assert {:ok, %ModelChoice{tiers: tiers}} =
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: router.public_id,
                 tiers: every_tier(gemini, "high")
               })

      assert tiers == every_tier(gemini, "high")

      # A model of neither list, and an effort the model lacks, are refused.
      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: router.public_id,
                 tiers: every_tier("google/gemini-0-none")
               })
             ) == %{
               tiers: [
                 "Choose models of #{router.name}: google/gemini-0-none is not one of its models."
               ]
             }

      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: router.public_id,
                 tiers: every_tier(gemini, "max")
               })
             ) == %{
               tiers: ["Choose one of #{gemini}'s effort values: low, medium, high."]
             }
    end

    test "take the newest model of a family, which each run resolves", ctx do
      %{scope: scope, provider: provider} = ctx
      tiers = every_family("claude-opus", "high")

      assert {:ok, %ModelChoice{tiers: ^tiers}} =
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: tiers}))

      assert {:ok, {:ok, %Resolution{} = resolution}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      assert %{model_id: "claude-opus-" <> _version = newest, effort: "high"} = resolution
      assert resolution.tiers == every_tier(newest, "high")

      # A newer model: the same choice runs on it.
      store_opus_9!(["low", "medium"])

      assert {:ok, {:ok, %Resolution{model_id: "claude-opus-9", effort: "medium"}}} =
               ModelChoices.resolve(scope, :workspace, "hello")
    end

    test "show as chosen in the set-up by the newest model of the thinking tier's family", ctx do
      %{scope: scope, provider: provider} = ctx

      shown = fn tiers, model ->
        attrs = attrs(provider, %{tiers: tiers, model: model, effort: nil})
        {:ok, choice} = ModelChoices.put_choice(scope, :workspace, attrs)
        ModelChoices.shown_model(provider, choice)
      end

      assert shown.(every_family("claude-opus"), nil) == "Claude Opus (latest)"
      assert shown.(every_tier("claude-opus-4-8"), nil) == "Claude Opus 4.8"
    end

    test "are refused for a family the model list never had, and for a family beside a model",
         ctx do
      %{scope: scope, provider: provider, target: target} = ctx

      put = fn entry ->
        attrs = attrs(provider, %{tiers: %{"thinking" => entry}})
        errors(ModelChoices.put_choice(scope, target, attrs))
      end

      assert put.(%{"family" => "gpt-sol"}) == %{
               tiers: ["Choose models of Anthropic API key: gpt-sol is not one of its models."]
             }

      for entry <- [
            %{"family" => "claude-opus", "model" => @model},
            %{"family" => "Claude Opus"},
            %{"family" => 1}
          ] do
        assert %{tiers: ["Use 1 to 200 ASCII letters" <> _rest]} = put.(entry)
      end

      # The newest model's effort values are the ones to choose from.
      store_opus_9!(["low", "medium"])

      assert put.(%{"family" => "claude-opus", "effort" => "max"}) == %{
               tiers: ["Choose one of Claude Opus (latest)'s effort values: low, medium."]
             }

      # A family whose newest model has no effort values.
      store_opus_9!([])

      assert put.(%{"family" => "claude-opus", "effort" => "low"}) == %{
               tiers: [
                 "Leave the effort empty: Claude Opus (latest) has no effort values to choose from."
               ]
             }

      # An exact model by its id, as before.
      assert put.(%{"model" => "claude-opus-9", "effort" => "low"}) == %{
               tiers: [
                 "Leave the effort empty: claude-opus-9 has no effort values to choose from."
               ]
             }
    end

    test "of a model that left the model list still save and resolve", ctx do
      %{scope: scope, provider: provider} = ctx
      left = every_tier("claude-opus-4-8", "high")
      put = fn -> ModelChoices.put_choice(scope, :workspace, attrs(provider, %{tiers: left})) end

      assert {:ok, _choice} = put.()
      store_opus_9!(["low"])

      assert {:ok, {:ok, %Resolution{tiers: ^left, model_id: "claude-opus-4-8", effort: "high"}}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      assert {:ok, _choice} = put.()
    end

    @tag needs: [:factory, :model_proxies]
    test "take any model id of a provider whose description lists no model", ctx do
      %{scope: scope} = ctx

      {:ok, litellm} =
        Connections.create_provider(scope, %{
          provider: "litellm",
          settings: %{"address" => "https://litellm.example.com"},
          keys: [%{value_id: "main", value: "sk-team"}]
        })

      assert Connections.provider_models(litellm) == []

      assert {:ok, %ModelChoice{tiers: tiers}} =
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: litellm.public_id,
                 tiers: every_tier("team/any-model-1")
               })

      assert tiers == every_tier("team/any-model-1")

      # With no effort values to choose from, a tier sets no effort.
      assert errors(
               ModelChoices.put_choice(scope, :workspace, %{
                 provider: litellm.public_id,
                 tiers: every_tier("team/any-model-1", "high")
               })
             ) == %{
               tiers: [
                 "Leave the effort empty: team/any-model-1 has no effort values to choose from."
               ]
             }
    end
  end

  describe "a deny rule" do
    test "that covers a host of the provider refuses no save", ctx do
      %{scope: scope, provider: provider, target: target} = ctx

      {:ok, rule} = Policy.deny(scope, nil, %{host: "*.anthropic.com"})
      {:ok, _} = Policy.lock(scope, rule)

      # An exact deny of the provider's host, which is also the runtime's, is refused at save
      # (Apiary.Policy.check_deny/3).
      assert {:error, %Policy.Error{reason: :runtime_host}} =
               Policy.deny(scope, target, %{host: "api.anthropic.com"})

      assert {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert {:ok, _} = ModelChoices.put_choice(scope, {target, "hello"}, attrs(provider))
      assert {:ok, _} = ModelChoices.put_choice(scope, target, attrs(provider))
      assert {:ok, _} = ModelChoices.put_choice(scope, :organisation, attrs(provider))
    end
  end

  describe "resolve/3" do
    test "gives no effort to a tier whose model has not the one chosen, and leaves out a model of no list",
         ctx do
      %{scope: scope, provider: provider} = ctx
      [light, middle, _thinking] = Resolution.tiers()

      {:ok, choice} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{
            tiers:
              Map.merge(every_tier(@model), %{
                middle => %{"model" => @model, "effort" => "low"},
                light => "claude-opus-4-8"
              })
          })
        )

      assert {:ok, {:ok, %Resolution{tiers: tiers}}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      assert tiers ==
               Map.merge(every_tier(@model), %{
                 middle => %{"model" => @model, "effort" => "low"},
                 light => %{"model" => "claude-opus-4-8"}
               })

      # Rows a save refuses: an effort the description's model has not, and a model of no
      # list.
      choice
      |> Ecto.Changeset.change(
        tiers: %{
          middle => %{"model" => @model, "effort" => "turbo"},
          light => %{"model" => "acme-small", "effort" => "low"}
        }
      )
      |> Repo.update!()

      assert {:ok, {:ok, %Resolution{tiers: tiers}}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      assert tiers == %{middle => %{"model" => @model}}
    end

    test "reads the choices of the workspace's chain for a target", ctx do
      %{scope: scope, provider: provider, target: target} = ctx

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :organisation,
          attrs(provider, %{
            model: "claude-haiku-5-5",
            effort: nil,
            tiers: every_tier("claude-haiku-5-5")
          })
        )

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{tiers: every_tier(@model, "high")})
        )

      assert {:ok, {:ok, %Resolution{level: 5, model_id: @model, effort: "high"}}} =
               ModelChoices.resolve(scope, target, "hello")

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          {target, "hello"},
          attrs(provider, %{
            model: "claude-opus-5-5",
            effort: "max",
            tiers: every_tier("claude-opus-5-5", "max")
          })
        )

      assert {:ok, {:ok, %Resolution{level: 2, model_id: "claude-opus-5-5", effort: "max"}}} =
               ModelChoices.resolve(scope, target, "hello")
    end

    test "resolves a run with no target from the workspace and the organisation, and refuses nothing",
         ctx do
      %{scope: scope, provider: provider} = ctx

      assert ModelChoices.resolve(scope, :workspace, "hello") == {:ok, :none}

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :organisation,
          attrs(provider, %{model: "claude-haiku-5-5", tiers: every_tier("claude-haiku-5-5")})
        )

      assert {:ok, {:ok, %Resolution{level: 6, model_id: "claude-haiku-5-5"}}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      {:ok, _} = ModelChoices.put_choice(scope, {:workspace, "hello"}, attrs(provider))

      assert {:ok, {:ok, %Resolution{level: 4, model_id: @model}}} =
               ModelChoices.resolve(scope, :workspace, "hello")
    end

    test "a workspace lock holds over a target's choice", ctx do
      %{scope: scope, provider: provider, target: target} = ctx

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{
            model: "claude-haiku-5-5",
            locked: true,
            tiers: every_tier("claude-haiku-5-5")
          })
        )

      {:ok, _} = ModelChoices.put_choice(scope, {target, "hello"}, attrs(provider))

      assert {:ok, {:ok, %Resolution{level: 5, model_id: "claude-haiku-5-5"}}} =
               ModelChoices.resolve(scope, target, "hello")
    end

    test "leaves out the choices of another workspace", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      other = second_workspace(scope)
      {:ok, _} = ModelChoices.put_choice(second_scope(scope, other), :workspace, attrs(provider))

      assert ModelChoices.resolve(scope, target, "hello") == {:ok, :none}
    end

    test "reads the choices of the organisation's chain alone", ctx do
      %{scope: scope, provider: provider} = ctx

      {:ok, default} = ModelChoices.put_choice(scope, :organisation, attrs(provider))

      assert {:ok, {:ok, %Resolution{level: 6}}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      # A row of another chain, which no write here makes, is not read.
      {1, _rows} =
        Repo.update_all(from(c in ModelChoice, where: c.id == ^default.id),
          set: [chain: "operator"]
        )

      assert ModelChoices.resolve(scope, :workspace, "hello") == {:ok, :none}
    end

    test "refuses a workflow that is no workflow name", %{scope: scope} do
      assert ModelChoices.resolve(scope, :workspace, "Hello") == {:error, :not_found}
    end
  end

  describe "in a workspace whose domain has no repository" do
    test "the levels of a target hold, and no text of the module names a repository", ctx do
      %{scope: scope, provider: provider, target: target} = ctx
      scope = with_domain(scope, "example")
      {:ok, choice} = ModelChoices.put_choice(scope, {target, "hello"}, attrs(provider))
      {:ok, _} = ModelChoices.put_choice(scope, target, attrs(provider, %{effort: "low"}))

      assert {:ok, {:ok, %Resolution{level: 2}}} = ModelChoices.resolve(scope, target, "hello")

      [entry] = trail(choice.id)
      assert entry.details["name"] == "github.example/acme/shop"
      refute inspect(entry, limit: :infinity) =~ ~r/repositor/i

      for path <- ["lib/apiary/model_choices.ex" | Path.wildcard("lib/apiary/model_choices/*.ex")] do
        refute File.read!(path) =~ ~r/repositor/i, path
      end
    end
  end

  describe "a purge" do
    test "of a workspace takes its choices, not the organisation's default", ctx do
      %{scope: scope, provider: provider} = ctx
      other = second_workspace(scope)
      other_scope = second_scope(scope, other)
      {:ok, _} = ModelChoices.put_choice(scope, :organisation, attrs(provider))
      {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      {:ok, _} = ModelChoices.put_choice(other_scope, :workspace, attrs(provider))

      {:ok, _} = Deletion.delete_workspace(scope, other.id, other.slug)

      Repo.update_all(from(w in Workspace, where: w.id == ^other.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      assert {:ok, :purged} =
               Deletion.purge_workspace(
                 Apiary.Accounts.Scope.for_instance(
                   scope.organisation,
                   Repo.get!(Workspace, other.id)
                 )
               )

      assert Repo.aggregate(ModelChoice, :count) == 2
      refute Repo.exists?(from c in ModelChoice, where: c.workspace_id == ^other.id)
    end

    test "of an organisation takes every choice and the providers they use", ctx do
      %{scope: scope, provider: provider} = ctx
      {:ok, _} = ModelChoices.put_choice(scope, :organisation, attrs(provider))
      {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert {:ok, :purged} = Deletion.purge_now(scope.organisation, scope.user)
      assert Repo.aggregate(ModelChoice, :count) == 0
    end
  end

  describe "fallbacks" do
    setup %{scope: scope} do
      {:ok, subscription} =
        Connections.create_provider(scope, %{
          provider: "claude-subscription",
          keys: [%{value_id: "main", value: "sk-ant-oat01-fallback-test"}]
        })

      {:ok, deepseek} =
        Connections.create_provider(scope, %{
          provider: "deepseek",
          keys: [%{value_id: "main", value: "sk-deepseek-fallback-test"}]
        })

      %{subscription: subscription, deepseek: deepseek}
    end

    # A fallback of `provider` on `runtime`, with `tiers`, or every tier on the provider's
    # default model.
    defp fallback(provider, tiers \\ nil, runtime \\ @runtime),
      do: %{provider: provider.public_id, runtime: runtime, tiers: tiers || every_tier(provider)}

    # A fallback as `stored/1` reads it, at `position`.
    defp row(position, fallback),
      do: {position, fallback.provider, fallback.runtime, fallback.tiers}

    defp stored(choice),
      do:
        for(
          f <- Repo.preload(choice, [fallbacks: :connection], force: true).fallbacks,
          do: {f.position, f.connection.public_id, f.runtime, f.tiers}
        )

    # Each refusal on `fallbacks`, as `{index, field, text}`, by index.
    defp fallback_errors(result) do
      assert {:error, %Ecto.Changeset{} = changeset} = result

      Enum.sort(
        for {:fallbacks, {message, opts}} <- changeset.errors do
          text =
            Regex.replace(~r"%{(\w+)}", message, fn _, key ->
              opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
            end)

          {opts[:fallback], opts[:field], text}
        end
      )
    end

    test "are stored in their order, each with its provider, runtime and tiers, and the trail has them",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx
      first = fallback(subscription, every_tier(@model, "high"))
      second = fallback(deepseek)

      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [first, second]})
               )

      assert stored(choice) == [row(0, first), row(1, second)]
      assert first.tiers == every_tier(@model, "high")
      assert second.tiers == every_tier(Connections.default_model(deepseek))

      assert [entry] = trail(choice.id)

      assert entry.after["fallbacks"] == [
               %{
                 "provider" => subscription.public_id,
                 "runtime" => @runtime,
                 "tiers" => every_tier(@model, "high")
               },
               %{
                 "provider" => deepseek.public_id,
                 "runtime" => @runtime,
                 "tiers" => second.tiers
               }
             ]

      # The list of choices reads them in their order, with their providers.
      assert {:ok, [listed]} = ModelChoices.list_choices(scope)

      assert Enum.map(listed.fallbacks, &{&1.position, &1.connection.name}) ==
               [{0, subscription.name}, {1, deepseek.name}]
    end

    test "a new order, a fallback removed, or none, changes the choice; the same leaves no entry",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx
      both = [fallback(subscription, every_tier(@model, "low")), fallback(deepseek)]

      {:ok, choice} =
        ModelChoices.put_choice(scope, :workspace, attrs(provider, %{fallbacks: both}))

      assert {:ok, moved} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: Enum.reverse(both)})
               )

      assert stored(moved) == [row(0, List.last(both)), row(1, hd(both))]

      assert [_set, entry] = trail(choice.id)
      assert entry.details["change"] == "choice_changed"

      assert Enum.map(entry.before["fallbacks"], & &1["provider"]) ==
               Enum.map(both, & &1.provider)

      assert Enum.map(entry.after["fallbacks"], & &1["provider"]) ==
               Enum.map(Enum.reverse(both), & &1.provider)

      assert {:ok, same} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: Enum.reverse(both)})
               )

      assert length(trail(same.id)) == 2

      assert {:ok, one} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [hd(both)]})
               )

      assert stored(one) == [row(0, hd(both))]

      # A save that sends no fallbacks keeps them, each with its runtime and tiers; an
      # empty list leaves none.
      assert {:ok, kept} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert stored(kept) == [{0, subscription.public_id, @runtime, every_tier(@model, "low")}]

      assert {:ok, none} =
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{fallbacks: []}))

      assert stored(none) == []
      assert List.last(trail(choice.id)).after["fallbacks"] == []
    end

    test "a save without fallbacks keeps each stored fallback's runtime and tiers", ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx
      release = Runtimes.list() |> Enum.find(&(&1.name == "claude"))
      second = %{release | name: release.name <> "-second", title: release.title <> " second"}
      :ok = Runtimes.put_test_list([release, second])

      # The Claude subscription's API is for the runtime `claude` alone, so DeepSeek takes
      # the copy of that runtime.
      sent = [
        fallback(subscription, every_tier("claude-haiku-5-5", "max")),
        fallback(deepseek, every_tier("deepseek-flash", "low"), second.name)
      ]

      {:ok, _choice} =
        ModelChoices.put_choice(scope, :workspace, attrs(provider, %{fallbacks: sent}))

      assert {:ok, kept} =
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{effort: "low"}))

      assert kept.effort == "low"
      assert stored(kept) == [row(0, hd(sent)), row(1, List.last(sent))]

      # A kept fallback is checked again: with its runtime gone from the list, the save
      # is refused on that fallback's runtime.
      :ok = Runtimes.put_test_list([release])

      assert fallback_errors(
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{effort: "high"}))
             ) == [
               {1, :runtime,
                "Choose one of the offered runtimes: #{second.name} is not one of them."}
             ]
    end

    test "the set-up's Model step keeps the fallbacks, and a tier map is still replaced", ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx
      sent = [fallback(subscription), fallback(deepseek)]

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{tiers: every_tier(@model, "low"), fallbacks: sent})
        )

      # What the set-up's Model step sends (`ApiaryWeb.WorkspaceSetupLive`), with no
      # fallbacks.
      assert {:ok, choice} =
               ModelChoices.put_choice(scope, :workspace, %{
                 "provider" => provider.public_id,
                 "runtime" => nil,
                 "model" => "claude-haiku-5-5",
                 "tiers" => every_tier("claude-haiku-5-5")
               })

      assert choice.model_id == "claude-haiku-5-5"
      assert choice.tiers == every_tier("claude-haiku-5-5")
      assert stored(choice) == [row(0, hd(sent)), row(1, List.last(sent))]

      # A choice of a fallback's provider drops that fallback, and keeps the others in
      # their order.
      assert {:ok, choice} =
               ModelChoices.put_choice(scope, :workspace, %{
                 "provider" => subscription.public_id,
                 "tiers" => every_tier(@model)
               })

      assert stored(choice) == [row(0, List.last(sent))]

      # Sent fallbacks are checked as they are: the chosen provider is refused among them.
      assert [
               {0, :provider,
                "Choose another provider: Claude subscription token is chosen already."}
             ] =
               fallback_errors(
                 ModelChoices.put_choice(scope, :workspace, %{
                   "provider" => subscription.public_id,
                   "tiers" => every_tier(@model),
                   "fallbacks" => [fallback(subscription)]
                 })
               )
    end

    test "the organisation's default has fallbacks by the same rules", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      assert {:ok, default} =
               ModelChoices.put_choice(
                 scope,
                 :organisation,
                 attrs(provider, %{fallbacks: [fallback(subscription)]})
               )

      assert stored(default) == [row(0, fallback(subscription))]

      {:ok, workspace_only} =
        Connections.create_provider(
          scope,
          %{provider: "openrouter", keys: [%{value_id: "main", value: "x"}]},
          :workspace
        )

      assert [{0, :provider, text}] =
               fallback_errors(
                 ModelChoices.put_choice(
                   scope,
                   :organisation,
                   attrs(provider, %{fallbacks: [fallback(workspace_only)]})
                 )
               )

      assert text =~ "To share this provider, add it again"
    end

    test "are refused for a provider that does not apply to the workspace", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      {:ok, elsewhere} =
        Connections.create_provider(scope, %{
          provider: "openrouter",
          applies_to: "selected",
          workspace_ids: [second_workspace(scope).id],
          keys: [%{value_id: "main", value: "x"}]
        })

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(subscription), fallback(elsewhere)]})
               )
             ) == [
               {1, :provider,
                "Choose another provider: OpenRouter is not used in this workspace."}
             ]

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "are refused for a provider that does not serve the runtime", ctx do
      %{scope: scope, provider: provider, deepseek: deepseek} = ctx
      {:ok, runtime} = Runtimes.fetch(@runtime)

      # Its settings no longer fit the catalogue's entry: it serves nothing. The row is
      # coded again, as a save codes it.
      Apiary.Connections.Connection
      |> Repo.get!(deepseek.id)
      |> Ecto.Changeset.change(settings: ~s({"region":"eu"}))
      |> Apiary.Kinds.Coded.seal()
      |> Repo.update!()

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(deepseek)]})
               )
             ) == [
               {0, :provider,
                "Choose another provider for #{runtime.title}. DeepSeek serves no request format that #{runtime.title} sends."}
             ]
    end

    test "are refused on the provider for a runtime of the fallback that its provider does not serve",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx
      release = Runtimes.list() |> Enum.find(&(&1.name == "claude"))

      # A runtime that sends only a format no provider of the catalogue serves.
      unserved = %{
        release
        | name: release.name <> "-unserved",
          title: release.title <> " unserved",
          model: %{release.model | "formats" => ["no-such-format"]},
          model_keys: for(key <- release.model_keys, do: %{key | "format" => "no-such-format"})
      }

      :ok = Runtimes.put_test_list([release, unserved])

      # The choice stays on the release's runtime, which its provider serves.
      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   runtime: release.name,
                   fallbacks: [fallback(subscription, nil, unserved.name)]
                 })
               )
             ) == [
               {0, :provider,
                "Choose another provider for #{unserved.title}. Claude subscription token serves no request format that #{unserved.title} sends."}
             ]

      assert Repo.aggregate(ModelChoice, :count) == 0

      # On the release's runtime, the same fallback is stored.
      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(subscription, nil, release.name)]})
               )

      assert stored(choice) == [row(0, fallback(subscription, nil, release.name))]
    end

    test "check each tier's effort against the fallback's runtime", ctx do
      %{scope: scope, provider: provider, deepseek: deepseek} = ctx
      release = Runtimes.list() |> Enum.find(&(&1.name == "claude"))

      # A runtime that takes the effort value low alone.
      low_only = %{
        release
        | name: release.name <> "-low",
          title: release.title <> " low",
          effort_values: ["low"]
      }

      :ok = Runtimes.put_test_list([release, low_only])

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   fallbacks: [
                     fallback(deepseek, every_tier("deepseek-flash", "high"), low_only.name)
                   ]
                 })
               )
             ) == [{0, :effort, "Choose one of deepseek-flash's effort values: low."}]

      # The choice's own tiers, on the release's runtime, keep the effort high.
      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   tiers: every_tier(@model, "high"),
                   fallbacks: [
                     fallback(deepseek, every_tier("deepseek-flash", "low"), low_only.name)
                   ]
                 })
               )

      assert stored(choice) == [
               {0, deepseek.public_id, low_only.name, every_tier("deepseek-flash", "low")}
             ]
    end

    test "are refused for the choice's provider, or a provider listed twice", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      # The place's provider stays the chosen one, so a fallback of it gets the error
      # "… is chosen already".
      {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   fallbacks: [fallback(provider), fallback(subscription), fallback(subscription)]
                 })
               )
             ) == [
               {0, :provider, "Choose another provider: Anthropic API key is chosen already."},
               {2, :provider,
                "Choose another provider: Claude subscription token is chosen already."}
             ]
    end

    test "are refused for a provider of the choice's key group, or one not used in the workspace",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      # Anthropic providers as the choice's: one for another workspace alone, one for
      # every workspace. Each has the kind, chain and settings of the choice's provider;
      # the one for another workspace is refused first for its workspaces.
      {:ok, elsewhere} =
        Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Storefront keys",
          applies_to: "selected",
          workspace_ids: [second_workspace(scope).id],
          keys: [%{value_id: "main", value: "sk-ant-storefront-0123456789"}]
        })

      {:ok, everywhere} =
        Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Checkout keys",
          keys: [%{value_id: "main", value: "sk-ant-checkout-0123456789"}]
        })

      {:ok, _} = ModelChoices.put_choice(scope, :workspace, attrs(provider))

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   fallbacks: [fallback(elsewhere), fallback(subscription), fallback(everywhere)]
                 })
               )
             ) == [
               {0, :provider,
                "Choose another provider: Storefront keys is not used in this workspace."},
               {2, :provider,
                "Choose another provider: Checkout keys uses the keys of Anthropic API key, which is chosen already."}
             ]

      # A save that chooses a provider of the place's key group drops a fallback of that
      # group, as a fallback of the chosen provider.
      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(everywhere, %{fallbacks: [fallback(provider), fallback(subscription)]})
               )

      assert choice.connection_id == everywhere.id
      assert stored(choice) == [row(0, fallback(subscription))]
      assert List.last(trail(choice.id)).details["dropped_fallbacks"] == [provider.public_id]
    end

    test "a save without fallbacks drops the stored ones of the choice's key group and all but the first of one other",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      {:ok, checkout} =
        Connections.create_provider(scope, %{
          provider: "claude-subscription",
          name: "Checkout subscription",
          keys: [%{value_id: "main", value: "sk-ant-oat01-checkout-0123456789"}]
        })

      {:ok, everywhere} =
        Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Checkout keys",
          keys: [%{value_id: "main", value: "sk-ant-checkout-0123456789"}]
        })

      # Two fallbacks of one key group, as after a change of a provider's settings (the
      # test "of one key group after a change of an address: a save without fallbacks
      # keeps the first" builds it that way): a save of both returns an error for the
      # second, so its row is written here.
      {:ok, choice} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{fallbacks: [fallback(subscription)]})
        )

      [first] = Repo.preload(choice, :fallbacks).fallbacks

      Repo.insert!(%Apiary.ModelChoices.Fallback{
        organisation_id: first.organisation_id,
        model_choice_id: choice.id,
        position: 1,
        connection_id: checkout.id,
        runtime: first.runtime,
        tiers: first.tiers
      })

      assert {:ok, kept} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert stored(kept) == [row(0, fallback(subscription))]
      assert List.last(trail(choice.id)).details["dropped_fallbacks"] == [checkout.public_id]

      # A fallback of the choice's key group, as after a change of its provider's settings.
      {1, _rows} =
        Repo.update_all(
          from(f in Apiary.ModelChoices.Fallback, where: f.model_choice_id == ^choice.id),
          set: [connection_id: everywhere.id]
        )

      assert {:ok, kept} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert stored(kept) == []
      assert List.last(trail(choice.id)).details["dropped_fallbacks"] == [everywhere.public_id]

      # A save that sends its fallbacks drops none.
      assert {:ok, _kept} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(subscription)]})
               )

      refute Map.has_key?(List.last(trail(choice.id)).details, "dropped_fallbacks")
    end

    @tag needs: [:factory, :secrets, :model_proxies]
    test "of one key group after a change of an address: a save without fallbacks keeps the first",
         ctx do
      %{scope: scope, provider: provider} = ctx

      litellm = fn name, host ->
        {:ok, litellm} =
          Connections.create_provider(scope, %{
            provider: "litellm",
            name: name,
            settings: %{"address" => "https://#{host}.example.com"},
            keys: [%{value_id: "main", value: "sk-litellm-#{host}-0123456789"}]
          })

        litellm
      end

      north = litellm.("Northwind proxy", "north")
      south = litellm.("Storefront proxy", "south")

      sent = [
        fallback(north, every_tier("team/model-1")),
        fallback(south, every_tier("team/model-1"))
      ]

      {:ok, choice} =
        ModelChoices.put_choice(scope, :workspace, attrs(provider, %{fallbacks: sent}))

      # The second proxy moves to the first one's address: both fallbacks are of one key
      # group now.
      {:ok, _south} =
        Connections.update_provider(scope, south, %{
          settings: %{"address" => "https://north.example.com"}
        })

      assert {:ok, kept} = ModelChoices.put_choice(scope, :workspace, attrs(provider))
      assert stored(kept) == [row(0, hd(sent))]
      assert List.last(trail(choice.id)).details["dropped_fallbacks"] == [south.public_id]
    end

    test "are refused for a second provider of one other key group", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      {:ok, checkout} =
        Connections.create_provider(scope, %{
          provider: "claude-subscription",
          name: "Checkout subscription",
          keys: [%{value_id: "main", value: "sk-ant-oat01-checkout-0123456789"}]
        })

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(subscription), fallback(checkout)]})
               )
             ) == [
               {1, :provider,
                "Choose another provider: Checkout subscription uses the keys of Claude subscription token, which is chosen already."}
             ]
    end

    test "a save that chooses a sent fallback's provider drops that fallback", ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx

      # No choice yet: the chosen provider among the sent fallbacks is dropped, with no
      # error.
      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(provider), fallback(subscription)]})
               )

      assert stored(choice) == [row(0, fallback(subscription))]

      # What Workspace settings › Model sends when its choice moves to the provider of a
      # row: the rows it had. That row is dropped, the others keep their order.
      assert {:ok, choice} =
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 %{
                   provider: subscription.public_id,
                   tiers: every_tier(subscription),
                   fallbacks: [fallback(subscription), fallback(deepseek), fallback(provider)]
                 }
               )

      assert choice.connection_id == subscription.id
      assert stored(choice) == [row(0, fallback(deepseek)), row(1, fallback(provider))]

      # A refusal of a later fallback keeps its index among the sent ones.
      assert [{2, :effort, "Choose one of claude-sonnet-5-5's effort values: " <> _values}] =
               fallback_errors(
                 ModelChoices.put_choice(
                   scope,
                   :workspace,
                   %{
                     provider: deepseek.public_id,
                     tiers: every_tier(deepseek),
                     fallbacks: [
                       fallback(deepseek),
                       fallback(provider),
                       fallback(subscription, every_tier(@model, "turbo"))
                     ]
                   }
                 )
               )
    end

    test "are refused for a provider not found, and a provider, runtime or tier that breaks its rule",
         ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [%{fallback(subscription) | provider: "nope"}]})
               )
             ) == [{0, :provider, @fallback_provider_gone}]

      assert [{0, :effort, "Choose one of claude-sonnet-5-5's effort values: " <> _values}] =
               fallback_errors(
                 ModelChoices.put_choice(
                   scope,
                   :workspace,
                   attrs(provider, %{
                     fallbacks: [fallback(subscription, every_tier(@model, "turbo"))]
                   })
                 )
               )

      assert [
               {0, :model, _rule},
               {1, :runtime, "can't be blank"},
               {2, :provider, "can't be blank"},
               {3, :runtime, "Choose one of the offered runtimes: nope is not one of them."}
             ] =
               fallback_errors(
                 ModelChoices.put_choice(
                   scope,
                   :workspace,
                   attrs(provider, %{
                     fallbacks: [
                       fallback(subscription, Map.put(every_tier(@model), "balanced", "a b")),
                       %{fallback(subscription) | runtime: nil},
                       Map.delete(fallback(subscription), :provider),
                       fallback(subscription, nil, "nope")
                     ]
                   })
                 )
               )

      assert errors(
               ModelChoices.put_choice(scope, :workspace, attrs(provider, %{fallbacks: "x"}))
             ) ==
               %{fallbacks: ["is invalid"]}

      # Fallbacks only with a provider.
      assert %{provider: ["can't be blank"]} =
               errors(
                 ModelChoices.put_choice(scope, :organisation, %{
                   tiers: %{"balanced" => @model},
                   fallbacks: [fallback(subscription)]
                 })
               )

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "are refused for a fallback without a model for each tier", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx
      [light, middle, thinking] = Resolution.tiers()

      for {left_out, name} <- [{light, "Light"}, {middle, "Balanced"}, {thinking, "Thinking"}] do
        tiers = Map.delete(every_tier(@model), left_out)

        assert fallback_errors(
                 ModelChoices.put_choice(
                   scope,
                   :workspace,
                   attrs(provider, %{fallbacks: [fallback(subscription, tiers)]})
                 )
               ) == [{0, :model, "Choose a model for each tier: #{name} has none."}]
      end

      # A tier with a blank model, as a form posts it, has none.
      blank = Map.put(every_tier(@model), thinking, %{"model" => "", "effort" => ""})

      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{fallbacks: [fallback(subscription, blank)]})
               )
             ) == [{0, :model, "Choose a model for each tier: Thinking has none."}]

      # A fallback that sends no tiers at all is refused on its first tier.
      assert fallback_errors(
               ModelChoices.put_choice(
                 scope,
                 :workspace,
                 attrs(provider, %{
                   fallbacks: [Map.delete(fallback(subscription), :tiers)]
                 })
               )
             ) == [{0, :model, "Choose a model for each tier: Thinking has none."}]

      assert Repo.aggregate(ModelChoice, :count) == 0
    end

    test "are refused at a workflow's choice, levels 2 and 4", ctx do
      %{scope: scope, provider: provider, subscription: subscription, target: target} = ctx

      for place <- [{:workspace, "hello"}, {target, "hello"}] do
        assert errors(
                 ModelChoices.put_choice(
                   scope,
                   place,
                   attrs(provider, %{fallbacks: [fallback(subscription)]})
                 )
               ) == %{
                 fallbacks: [
                   "Remove the fallbacks: a workflow's model choice uses the workspace's fallbacks."
                 ]
               }

        assert {:ok, choice} =
                 ModelChoices.put_choice(scope, place, attrs(provider, %{fallbacks: []}))

        assert stored(choice) == []
      end

      # A row stored with fallbacks, as no save makes it now: a save that leaves out the
      # fallbacks keeps none of them, and a save that sends fallbacks is refused.
      for place <- [{:workspace, "hello"}, {target, "hello"}] do
        {:ok, workflow_choice} = ModelChoices.put_choice(scope, place, attrs(provider))

        Repo.insert!(%Apiary.ModelChoices.Fallback{
          organisation_id: workflow_choice.organisation_id,
          model_choice_id: workflow_choice.id,
          position: 0,
          connection_id: subscription.id,
          runtime: @runtime,
          tiers: every_tier(subscription)
        })

        assert %{fallbacks: ["Remove the fallbacks: " <> _rest]} =
                 errors(
                   ModelChoices.put_choice(
                     scope,
                     place,
                     attrs(provider, %{fallbacks: [fallback(subscription)]})
                   )
                 )

        assert {:ok, saved} = ModelChoices.put_choice(scope, place, attrs(provider))
        assert stored(saved) == []
      end
    end

    test "resolve/3 has them in their order, each with its provider, runtime and tiers", ctx do
      %{scope: scope, provider: provider, subscription: subscription, deepseek: deepseek} = ctx

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{
            fallbacks: [
              fallback(deepseek),
              fallback(
                subscription,
                Map.put(every_tier(@model, "low"), "light", "claude-haiku-5-5")
              )
            ]
          })
        )

      assert {:ok, {:ok, %Resolution{} = resolution}} =
               ModelChoices.resolve(scope, :workspace, "hello")

      assert resolution.connection_id == provider.id

      assert Enum.map(resolution.fallbacks, &Map.delete(&1, :efforts)) == [
               %{
                 connection_id: deepseek.id,
                 runtime: @runtime,
                 tiers: every_tier(Connections.default_model(deepseek)),
                 model_id: Connections.default_model(deepseek),
                 effort: nil
               },
               %{
                 connection_id: subscription.id,
                 runtime: @runtime,
                 tiers:
                   Map.put(every_tier(@model, "low"), "light", %{"model" => "claude-haiku-5-5"}),
                 model_id: @model,
                 effort: "low"
               }
             ]
    end

    test "a workspace's purge takes the fallbacks that name its providers", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx
      other = second_workspace(scope)
      other_scope = second_scope(scope, other)

      {:ok, workspace_only} =
        Connections.create_provider(
          other_scope,
          %{provider: "openrouter", keys: [%{value_id: "main", value: "x"}]},
          :workspace
        )

      {:ok, _} =
        ModelChoices.put_choice(
          other_scope,
          :workspace,
          attrs(provider, %{fallbacks: [fallback(workspace_only), fallback(subscription)]})
        )

      {:ok, kept} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{fallbacks: [fallback(subscription)]})
        )

      {:ok, _} = Deletion.delete_workspace(scope, other.id, other.slug)

      Repo.update_all(from(w in Workspace, where: w.id == ^other.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      assert {:ok, :purged} =
               Deletion.purge_workspace(
                 Apiary.Accounts.Scope.for_instance(
                   scope.organisation,
                   Repo.get!(Workspace, other.id)
                 )
               )

      assert Repo.aggregate(Apiary.ModelChoices.Fallback, :count) == 1
      assert stored(kept) == [row(0, fallback(subscription))]
    end

    test "an organisation's purge takes them with the choices and the providers", ctx do
      %{scope: scope, provider: provider, subscription: subscription} = ctx

      {:ok, _} =
        ModelChoices.put_choice(
          scope,
          :workspace,
          attrs(provider, %{fallbacks: [fallback(subscription)]})
        )

      assert {:ok, :purged} = Deletion.purge_now(scope.organisation, scope.user)
      assert Repo.aggregate(Apiary.ModelChoices.Fallback, :count) == 0
    end
  end

  # The scope of the same owner in another workspace of the organisation.
  defp second_scope(scope, %Workspace{} = workspace),
    do: workspace_scope(scope.user, workspace)
end
