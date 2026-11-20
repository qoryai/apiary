defmodule Apiary.Repo.Migrations.RefuseFormatCharactersInAMachineTypeName do
  use Ecto.Migration

  # The check refuses a machine type name that has a character `Apiary.Names.refused?/1`
  # refuses. Those are the control characters (Cc), the format characters (Cf) except
  # U+200C and U+200D, and U+2028 and U+2029. Postgres regular expressions have no
  # `\p{Cf}`, so the ranges are written out.
  # shortcut: the Cf ranges are those of the Unicode version that Erlang's regular
  # expressions use; replace them when a newer Unicode version adds a format character.
  @refused "\\x01-\\x1f\\x7f-\\x9f\\u00ad\\u0600-\\u0605\\u061c\\u06dd\\u070f" <>
             "\\u0890\\u0891\\u08e2\\u180e\\u200b\\u200e\\u200f\\u2028\\u2029" <>
             "\\u202a-\\u202e\\u2060-\\u2064\\u2066-\\u206f\\ufeff\\ufff9-\\ufffb" <>
             "\\U000110bd\\U000110cd\\U00013430-\\U0001343f\\U0001bca0-\\U0001bca3" <>
             "\\U0001d173-\\U0001d17a\\U000e0001\\U000e0020-\\U000e007f"

  def up do
    drop constraint(:machine_types, :machine_types_name_check)

    create constraint(:machine_types, :machine_types_name_check,
             check: "char_length(name) BETWEEN 1 AND 100 AND name !~ '[#{@refused}]'"
           )
  end

  def down do
    drop constraint(:machine_types, :machine_types_name_check)

    create constraint(:machine_types, :machine_types_name_check,
             check:
               "char_length(name) BETWEEN 1 AND 100 AND name !~ '[\\x01-\\x1f\\x7f\\u2028\\u2029]'"
           )
  end
end
