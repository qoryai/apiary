defmodule Apiary.Repo.Migrations.KeepMembersKeys do
  use Ecto.Migration

  # A member key acts as one person, by a signed request of `qory`. It is an access key of a
  # node of the kind `member`: one node for each person, with no organisation and no
  # workspace, which holds that person's member keys, as the diagnostics node holds the
  # diagnostics keys. The person is the node's `user_id`.
  #
  # - `nodes_kind_check` takes `member`, and `nodes_public_id_check` its prefix, `mb_`.
  # - `nodes_instance_limit_check`: it has no instance limit.
  # - `nodes_gateway_choice_check`: it chooses no gateway.
  # - `nodes_place_check`: it never has an organisation, so never a workspace either.
  # - `nodes_user_check`: a member node, and only a member node, names its person.
  # - `nodes_member_index`: one in use for each person.
  #
  # The checks are added NOT VALID, so the change scans no row under a lock that blocks
  # writes to the table; `20261228100100_validate_the_member_checks` validates them.
  @public_id "^(nd|np|ng|na|dg|mb)_[0-9a-hjkmnp-tv-z]{16}$"
  @before_public_id "^(nd|np|ng|na|dg)_[0-9a-hjkmnp-tv-z]{16}$"
  @checks ~w(nodes_kind_check nodes_public_id_check nodes_instance_limit_check
             nodes_gateway_choice_check nodes_place_check)

  def up do
    alter table(:nodes) do
      add :user_id, references(:users, type: :binary_id, on_delete: :nothing)
    end

    for name <- @checks do
      execute "ALTER TABLE nodes DROP CONSTRAINT #{name}"
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_kind_check
      CHECK (kind IN ('node', 'pool', 'gateway', 'adapter', 'diagnostics', 'member')) NOT VALID
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_public_id_check CHECK (
      public_id ~ '#{@public_id}' AND
      (kind = 'node') = (public_id LIKE 'nd\\_%') AND
      (kind = 'pool') = (public_id LIKE 'np\\_%') AND
      (kind = 'gateway') = (public_id LIKE 'ng\\_%') AND
      (kind = 'adapter') = (public_id LIKE 'na\\_%') AND
      (kind = 'diagnostics') = (public_id LIKE 'dg\\_%') AND
      (kind = 'member') = (public_id LIKE 'mb\\_%')
    ) NOT VALID
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_instance_limit_check CHECK (
      (kind = 'node' AND instance_limit IS NOT DISTINCT FROM 1) OR
      (kind = 'pool' AND (instance_limit IS NULL OR instance_limit BETWEEN 1 AND 10000)) OR
      (kind IN ('gateway', 'adapter', 'diagnostics', 'member') AND instance_limit IS NULL)
    ) NOT VALID
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_gateway_choice_check CHECK (
      gateway_choice IN ('direct', 'default', 'named') AND
      (gateway_id IS NULL OR gateway_choice = 'named') AND
      (kind NOT IN ('gateway', 'adapter', 'diagnostics', 'member') OR gateway_choice = 'direct')
    ) NOT VALID
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_place_check CHECK (
      (workspace_id IS NULL OR organisation_id IS NOT NULL) AND
      (kind <> 'node' OR workspace_id IS NOT NULL) AND
      (kind NOT IN ('adapter', 'diagnostics', 'member') OR organisation_id IS NULL) AND
      (kind <> 'pool' OR workspace_id IS NOT NULL OR organisation_id IS NULL)
    ) NOT VALID
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_user_check
      CHECK ((kind = 'member') = (user_id IS NOT NULL)) NOT VALID
    """

    create unique_index(:nodes, [:user_id],
             where: "kind = 'member' AND deleted_at IS NULL",
             name: :nodes_member_index
           )
  end

  # Rolled back, no node may be of the kind `member`. The rollback refuses while one is
  # there, deleted ones included, rather than delete it with its keys.
  def down do
    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM nodes WHERE kind = 'member') THEN
        RAISE EXCEPTION 'nodes holds a member node: delete its row and its keys before rolling this back';
      END IF;
    END
    $$
    """)

    drop index(:nodes, [:user_id], name: :nodes_member_index)
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_user_check"

    for name <- @checks do
      execute "ALTER TABLE nodes DROP CONSTRAINT #{name}"
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_kind_check
      CHECK (kind IN ('node', 'pool', 'gateway', 'adapter', 'diagnostics'))
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_public_id_check CHECK (
      public_id ~ '#{@before_public_id}' AND
      (kind = 'node') = (public_id LIKE 'nd\\_%') AND
      (kind = 'pool') = (public_id LIKE 'np\\_%') AND
      (kind = 'gateway') = (public_id LIKE 'ng\\_%') AND
      (kind = 'adapter') = (public_id LIKE 'na\\_%') AND
      (kind = 'diagnostics') = (public_id LIKE 'dg\\_%')
    )
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_instance_limit_check CHECK (
      (kind = 'node' AND instance_limit IS NOT DISTINCT FROM 1) OR
      (kind = 'pool' AND (instance_limit IS NULL OR instance_limit BETWEEN 1 AND 10000)) OR
      (kind IN ('gateway', 'adapter', 'diagnostics') AND instance_limit IS NULL)
    )
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_gateway_choice_check CHECK (
      gateway_choice IN ('direct', 'default', 'named') AND
      (gateway_id IS NULL OR gateway_choice = 'named') AND
      (kind NOT IN ('gateway', 'adapter', 'diagnostics') OR gateway_choice = 'direct')
    )
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_place_check CHECK (
      (workspace_id IS NULL OR organisation_id IS NOT NULL) AND
      (kind <> 'node' OR workspace_id IS NOT NULL) AND
      (kind NOT IN ('adapter', 'diagnostics') OR organisation_id IS NULL) AND
      (kind <> 'pool' OR workspace_id IS NOT NULL OR organisation_id IS NULL)
    )
    """

    alter table(:nodes) do
      remove :user_id
    end
  end
end
