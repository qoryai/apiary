defmodule Apiary.Harnesses.SoftwareFactoryTemplateTest do
  # The software factory's process.yaml of the Qory harness, copied unchanged into
  # test/fixtures/harness/software-factory/ (its README has the harness commit), through the
  # checks of the template alone: Reader.template/1, Domain.known_type?/1,
  # Processes.validate/1, TemplateTypes.check/1, Processes.check_type_settings/2 and
  # CustomSchema.check/1 on each custom type's JSON Schema. It does not cover the check that
  # a harness source exports the template's stack, the database inserts of a new workspace,
  # or Update from harness: its match of the workspace's type, validate/3 with levels and
  # models, and the check of the save.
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
      for stage <- Processes.stages(template.process),
          output <- stage["outputs"] || [],
          do: output

    assert %{"type" => "verification", "required" => true, "unless" => %{"track" => "fast-track"}} in outputs

    # The five processes in rank order, each with its id; Build and Verify share a run.
    processes = Processes.processes(template.process)

    assert Enum.map(processes, & &1["name"]) ==
             [
               "Deliver",
               "Resolve conflicts",
               "Analyze feedback",
               "Fix failed checks",
               "Update from base"
             ]

    assert Enum.all?(processes, &(&1["id"] =~ ~r/^pr_[0-9a-hjkmnp-tv-z]{10}$/))

    shared =
      for stage <- Processes.stages(template.process), stage["shared_run"], do: stage["name"]

    assert Enum.take(shared, 2) == ["Build", "Verify"]
  end
end
