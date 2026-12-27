defmodule Apiary.OutputsTest do
  # The reader of a delivered output, against the artifact types of
  # test/fixtures/outputs/process.yaml (`pull-request`, `reply`, `bid-changes`) and against
  # small schemas written here. It reads no database.
  use ExUnit.Case, async: true

  alias Apiary.Harnesses.Reader
  alias Apiary.{Outputs, Processes}

  @fixture Path.expand("../fixtures/outputs/process.yaml", __DIR__)
  @harness_schema Path.expand("../fixtures/harness/pull-request.schema.json", __DIR__)
  @primitives "https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/"

  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)

  defp template do
    {:ok, template} = @fixture |> File.read!() |> Reader.parse()
    template
  end

  defp schema!(type) do
    %{"json_schema" => schema} =
      template() |> Processes.delivered_entries() |> Enum.find(&(&1["name"] == type))

    schema
  end

  defp prim(name, title), do: %{"title" => title, "$ref" => @primitives <> name}

  defp commit(id),
    do: %{
      "collection" => "northwind/storefront",
      "address" => %{"system" => "code.example.com", "path" => id}
    }

  defp id(n), do: n |> Integer.to_string(16) |> String.pad_leading(40, "0") |> String.downcase()

  defp pull_request(overrides \\ %{}) do
    Map.merge(
      %{
        "target" => %{"collection" => "northwind/storefront"},
        "title" => "Show delivery dates at checkout",
        "text" => "Each delivery option shows the date the order arrives.",
        "commits" => [commit(id(1)), commit(@head)],
        "head" => commit(@head),
        "base" => commit(@base),
        "branch" => "qory/wi_qk5p97dt9vdq39a2",
        "base_branch" => "main",
        "steps" => [%{"commit" => id(1), "step" => "deliverable:d-22"}],
        "draft" => true
      },
      overrides
    )
  end

  describe "members/1" do
    test "puts required first in its order, then the other members by name" do
      schema = %{
        "required" => ["c", "a", "c", "gone"],
        "properties" => %{"a" => %{}, "b" => %{}, "c" => %{}, "d" => %{}, "e" => %{}}
      }

      assert schema |> Outputs.members() |> Enum.map(& &1.name) == ["c", "a", "b", "d", "e"]
    end

    test "has the title of a member, else its name" do
      schema = %{"properties" => %{"a" => %{"title" => "Alpha"}, "b" => %{}}}
      assert schema |> Outputs.members() |> Enum.map(& &1.title) == ["Alpha", "b"]
    end

    test "is empty for a schema with no properties" do
      assert Outputs.members(%{"type" => "string"}) == []
    end

    test "marks the six members of the Commits display and no other" do
      marks =
        "pull-request" |> schema!() |> Outputs.members() |> Map.new(&{&1.name, &1.mark})

      assert marks == %{
               "target" => nil,
               "title" => nil,
               "text" => nil,
               "commits" => "pushed-commits",
               "head" => "pushed-head",
               "base" => "pushed-base",
               "branch" => "pushed-branch",
               "base_branch" => "pushed-base-branch",
               "steps" => nil,
               "draft" => nil,
               "earlier_commits" => "pushed-commits-left-out"
             }
    end

    test "cuts a title and a mark of the schema at 256 characters" do
      long = String.duplicate("é", 300)

      schema = %{
        "properties" => %{
          "a" => %{"title" => long, "x-qory-fill" => long},
          "b" => %{"x-qory-fill" => 3}
        }
      }

      assert [%{title: title, mark: mark}, %{mark: nil}] = Outputs.members(schema)
      assert String.length(title) == 256 and String.length(mark) == 256

      assert Outputs.title_at(%{"properties" => %{"a" => %{"title" => long}}}, "#/a") ==
               String.duplicate("é", 256)
    end

    test "orders the pull-request members by its required list, then earlier_commits" do
      names = "pull-request" |> schema!() |> Outputs.members() |> Enum.map(& &1.name)

      assert names ==
               ~w(target title text commits head base branch base_branch steps draft earlier_commits)
    end

    test "follows a $ref through the schema's $defs to a primitive, in a table too" do
      schema = @harness_schema |> File.read!() |> Jason.decode!()
      kinds = schema |> Outputs.members() |> Map.new(&{&1.name, &1.kind})

      assert Map.take(kinds, ~w(target title text steps branch)) == %{
               "target" => :reference,
               "title" => :title,
               "text" => :text,
               "steps" => :table,
               "branch" => :branch
             }

      table = %{
        "$defs" => %{"name" => %{"$ref" => @primitives <> "title"}},
        "properties" => %{
          "rows" => %{
            "type" => "array",
            "items" => %{
              "type" => "object",
              "properties" => %{"name" => %{"$ref" => "#/$defs/name"}}
            }
          }
        }
      }

      assert [%{kind: :table, columns: [%{name: "name", kind: :title}]}] =
               Outputs.members(table)
    end
  end

  describe "read/2 of a pull request" do
    test "gives Target, Title, Description, Commits, Branch, Base branch and Draft" do
      %{rows: rows} = Outputs.read(schema!("pull-request"), pull_request())

      assert Enum.map(rows, &{&1.title, &1.primitive}) == [
               {"Target", :reference},
               {"Title", :title},
               {"Description", :text},
               {"Commits", :commits},
               {"Branch", :branch},
               {"Base branch", :branch},
               {"Draft", :boolean}
             ]
    end

    test "reads each value by its primitive" do
      %{rows: rows, target: target} = Outputs.read(schema!("pull-request"), pull_request())
      by_title = Map.new(rows, &{&1.title, &1.value})

      assert by_title["Target"] ==
               %{
                 label: "northwind/storefront",
                 collection: "northwind/storefront",
                 system: nil,
                 path: nil
               }

      assert by_title["Title"] == "Show delivery dates at checkout"
      assert by_title["Branch"] == "qory/wi_qk5p97dt9vdq39a2"
      assert by_title["Draft"] == true
      assert target == "northwind/storefront"
    end

    test "has no row for an optional member the version leaves out" do
      content = pull_request() |> Map.delete("draft")
      %{rows: rows} = Outputs.read(schema!("pull-request"), content)

      refute "Draft" in Enum.map(rows, & &1.title)
    end

    test "reads a value of the wrong shape as :other" do
      content = pull_request(%{"title" => 7, "draft" => "yes", "target" => %{"collection" => ""}})
      %{rows: rows} = Outputs.read(schema!("pull-request"), content)
      by_title = Map.new(rows, &{&1.title, &1.value})

      assert by_title["Title"] == {:other, 7}
      assert by_title["Draft"] == {:other, "yes"}
      assert by_title["Target"] == {:other, %{"collection" => ""}}
    end

    test "cuts a title and a text at the limit of their primitive" do
      content =
        pull_request(%{
          "title" => String.duplicate("t", 300),
          "text" => String.duplicate("x", 20_005)
        })

      %{rows: rows} = Outputs.read(schema!("pull-request"), content)
      by_title = Map.new(rows, &{&1.title, &1.value})

      assert String.length(by_title["Title"]) == 256
      assert String.length(by_title["Description"]) == 20_000
    end

    test "reads content that is not an object as no rows" do
      assert Outputs.read(schema!("pull-request"), nil) == %{rows: [], target: nil}
    end
  end

  describe "the Commits entry" do
    defp commits_value(content) do
      %{rows: rows} = Outputs.read(schema!("pull-request"), content)
      Outputs.first_row(rows, :commits).value
    end

    test "has the count, head, base and the step of each commit" do
      place = %{collection: "northwind/storefront", system: "code.example.com"}

      assert commits_value(pull_request()) == %{
               count: 2,
               earlier: 0,
               head: @head,
               base: Map.put(place, :commit, @base),
               entries: [
                 Map.merge(place, %{commit: id(1), step: {:change, "d-22", nil}, head: false}),
                 Map.merge(place, %{commit: @head, step: nil, head: true})
               ]
             }
    end

    test "adds the earlier commits to the count" do
      value = commits_value(pull_request(%{"earlier_commits" => 40}))
      assert %{count: 42, earlier: 40} = value
    end

    test "keeps exactly 100 commits whole" do
      all = Enum.map(1..99, &commit(id(&1))) ++ [commit(@head)]

      assert %{count: 100, earlier: 0, entries: entries} =
               commits_value(pull_request(%{"commits" => all}))

      assert Enum.map(entries, & &1.commit) == Enum.map(1..99, &id/1) ++ [@head]
    end

    test "cuts 101 commits to the newest 99 before the head, and the head" do
      all = Enum.map(1..100, &commit(id(&1))) ++ [commit(@head)]

      assert %{count: 101, earlier: 1, entries: entries} =
               commits_value(pull_request(%{"commits" => all}))

      assert Enum.map(entries, & &1.commit) == Enum.map(2..100, &id/1) ++ [@head]
      assert List.last(entries).head
    end

    test "cuts 140 commits to the newest 99 and the head, and counts the rest as earlier" do
      all = Enum.map(1..139, &commit(id(&1))) ++ [commit(@head)]

      assert %{count: 140, earlier: 40, entries: entries} =
               commits_value(pull_request(%{"commits" => all}))

      assert length(entries) == 100
      assert Enum.map(entries, & &1.commit) == Enum.map(41..139, &id/1) ++ [@head]
      assert List.last(entries).head
    end

    test "adds earlier_commits to the count and to earlier" do
      all = Enum.map(1..139, &commit(id(&1))) ++ [commit(@head)]
      content = pull_request(%{"commits" => all, "earlier_commits" => 25})

      assert %{count: 165, earlier: 65, entries: entries} = commits_value(content)
      assert length(entries) == 100

      whole =
        pull_request(%{"commits" => Enum.map(1..100, &commit(id(&1))), "earlier_commits" => 40})

      assert %{count: 140, earlier: 40, entries: entries} = commits_value(whole)
      assert length(entries) == 100
    end

    test "lists the head once, where an earlier copy of its id is in the list" do
      short = [commit(id(1)), commit(@head), commit(id(2)), commit(@head)]

      assert %{count: 4, earlier: 1, entries: entries} =
               commits_value(pull_request(%{"commits" => short}))

      assert Enum.map(entries, & &1.commit) == [id(1), id(2), @head]
      assert List.last(entries).head

      long = Enum.map(1..148, &commit(id(&1))) |> List.insert_at(3, commit(@head))
      long = long ++ [commit(@head)]

      assert %{entries: entries} = commits_value(pull_request(%{"commits" => long}))
      assert length(entries) == 100
      assert Enum.count(entries, &(&1.commit == @head)) == 1

      assert Enum.map(entries, & &1.commit) == Enum.map(50..148, &id/1) ++ [@head]
    end

    test "puts the head last where it is not the last of the list" do
      all = Enum.map(1..140, &commit(id(&1)))
      content = pull_request(%{"commits" => all, "head" => commit(id(11))})

      assert %{earlier: 40, entries: entries} = commits_value(content)
      assert Enum.map(entries, & &1.commit) == Enum.map(42..140, &id/1) ++ [id(11)]
      assert Enum.map(entries, & &1.head) == List.duplicate(false, 99) ++ [true]
    end

    test "keeps the newest 100 of a list that does not have the head" do
      all = Enum.map(1..140, &commit(id(&1)))
      content = pull_request(%{"commits" => all})

      assert %{head: @head, earlier: 40, entries: entries} = commits_value(content)
      assert Enum.map(entries, & &1.commit) == Enum.map(41..140, &id/1)
      refute Enum.any?(entries, & &1.head)
    end

    test "has no head when head is missing, and leaves out a bad commit" do
      content =
        pull_request(%{"commits" => [commit("nothex"), commit(id(2))]}) |> Map.delete("head")

      assert %{count: 1, head: nil, entries: [%{commit: commit, head: false}]} =
               commits_value(content)

      assert commit == id(2)
    end

    test "reads the step of a commit" do
      steps = [
        %{"commit" => id(1), "step" => "fix:f-3"},
        %{"commit" => @head, "step" => "deliverable:d-22"},
        %{"commit" => id(2), "step" => "other"}
      ]

      assert %{entries: [first, second]} = commits_value(pull_request(%{"steps" => steps}))
      assert first.step == {:fix, "f-3"}
      assert second.step == {:change, "d-22", nil}
      assert %{entries: [%{step: nil}, _second]} = commits_value(pull_request(%{"steps" => 1}))
    end

    test "has no row when the schema has no pushed-commits member" do
      schema = %{"properties" => %{"head" => %{"x-qory-fill" => "pushed-head"}}}
      assert Outputs.read(schema, %{"head" => commit(@head)}).rows == []
    end
  end

  describe "read/2 of a reply" do
    test "gives Queue, Conversation and Reply" do
      content = %{
        "target" => %{"collection" => "northwind/returns"},
        "conversation" => %{
          "collection" => "northwind/returns",
          "address" => %{
            "system" => "help.example.com",
            "path" => "https://help.example.com/c/4821"
          }
        },
        "text" => "We are sorry about the delay."
      }

      %{rows: rows, target: target} = Outputs.read(schema!("reply"), content)

      assert Enum.map(rows, &{&1.title, &1.primitive}) ==
               [{"Queue", :reference}, {"Conversation", :reference}, {"Reply", :text}]

      assert Enum.at(rows, 1).value.label == "https://help.example.com/c/4821"
      assert target == "northwind/returns"
    end
  end

  describe "read/2 of bid changes" do
    defp bid_changes(changes) do
      content = %{
        "target" => %{"collection" => "northwind/marketplace-eu"},
        "text" => "Lower the bids on garden furniture.",
        "changes" => changes
      }

      %{rows: rows} = Outputs.read(schema!("bid-changes"), content)
      Map.new(rows, &{&1.title, &1})
    end

    test "reads a list of {reference, amount} as a table" do
      changes = [
        %{
          "item" => %{"collection" => "garden-furniture/teak-bench"},
          "bid" => %{"value" => "1.20", "currency" => "EUR"}
        },
        %{
          "item" => %{"collection" => "outdoor-lighting"},
          "bid" => %{"value" => "45.00", "unit" => "EUR per day"}
        }
      ]

      assert %{"Changes" => %{primitive: :table, value: table}} = bid_changes(changes)

      assert table.columns == [
               %{title: "Keyword or campaign", primitive: :reference},
               %{title: "New bid or budget", primitive: :amount}
             ]

      assert [[%{label: "garden-furniture/teak-bench"}, first], [_item, second]] = table.rows
      assert first == %{value: "1.20", currency: "EUR", unit: nil}
      assert second == %{value: "45.00", currency: nil, unit: "EUR per day"}
    end

    test "reads an amount that is not a decimal string with a currency or unit as :other" do
      bad = [
        %{"value" => 0.85, "currency" => "EUR"},
        %{"value" => "0.85"},
        %{"value" => "abc", "currency" => "EUR"},
        %{"value" => "0.85", "currency" => ""}
      ]

      for amount <- bad do
        changes = [%{"item" => %{"collection" => "a"}, "bid" => amount}]
        assert %{"Changes" => %{value: %{rows: [[_item, cell]]}}} = bid_changes(changes)
        assert cell == {:other, amount}
      end
    end

    test "leaves a cell empty when the row has no such member, and reads a bad list as :other" do
      assert %{"Changes" => %{value: %{rows: [[%{label: "a"}, nil]]}}} =
               bid_changes([%{"item" => %{"collection" => "a"}}])

      assert %{"Changes" => %{value: {:other, [1]}}} = bid_changes([1])
    end
  end

  describe "read/2 of other kinds" do
    test "reads a link, a plain text and a plain number" do
      schema = %{
        "properties" => %{
          "site" => prim("link", "Site"),
          "note" => %{"title" => "Note", "type" => "string"},
          "count" => %{"title" => "Count", "type" => "integer"}
        }
      }

      %{rows: rows} =
        Outputs.read(schema, %{"site" => "https://www.example.com/a", "note" => "n", "count" => 3})

      assert Enum.map(rows, &{&1.primitive, &1.value}) ==
               [{:plain, 3}, {:plain, "n"}, {:link, "https://www.example.com/a"}]
    end

    test "reads a link that is not an https address as :other" do
      schema = %{"properties" => %{"site" => prim("link", "Site")}}

      for bad <- ["http://www.example.com", "https://a b", "javascript:alert(1)", 4] do
        assert %{rows: [%{value: {:other, ^bad}}]} = Outputs.read(schema, %{"site" => bad})
      end
    end

    test "reads a reference with a malformed address as :other" do
      schema = %{"properties" => %{"r" => prim("reference", "R")}}
      bad = %{"collection" => "a", "address" => "x"}
      assert %{rows: [%{value: {:other, ^bad}}]} = Outputs.read(schema, %{"r" => bad})
    end

    test "does not take a $ref outside the primitives schema as a primitive" do
      schema = %{
        "properties" => %{
          "a" => %{"$ref" => "https://example.com/other.json#/$defs/title"},
          "b" => %{"$ref" => @primitives <> "unknown"},
          "c" => %{"$ref" => "#/$defs/title"}
        }
      }

      assert schema |> Outputs.members() |> Enum.map(& &1.kind) == [:plain, :plain, :plain]
    end

    test "uses the first member of a primitive when two share it" do
      schema = %{
        "required" => ["b", "a"],
        "properties" => %{"a" => prim("title", "Second"), "b" => prim("title", "First")}
      }

      %{rows: rows} = Outputs.read(schema, %{"a" => "x", "b" => "y"})
      assert Outputs.first_row(rows, :title) == %{title: "First", primitive: :title, value: "y"}
      assert Outputs.first_row(rows, :text) == nil
    end
  end

  describe "title_at/2" do
    test "is the title of the nearest titled member" do
      schema = schema!("pull-request")

      assert Outputs.title_at(schema, "#/steps/3/step") == "Steps"
      assert Outputs.title_at(schema, "#/title") == "Title"
      assert Outputs.title_at(schema, "#/commits/0") == "Commits"
    end

    test "is nil for the whole version, a pointer that matches no member, and other text" do
      schema = schema!("pull-request")

      assert Outputs.title_at(schema, "#") == nil
      assert Outputs.title_at(schema, "#/missing") == nil
      assert Outputs.title_at(schema, "title") == nil
      assert Outputs.title_at(schema, "#/changes/x/y") == nil
    end

    test "decodes ~1 and ~0 in a segment" do
      schema = %{
        "properties" => %{"a/b" => %{"title" => "Slash"}, "c~d" => %{"title" => "Tilde"}}
      }

      assert Outputs.title_at(schema, "#/a~1b") == "Slash"
      assert Outputs.title_at(schema, "#/c~0d") == "Tilde"
    end

    test "reads a column of a table" do
      assert Outputs.title_at(schema!("bid-changes"), "#/changes/0/bid") == "New bid or budget"
    end

    test "stops at a member whose array index is not a number" do
      assert Outputs.title_at(schema!("bid-changes"), "#/changes/x/bid") == "Changes"
    end
  end

  describe "entry_title/2" do
    test "maps a pointer into the entry to a member of the version" do
      schema = schema!("pull-request")

      assert Outputs.entry_title(schema, "#/title") == "Title"
      assert Outputs.entry_title(schema, "#/text") == "Description"
      assert Outputs.entry_title(schema, "#/target/collection") == "Target"
      assert Outputs.entry_title(schema, "#/data/steps/3/step") == "Steps"
      assert Outputs.entry_title(schema, "#/data/draft") == "Draft"
    end

    test "is nil for #, #/data, another pointer and a schema with no such member" do
      schema = schema!("pull-request")

      assert Outputs.entry_title(schema, "#") == nil
      assert Outputs.entry_title(schema, "#/data") == nil
      assert Outputs.entry_title(schema, "#/previous") == nil
      assert Outputs.entry_title(schema, "title") == nil
      assert Outputs.entry_title(%{"properties" => %{}}, "#/title") == nil
      assert Outputs.entry_title(%{"properties" => %{}}, "#/target") == nil
    end

    test "uses the first member of the primitive in display order" do
      schema = %{
        "required" => ["b", "a"],
        "properties" => %{"a" => prim("title", "Second"), "b" => prim("title", "First")}
      }

      assert Outputs.entry_title(schema, "#/title") == "First"
    end
  end

  describe "delivery/3" do
    defp version(fields),
      do:
        Map.merge(
          %{delivery: nil, delivery_reply: nil, delivery_failure: nil, delivery_detail: nil},
          fields
        )

    test "is nil for a version with no delivery, and :sent for a sent one" do
      assert Outputs.delivery(version(%{}), %{}, %{}) == nil
      assert Outputs.delivery(version(%{delivery: :sent}), %{}, %{}) == :sent
    end

    test "reads the action and what the adapter applied, and no address" do
      reply = %{
        "action" => "updated",
        "address" => %{"system" => "ads.example.com", "ref" => "ch-2207"},
        "applied" => [
          %{
            "item" => %{
              "collection" => "northwind/marketplace-eu",
              "address" => %{"system" => "ads.example.com", "path" => "teak-bench"}
            },
            "before" => %{"value" => "1.60", "currency" => "EUR"},
            "now" => %{"value" => "1.20", "currency" => "EUR"}
          },
          %{"item" => %{"collection" => "outdoor-lighting"}, "now" => "paused"}
        ]
      }

      assert Outputs.delivery(version(%{delivery: :delivered, delivery_reply: reply}), %{}, %{}) ==
               {:delivered,
                %{
                  action: "updated",
                  applied: [
                    %{
                      item: %{
                        label: "teak-bench",
                        collection: "northwind/marketplace-eu",
                        system: "ads.example.com",
                        path: "teak-bench"
                      },
                      before: %{value: "1.60", currency: "EUR", unit: nil},
                      now: %{value: "1.20", currency: "EUR", unit: nil}
                    },
                    %{
                      item: %{
                        label: "outdoor-lighting",
                        collection: "outdoor-lighting",
                        system: nil,
                        path: nil
                      },
                      before: nil,
                      now: "paused"
                    }
                  ]
                }}

      assert Outputs.delivery(version(%{delivery: :delivered, delivery_reply: %{}}), %{}, %{}) ==
               {:delivered, %{action: nil, applied: []}}
    end

    test "reads no applied things for a failed version that keeps an earlier reply" do
      reply = %{"action" => "created", "applied" => [%{"item" => %{"collection" => "c"}}]}

      failed =
        version(%{delivery: :failed, delivery_failure: :refused, delivery_reply: reply})

      assert {:failed, :refused, _failure} = Outputs.delivery(failed, %{}, %{})
    end

    test "names the member that an invalid delivery is about" do
      failed =
        version(%{delivery: :failed, delivery_failure: :invalid, delivery_detail: "#/text"})

      assert Outputs.delivery(failed, schema!("reply"), pull_request()) ==
               {:failed, :invalid,
                %{member: "Reply", destination: "northwind/storefront", detail: nil}}

      assert {:failed, :invalid, %{member: nil}} =
               Outputs.delivery(%{failed | delivery_detail: "#"}, schema!("reply"), %{})
    end

    test "has no member for the other reasons, and the destination from the version's target" do
      for reason <- [:refused, :not_permitted, :unreachable, :target_gone, :too_long] do
        failed =
          version(%{delivery: :failed, delivery_failure: reason, delivery_detail: "Body blocked"})

        detail = if reason in [:refused, :too_long], do: "Body blocked"

        assert Outputs.delivery(failed, schema!("reply"), %{
                 "target" => %{"collection" => "northwind/returns"}
               }) ==
                 {:failed, reason,
                  %{member: nil, destination: "northwind/returns", detail: detail}}
      end
    end

    test "has the detail of a refusal or a text too long, cut at 1024 characters" do
      failed = version(%{delivery: :failed, delivery_failure: :refused})
      assert {:failed, :refused, %{detail: nil}} = Outputs.delivery(failed, %{}, %{})

      long = String.duplicate("a", 1100)
      failed = %{failed | delivery_detail: long}
      assert {:failed, :refused, %{detail: detail}} = Outputs.delivery(failed, %{}, %{})
      assert String.length(detail) == 1024
    end

    test "reads a reply that is nil, or members of the wrong shape, as no data" do
      for reply <- [nil, %{"applied" => "x"}, %{"action" => 3, "applied" => [4]}] do
        assert Outputs.delivery(version(%{delivery: :delivered, delivery_reply: reply}), %{}, %{}) ==
                 {:delivered, %{action: nil, applied: []}}
      end

      assert {:delivered, %{action: nil}} = Outputs.delivery(%{delivery: :delivered}, %{}, %{})
    end

    test "cuts an action and a value at 1024 characters, and the list at 100 things" do
      long = String.duplicate("a", 1100)
      applied = List.duplicate(%{"item" => %{"collection" => "c"}, "now" => long}, 101)
      reply = %{"action" => long, "applied" => applied}

      assert {:delivered, %{action: action, applied: applied}} =
               Outputs.delivery(version(%{delivery: :delivered, delivery_reply: reply}), %{}, %{})

      assert String.length(action) == 1024 and length(applied) == 100
      assert String.length(hd(applied).now) == 1024
    end

    test "reads an invalid delivery with no detail as the whole version" do
      schema = schema!("reply")

      for failed <- [
            version(%{delivery: :failed, delivery_failure: :invalid}),
            %{delivery: :failed, delivery_failure: :invalid}
          ] do
        assert Outputs.delivery(failed, schema, %{}) ==
                 {:failed, :invalid, %{member: nil, destination: nil, detail: nil}}
      end
    end

    test "is nil for a state that is not read" do
      assert Outputs.delivery(%{delivery: :other}, %{}, %{}) == nil
      assert Outputs.delivery(%{delivery: :failed}, %{}, %{}) == nil
      assert Outputs.delivery(%{delivery: :failed, delivery_failure: nil}, %{}, %{}) == nil
      assert Outputs.delivery(%{}, %{}, %{}) == nil
    end
  end

  describe "the fixture" do
    test "has a line pattern that is a valid regex" do
      %{"$defs" => %{"line" => %{"pattern" => pattern}}} = schema!("pull-request")
      # PCRE has no \\uXXXX escape: write each as \\x{XXXX}.
      regex = Regex.replace(~r/\\u([0-9a-f]{4})/, pattern, "\\x{\\1}")

      assert {:ok, regex} = Regex.compile(regex, "u")
      assert Regex.match?(regex, "A line of text")
      refute Regex.match?(regex, "two\nlines")
      refute Regex.match?(regex, <<0xE0020::utf8>>)
      assert Regex.match?(regex, <<0x1F600::utf8>>)
    end
  end

  describe "the limits of a stored version" do
    test "cuts a table at 500 rows" do
      changes = for n <- 1..501, do: %{"item" => %{"collection" => "k#{n}"}}

      content = %{"target" => %{"collection" => "t"}, "text" => "x", "changes" => changes}
      %{rows: rows} = Outputs.read(schema!("bid-changes"), content)

      assert %{value: %{rows: table}} = Outputs.first_row(rows, :table)
      assert length(table) == 500
    end

    test "cuts a table of 600 rows to the first 500" do
      changes = for n <- 1..600, do: %{"item" => %{"collection" => "k#{n}"}}

      content = %{"target" => %{"collection" => "t"}, "text" => "x", "changes" => changes}
      %{rows: rows} = Outputs.read(schema!("bid-changes"), content)

      assert %{value: %{rows: table}} = Outputs.first_row(rows, :table)
      assert length(table) == 500
      assert [%{label: "k1"} | _] = hd(table)
      assert [%{label: "k500"} | _] = List.last(table)
    end

    test "reads a title that is empty as :other" do
      schema = %{"properties" => %{"t" => prim("title", "T")}}
      assert %{rows: [%{value: {:other, ""}}]} = Outputs.read(schema, %{"t" => ""})
    end

    test "reads a plain value that is a map or a boolean as :other" do
      schema = %{"properties" => %{"a" => %{"title" => "A"}, "b" => %{"title" => "B"}}}

      assert %{rows: [%{value: {:other, %{"x" => 1}}}, %{value: {:other, true}}]} =
               Outputs.read(schema, %{"a" => %{"x" => 1}, "b" => true})
    end

    test "reads earlier_commits that is negative or not an integer as 0" do
      for earlier <- [-5, "40", 1.5, nil] do
        assert %{count: 2, earlier: 0} =
                 commits_value(pull_request(%{"earlier_commits" => earlier}))
      end
    end

    test "keeps a property that is not an object out of the members" do
      schema = %{"properties" => %{"a" => %{"title" => "A"}, "b" => "x", "c" => nil}}
      assert schema |> Outputs.members() |> Enum.map(& &1.name) == ["a"]
    end

    test "reads content that is a list as no rows" do
      assert Outputs.read(schema!("reply"), [1]) == %{rows: [], target: nil}
    end

    test "keeps a member named steps as a row where nothing is marked pushed-commits" do
      schema = %{"properties" => %{"steps" => %{"title" => "Steps", "type" => "string"}}}

      assert %{rows: [%{title: "Steps", value: "one"}]} =
               Outputs.read(schema, %{"steps" => "one"})
    end
  end

  describe "destination_label/1" do
    test "is the collection of the target" do
      assert Outputs.destination_label(pull_request()) == "northwind/storefront"
    end

    test "is the address path when the target has one, as the Target row" do
      target = %{
        "collection" => "northwind/returns",
        "address" => %{"system" => "s", "path" => "4821"}
      }

      assert Outputs.destination_label(%{"target" => target}) == "4821"

      schema = %{"properties" => %{"target" => prim("reference", "Target")}}

      assert %{rows: [%{value: %{label: "4821"}}], target: "4821"} =
               Outputs.read(schema, %{"target" => target})
    end

    test "is nil for an address that is not an object or has a path over 200 characters" do
      long = String.duplicate("p", 201)

      for address <- ["x", %{"system" => "s"}, %{"system" => "s", "path" => long}] do
        target = %{"collection" => "c", "address" => address}
        assert Outputs.destination_label(%{"target" => target}) == nil
      end
    end

    test "is nil when the version has no valid target" do
      assert Outputs.destination_label(%{}) == nil
      assert Outputs.destination_label(%{"target" => %{"collection" => 3}}) == nil
    end
  end
end
