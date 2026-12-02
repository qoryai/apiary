defmodule Apiary.Harnesses.SoftwareFactoryTemplateTest do
  # The software factory's process.yaml of the Qory harness, copied unchanged into
  # test/fixtures/harness/software-factory/ (its README has the harness commit), through the
  # checks that a workspace made from a template runs (`Apiary.Stacks.Sources`, and
  # `Apiary.Organisations` for the Qory harness), in their order.
  use ExUnit.Case, async: true

  alias Apiary.Artifacts.{CustomSchema, TemplateTypes}
  alias Apiary.Harnesses.Reader
  alias Apiary.Lingo.Domain
  alias Apiary.Processes

  @path Path.expand("../../fixtures/harness/software-factory/process.yaml", __DIR__)

  test "the harness's software factory template passes each check of a new workspace" do
    assert {:ok, template} = @path |> File.read!() |> Reader.template()

    assert Domain.known_type?(template.type)
    assert Processes.validate(template.process) == :ok
    assert TemplateTypes.check(template) == :ok

    assert Processes.check_type_settings(Domain.for_type(template.type), template.type_settings) ==
             :ok

    # TemplateTypes.check/1 builds each custom type's JSON Schema; this names the types.
    schemas =
      for %{"name" => name, "json_schema" => schema} <- template.artifact_types,
          do: {name, schema}

    assert length(schemas) >= 6
    for {name, schema} <- schemas, do: assert(CustomSchema.check(schema) == :ok, name)

    # Verify's output keeps its condition, which the stage runner reads.
    outputs =
      for stage <- template.process["stages"], output <- stage["outputs"] || [], do: output

    assert %{"type" => "verification", "required" => true, "unless" => %{"track" => "fast-track"}} in outputs
  end
end
