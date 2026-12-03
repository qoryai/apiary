defmodule Apiary.Repo.Migrations.RemoveRefusedCharactersFromMachineTypeNames do
  use Ecto.Migration

  # Makes every machine type name pass the check of the next migration, 20261120100000,
  # which refuses control and format characters that the check before it allowed, such as
  # C1 controls and zero-width spaces. Only a name with such a character changes:
  #
  # - each refused character is removed, each run of white space becomes one space, and
  #   the spaces at both ends go;
  # - a name left empty, or with only spaces, U+200C and U+200D, becomes `Machine type`;
  # - when the result matches another name, ignoring case (a name that does not change,
  #   or the result for another changed name), it becomes `<result> (<key>)`, with the
  #   result cut so that the name has at most 100 characters. If that name is taken too,
  #   it becomes `<result> (<key> 2)`, then 3, and so on.
  #
  # The names change one at a time, in the order of their keys, so the unique index on
  # `lower(name)` holds after each change. A key has only `a-z`, `0-9` and `-`
  # (`machine_types_key_check`), so the suffix has no refused character. Rolled back,
  # nothing changes: the removed characters cannot come back.

  # The refused characters of 20261120100000 (`@refused`), copied from it.
  @refused "\\x01-\\x1f\\x7f-\\x9f\\u00ad\\u0600-\\u0605\\u061c\\u06dd\\u070f" <>
             "\\u0890\\u0891\\u08e2\\u180e\\u200b\\u200e\\u200f\\u2028\\u2029" <>
             "\\u202a-\\u202e\\u2060-\\u2064\\u2066-\\u206f\\ufeff\\ufff9-\\ufffb" <>
             "\\U000110bd\\U000110cd\\U00013430-\\U0001343f\\U0001bca0-\\U0001bca3" <>
             "\\U0001d173-\\U0001d17a\\U000e0001\\U000e0020-\\U000e007f"

  # The Unicode white space characters that `@refused` leaves.
  @space " \\u00a0\\u1680\\u2000-\\u200a\\u202f\\u205f\\u3000"

  def up do
    execute """
    DO $$
    DECLARE
      r record;
      candidate text;
      suffix text;
      attempt integer;
    BEGIN
      FOR r IN
        WITH changed AS (
          SELECT id, key,
            btrim(
              regexp_replace(regexp_replace(name, '[#{@refused}]', '', 'g'), '[#{@space}]+', ' ', 'g'),
              ' '
            ) AS cleaned
          FROM machine_types
          WHERE name ~ '[#{@refused}]'
        ),
        named AS (
          SELECT id, key,
            CASE WHEN regexp_replace(cleaned, '[ \\u200c\\u200d]', '', 'g') = ''
              THEN 'Machine type' ELSE cleaned END AS cleaned
          FROM changed
        )
        SELECT n.id, n.key, n.cleaned,
          EXISTS (
            SELECT 1 FROM machine_types m
            WHERE m.name !~ '[#{@refused}]' AND lower(m.name) = lower(n.cleaned)
          ) OR EXISTS (
            SELECT 1 FROM named o WHERE o.id <> n.id AND lower(o.cleaned) = lower(n.cleaned)
          ) AS collides
        FROM named n
        ORDER BY n.key
      LOOP
        candidate := CASE WHEN r.collides THEN NULL ELSE r.cleaned END;
        attempt := 1;

        WHILE candidate IS NULL OR EXISTS (
          SELECT 1 FROM machine_types WHERE id <> r.id AND lower(name) = lower(candidate)
        ) LOOP
          suffix := ' (' || r.key || CASE WHEN attempt = 1 THEN '' ELSE ' ' || attempt END || ')';
          candidate := btrim(left(r.cleaned, 100 - char_length(suffix)), ' ') || suffix;
          attempt := attempt + 1;
        END LOOP;

        UPDATE machine_types SET name = candidate, updated_at = now() WHERE id = r.id;
      END LOOP;
    END
    $$
    """
  end

  def down, do: :ok
end
