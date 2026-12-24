defmodule Apiary.Repo.Migrations.LetATierChooseAFamily do
  use Ecto.Migration

  # A tier of a model choice's tier map, and of a fallback's, may choose the newest model
  # of a family: an object with `family` in place of `model`. `model_choice_tiers_valid/1`,
  # the check of `model_choices.tiers` and `model_choice_fallbacks.tiers`, accepts it. The
  # rows already stored pass the wider check, so none is read again.
  #
  # Rolled back, the check accepts `model` alone again, and the migration deletes each
  # fallback and each model choice with a tier that chooses a family.

  def up, do: execute(tiers_valid(~w(model family)))

  def down do
    for table <- ~w(model_choice_fallbacks model_choices) do
      execute("DELETE FROM #{table} WHERE jsonb_path_exists(tiers, '$.*.family')")
    end

    execute(tiers_valid(~w(model)))
  end

  # The function of `20261118120000_name_the_model_tier_balanced.exs`, whose object has
  # exactly one of the members `chosen`, `model` or `family`.
  defp tiers_valid(chosen) do
    names = Enum.map_join(chosen, ", ", &"'#{&1}'")

    """
    CREATE OR REPLACE FUNCTION model_choice_tiers_valid(tiers jsonb)
    RETURNS boolean LANGUAGE sql IMMUTABLE
    SET search_path = pg_catalog AS $$
      SELECT CASE
        WHEN tiers IS NULL THEN true
        WHEN jsonb_typeof(tiers) <> 'object' OR tiers = '{}'::jsonb THEN false
        ELSE NOT EXISTS (
          SELECT 1 FROM jsonb_each(tiers) AS t(tier, entry)
          WHERE t.tier NOT IN ('light', 'balanced', 'thinking')
            OR NOT COALESCE(
              CASE jsonb_typeof(t.entry)
                WHEN 'string' THEN (t.entry #>> '{}') ~ '^[A-Za-z0-9][!-~]{0,199}$'
                WHEN 'object' THEN
                  (SELECT count(*) = 1 FROM jsonb_each(t.entry) AS c(name, value)
                    WHERE c.name IN (#{names})
                      AND jsonb_typeof(c.value) = 'string'
                      AND (c.value #>> '{}') ~ CASE c.name
                        WHEN 'family' THEN '^[a-z0-9][a-z0-9._-]{0,63}$'
                        ELSE '^[A-Za-z0-9][!-~]{0,199}$' END)
                  AND (NOT (t.entry ? 'effort')
                    OR (jsonb_typeof(t.entry -> 'effort') = 'string'
                      AND (t.entry ->> 'effort') ~ '^[a-z][a-z0-9-]{0,31}$'))
                  AND (SELECT count(*) = 1 FROM jsonb_object_keys(t.entry) AS k(name)
                    WHERE k.name <> 'effort')
                ELSE false
              END,
              false))
      END
    $$
    """
  end
end
