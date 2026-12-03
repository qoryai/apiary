defmodule Apiary.MachineTypes.NameMigrationTest do
  # The migration that removes the characters the next check refuses from machine type
  # names, run down and up again inside the test's transaction, which rolls it all back,
  # with that check (20261120100000) dropped and made again around it. A name without such
  # a character stays; a changed name that is blank becomes `Machine type`; a changed name
  # that matches another gets its key, then a number. It changes `machine_types` under
  # every other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log

  import Ecto.Query, only: [from: 2]

  @clean {20_261_120_095_000, Apiary.Repo.Migrations.RemoveRefusedCharactersFromMachineTypeNames,
          "remove_refused_characters_from_machine_type_names"}
  @check {20_261_120_100_000, Apiary.Repo.Migrations.RefuseFormatCharactersInAMachineTypeName,
          "refuse_format_characters_in_a_machine_type_name"}

  @options [log: false, migration_lock: false]

  setup_all do
    for {version, migration, name} <- [@clean, @check],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  defp names do
    Repo.all(from t in "machine_types", order_by: t.key, select: {t.key, t.name})
    |> Map.new()
  end

  test "names lose the refused characters, and a changed name that matches another gets its key" do
    down!(@check)
    down!(@clean)

    Repo.query!("DELETE FROM machine_types")
    long = String.duplicate("x", 95)

    for {key, name} <- [
          {"browser", "Browser tests"},
          {"browser-zw", "Browser​ tests"},
          {"blank-a", "​"},
          {"blank-b", "﻿­ ‌"},
          {"taken", "Machine type (blank-a)"},
          {"long-plain", long},
          {"long-zw", long <> "​"},
          {"gpu-c1", "Fast\u0096 box"},
          {"wide", "Wide​   box "},
          {"spaces", "Two  spaces"}
        ] do
      Repo.query!(
        "INSERT INTO machine_types (id, key, name, vcpus, memory_mib, disk_gib, arch, " <>
          "virtualization, inserted_at, updated_at) " <>
          "VALUES (gen_random_uuid(), $1, $2, 2, 4096, 30, 'amd64', false, now(), now())",
        [key, name]
      )
    end

    up!(@clean)
    up!(@check)

    assert names() == %{
             "browser" => "Browser tests",
             "browser-zw" => "Browser tests (browser-zw)",
             "blank-a" => "Machine type (blank-a 2)",
             "blank-b" => "Machine type (blank-b)",
             "taken" => "Machine type (blank-a)",
             "long-plain" => long,
             "long-zw" => String.duplicate("x", 90) <> " (long-zw)",
             "gpu-c1" => "Fast box",
             "wide" => "Wide box",
             "spaces" => "Two  spaces"
           }

    assert String.length(names()["long-zw"]) == 100
  end
end
