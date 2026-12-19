defmodule ApiaryWeb.ConnectionLive.Rules do
  @moduledoc """
  What a connection's row may ask of the policy, for the run's Network access tab and for
  the workspace's Network access page (and a target's tab).

  A row's **rule option**, the rule it may ask the policy for or why it may ask for none,
  is derived from the effective policy the page holds, never by a query per row: whether
  the row can ask for an allow or a deny, whether a locked rule of the workspace decides
  its host, whether the wall refused it (no rule changes that), or whether a rule now in
  force already answers what the row recorded. The record is never rewritten: a row that
  was denied stays denied, and a rule that answers it is said on a separate line
  (`after_line/3`).

  Everything a row carries is Forager's input. A host is put through the policy's
  grammar before it is compared with a rule, and nothing here becomes an atom.

  All of it is `security`'s: a page of an instance without it asks nothing here, and its
  rows have no rule option.
  """

  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  alias Apiary.Policy
  alias Apiary.Policy.{Above, Effective, Entry, Grammar, RequiredHosts}
  alias Apiary.Runs.PathPattern
  alias ApiaryWeb.TargetComponents

  ## Paths of the policy pages

  @doc """
  The page of one version of the baseline (`nil`) or of a target (an `Apiary.Runs.Target`,
  or anything with its `public_id`): the workspace's policy page, or the target's Policy
  tab, by its public id (`ApiaryWeb.TargetComponents.target_path/3`).
  """
  def version_path(scope, target, n, query \\ %{})

  def version_path(scope, nil, n, query),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/policy/versions/#{n}?#{query}"

  def version_path(scope, target, n, query),
    do:
      TargetComponents.target_path(scope, target, ["policy", "versions", to_string(n)]) <>
        query_string(query)

  @doc """
  The rule of `host` in the Network access section of the workspace's policy page (`nil`)
  or of a target's Policy tab (`target`, with its `public_id`), which lands on the page of
  the list that holds it.
  """
  def rule_path(scope, target, host)

  def rule_path(scope, nil, host),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/policy?#{%{"rule" => host}}"

  def rule_path(scope, target, host),
    do:
      TargetComponents.target_path(scope, target, ["policy"]) <>
        query_string(%{"rule" => host})

  defp query_string(query) when query == %{}, do: ""
  defp query_string(query), do: "?" <> URI.encode_query(query)

  @doc """
  locks/2 is who locked the rule of each of `hosts` and when, `%{host => %{by:, at:}}`,
  from the newest page of the workspace's history: one read, none for no host, and a host
  locked further back than that page is absent.
  """
  def locks(_scope, []), do: %{}

  def locks(scope, hosts) do
    changes = scope |> Policy.list_changes(nil, 1) |> Map.get(:items, [])

    for %{action: "rule_locked", subject: host} = change <- changes,
        host in hosts,
        reduce: %{} do
      locks ->
        Map.put_new(locks, host, %{
          by: ApiaryWeb.People.email(change.changed_by),
          at: change.inserted_at
        })
    end
  end

  ## Versions

  @doc """
  The version a digest names for the target (or the baseline, `nil`): `%{n, digest,
  scope, target_id, label, path, rendered_at}`, or nil when this workspace rendered
  nothing with that digest. A digest of a document composed for a run names the version
  it was composed from, the one in force when the same bytes came from several; a digest
  a version was stored under always names that version (`Apiary.Policy.policy_digest/2`).
  Two indexed reads. `shared` as
  `version_of/4` takes it.
  """
  def version(scope, target, digest, shared \\ nil)

  def version(_scope, _target, digest, _shared) when not is_binary(digest), do: nil

  def version(scope, target, digest, shared) do
    case Policy.configuration_for_digest(scope, target, Policy.policy_digest(scope, digest)) do
      {:ok, configuration} -> version_of(scope, configuration, target, shared)
      _ -> nil
    end
  end

  @doc """
  A run configuration as the pages here name a version. Versions count per holder, the
  baseline's apart from each target's, so every version is named with its `label`:
  "workspace baseline", or the target in its notation when `target` is the one the
  configuration is of (`version_label/3`). Its `path` is in `scope`'s workspace: the
  target's Policy tab for a target's version, the target read when it is not `target`,
  and nil when it cannot be. `shared` is said of `target`'s path (`version_label/3`).
  """
  def version_of(scope, configuration, target \\ nil, shared \\ nil) do
    holder = holder(scope, configuration.target_id, target)

    %{
      n: configuration.version,
      digest: configuration.digest,
      scope: if(configuration.target_id, do: :target, else: :workspace),
      target_id: configuration.target_id,
      label: version_label(configuration.target_id, target, shared),
      rendered_at: configuration.rendered_at,
      path:
        if(configuration.target_id && is_nil(holder),
          do: nil,
          else: version_path(scope, holder, configuration.version)
        )
    }
  end

  defp holder(_scope, nil, _target), do: nil
  defp holder(_scope, id, %{id: id} = target), do: target

  defp holder(scope, id, _target) do
    case Policy.get_target(scope, id) do
      {:ok, target} -> target
      _ -> nil
    end
  end

  @doc """
  The words that say whose numbering a version is in: the workspace's policy, or the
  target in its notation, its path, and its system before it only where `shared` (a
  boolean, or the workspace's shared paths) says its path is shared
  (`ApiaryWeb.TargetComponents.target_label/3`). A caller that does not say names it in
  full, `system/path`. Its system and its path are shown as a page shows a target's
  (`ApiaryWeb.RunComponents.shown_target_label/3`).
  """
  def version_label(id, target, shared \\ nil)
  def version_label(nil, _target, _shared), do: gettext("the workspace's policy")

  def version_label(id, %{id: id, system: system, path: path}, nil),
    do: ApiaryWeb.RunComponents.shown_target_label(system, path, true)

  def version_label(id, %{id: id, system: system, path: path}, shared),
    do: ApiaryWeb.RunComponents.shown_target_label(system, path, shared)

  def version_label(_id, _target, _shared), do: gettext("target")

  @doc """
  `Policy.digests/2`, whatever shape it answers in, as `%{in_force, reported, applied,
  drift}`; every value nil and no drift when the domain refuses.
  """
  def digests(scope, run) do
    case Policy.digests(scope, run) do
      %{in_force: _} = digests -> digests
      _refused -> %{in_force: nil, reported: nil, applied: nil, drift: false}
    end
  end

  ## Rule options

  @doc """
  The rule the row may ask the policy for, or why it may ask for none, which is what the
  row's slot holds: `%{rule_option:, host:, entry:}` with `rule_option` one of
  `:can_allow`, `:can_deny`, `:above_deny` (a deny of the level above the workspace
  covers the host: no rule of the workspace or of a target allows it), `:locked_deny`,
  `:locked_allow`, `:wall`, `:unnameable`, `{:rule_added, :allow | :deny}`. `entry` is
  the rule in force that decides the host, when one does; where it is the level above's,
  `above` (`%{name:, action:}`) says so. A `:can_allow` row carries `deny: true` when no
  rule decides its host: a host let through under observe, or denied by default under
  enforce, can be denied outright as well, so the policy is written while the record is
  read; and `allow_elsewhere` (`%{name:}`) where the level above allows only the hosts
  on its list, so an allow of the workspace or of a target would not be in force. `page` is
  `:run` or `:workspace`: on the workspace's page a row allowed by a rule the baseline
  does not hold (a target rule) can still be denied.

  `own` matters on the workspace's page, where the rows are weighed against the baseline
  alone: the hosts that target rules name (`own_hosts/1`), or `:unknown`.
  There a baseline rule is said to answer a row only when no target rule could be
  what decides it; otherwise the row keeps its button, since the baseline is not the whole
  answer.
  """
  def rule_option(row, effective, page \\ :run, own \\ [])

  def rule_option(row, %Effective{} = effective, page, own) do
    c = read(row)
    host = host(c.host)

    option =
      cond do
        wall?(c) ->
          %{rule_option: :wall, host: host, entry: nil}

        is_nil(host) ->
          %{rule_option: :unnameable, host: nil, entry: nil}

        needs_allow?(c) ->
          wants_allow(effective, host, c.path, own_touches?(own, host, page))

        true ->
          wants_deny(effective, host, c.path, page, own_touches?(own, host, page))
      end

    above(option, effective)
  end

  def rule_option(_row, _effective, _page, _own),
    do: %{rule_option: :unnameable, host: nil, entry: nil}

  # What the level above the workspace says of the row (`Apiary.Policy.Above`): `above`,
  # `%{name:, action:}`, where its rule decides the host, so the row says so instead of
  # the rule's name; and `allow_elsewhere`, `%{name:}`, on a row that could be allowed
  # where the level allows only its own hosts: an allow here would not be in force.
  defp above(option, %Effective{above: %Above{} = above}) do
    option =
      case option do
        %{entry: %Entry{source: :organisation, action: action}} ->
          Map.put(option, :above, %{name: above.name, action: action})

        _ ->
          option
      end

    if option.rule_option == :can_allow and not above.own_allows,
      do: Map.put(option, :allow_elsewhere, %{name: above.name}),
      else: option
  end

  defp above(option, _effective), do: option

  defp wants_allow(effective, host, path, own?) do
    cond do
      allowed_now?(effective, host, path) and not own? ->
        %{rule_option: {:rule_added, :allow}, host: host, entry: allow_entry(effective, host)}

      entry = above_deny(effective, host) ->
        %{rule_option: :above_deny, host: host, entry: entry}

      entry = locked(effective, host, :deny) ->
        %{rule_option: :locked_deny, host: host, entry: entry}

      entry = locked(effective, host, :allow) ->
        %{rule_option: :locked_allow, host: host, entry: entry}

      true ->
        # A deny rule that agrees with the record still decides the host: the row keeps
        # its Allow, so the decision can be turned, and no second deny is offered.
        entry = deny_entry(effective, host)
        %{rule_option: :can_allow, host: host, entry: entry, deny: is_nil(entry)}
    end
  end

  defp wants_deny(effective, host, path, page, own?) do
    cond do
      (entry = deny_entry(effective, host)) && not own? ->
        %{rule_option: {:rule_added, :deny}, host: host, entry: entry}

      entry = locked(effective, host, :allow) ->
        %{rule_option: :locked_allow, host: host, entry: entry}

      allowed_now?(effective, host, path) or page == :workspace ->
        %{rule_option: :can_deny, host: host, entry: allow_entry(effective, host)}

      true ->
        %{rule_option: :can_allow, host: host, entry: nil, deny: true}
    end
  end

  @doc """
  The rule option of a row on Network access and on a run's Network tab, given
  `Apiary.Policy.RequiredHosts.first_hosts`:
  `:required` where enforce lets the row through whatever the rules say, so no rule can
  change it; `rule_option` otherwise. The wall, a host no rule can name, a locked allow and
  a rule just added keep their option: each has what the row needs.
  """
  def required_option(%{rule_option: option} = rule_option, _row, _effective, _first)
      when option in [:wall, :unnameable, :locked_allow, {:rule_added, :allow}],
      do: rule_option

  def required_option(rule_option, row, %Effective{paths: paths}, first) do
    if RequiredHosts.covers?(first, paths, rule_option.host, read(row).path) do
      rule_option
      |> Map.take([:host, :entry])
      |> Map.put(:rule_option, :required)
    else
      rule_option
    end
  end

  @doc "Whether a target rule could be what decides `host`, from `own_hosts/1`."
  def own_touches?(own, host, page \\ :workspace)
  def own_touches?(_own, _host, :run), do: false
  def own_touches?(_own, nil, _page), do: false
  def own_touches?(:unknown, _host, :workspace), do: true

  def own_touches?(own, host, :workspace) when is_list(own),
    do: Enum.any?(own, &(Grammar.covers?(&1, host) or Grammar.covers?(host, &1)))

  def own_touches?(_own, _host, _page), do: false

  @doc """
  The hosts that the target rules of the workspace name, from the rules of every
  target that has any: one read for the list and one a target with rules, fifty
  of them at most. `:unknown` past that, and past the five hundred targets the list
  holds: then nothing is claimed of a row from the baseline alone.
  """
  def own_hosts(scope) do
    listed = Policy.list_targets(scope)
    with_rules = Enum.filter(listed, &(&1.rule_count > 0))

    if length(listed) >= 500 or length(with_rules) > 50 do
      :unknown
    else
      for %{target: target} <- with_rules,
          %{kind: "host", host: host} <- Policy.list_rules(scope, target),
          uniq: true,
          do: host
    end
  end

  @doc """
  What `Apiary.Policy.rule_from_connection/4` will make of a row in a holder whose
  effective policy is `effective`: `%{kind: :path, paths: held}` when the host is held to
  paths there and `path` is one (the path is added to them, or taken out), else
  `%{kind: :host, paths: held}`. The Network access pages give no path: a host row's rule
  is for the host on every path. The rule panel says this for the scope chosen, never
  for another.
  """
  def what(%Effective{} = effective, host, path) do
    held = held_paths(effective, host)
    %{kind: if(held && path not in [nil, ""], do: :path, else: :host), paths: held}
  end

  def what(_effective, _host, _path), do: nil

  @doc """
  What each pattern of an open host's paths may ask of the policy, given the host row's
  act (`rule_option/4` and what the page adds): `pattern => act` for the patterns that
  may ask anything, each act with the `path` its rule writes
  (`Apiary.Runs.PathPattern.rule_path/1`) and the row's `values` with the `pattern`.

  A pattern asks nothing where its host's row may not: the wall, a host no rule can name,
  a host enforce lets through whatever the rules say, a locked rule, a rule of the level
  above the workspace, or an allow only the level above can grant. Otherwise it offers
  Allow where its path is not allowed now (`:can_allow`), and Deny where its path is one
  of those the host is held to (`:can_deny`), as the policy can take it out again.
  """
  def pattern_acts(%{rule_option: option} = act, effective, paths)
      when option in [:can_allow, :can_deny, {:rule_added, :allow}, {:rule_added, :deny}] do
    if act[:above] || act[:allow_elsewhere] || is_nil(act.host) do
      %{}
    else
      for {pattern, _attempts} <- paths,
          path = PathPattern.rule_path(pattern),
          pattern_act = path && pattern_option(effective, act.host, path),
          into: %{} do
        {pattern,
         Map.merge(pattern_act, %{
           path: path,
           values: Map.put(act[:values] || %{}, "pattern", pattern)
         })}
      end
    end
  end

  def pattern_acts(_act, _effective, _paths), do: %{}

  defp pattern_option(effective, host, path) do
    held = held_paths(effective, host)

    cond do
      not allowed_now?(effective, host, path) ->
        %{rule_option: :can_allow, host: host, deny: false}

      is_list(held) and path in held ->
        %{rule_option: :can_deny, host: host}

      true ->
        nil
    end
  end

  @doc """
  What a rule made from a pattern does in a holder whose effective policy is `effective`:
  `%{kind: :path, paths: held}`, the paths the host is held to there; `[]` where the host
  is not allowed, so no path of it is; nil where it is reached on every path.
  """
  def pattern_what(%Effective{} = effective, host) do
    paths =
      case held_paths(effective, host) do
        nil -> if allowed_now?(effective, host, ""), do: nil, else: []
        held -> held
      end

    %{kind: :path, paths: paths}
  end

  def pattern_what(_effective, _host), do: nil

  @doc "Whether the target of this effective policy has a target rule that touches the host."
  def own_rule?(%Effective{entries: entries}, host) when is_binary(host) do
    Enum.any?(
      entries,
      &(&1.kind == :host and &1.source == :target and
          (Grammar.covers?(&1.host, host) or Grammar.covers?(host, &1.host)))
    )
  end

  def own_rule?(_effective, _host), do: false

  @doc """
  Every rule of the effective policy that touches the host, in force or not, as plain
  terms: what a rule panel saw when it opened. When it is not the same at the moment of
  sending, the policy changed under the reader, and nothing is sent.
  """
  def seen(%Effective{entries: entries}, host) when is_binary(host) do
    for entry <- entries,
        entry.kind == :host,
        Grammar.covers?(entry.host, host) or Grammar.covers?(host, entry.host) do
      {entry.source, entry.action, entry.host, entry.paths, entry.locked, entry.in_force}
    end
    |> Enum.sort()
  end

  def seen(_effective, _host), do: []

  @doc """
  A row that was denied and is now allowed by a rule added lately is a row a rule
  answered: once the run reloads, its last attempt is allowed by that rule and the record
  says so, and the line after must still say "In force in this run" with the link to the
  rule, not offer to deny it. So `:can_deny` on a row with denials becomes
  `{:rule_added, :allow}` while the rule's change is on the newest page of its history.
  """
  def answered(%{rule_option: :can_deny, entry: %Entry{} = entry} = rule_option, row, changes) do
    denied = Map.get(row, :denied) || 0

    if denied > 0 and change_for(entry, changes) != nil,
      do: %{rule_option | rule_option: {:rule_added, :allow}},
      else: rule_option
  end

  # The mirror: a row let through with no rule (observe) that a deny rule added lately
  # now decides is a row that rule answered, and its line says so, with the link to the
  # rule. A row that was denied already gains no line from a deny that agrees with it.
  def answered(
        %{rule_option: :can_allow, entry: %Entry{action: :deny} = entry} = rule_option,
        row,
        changes
      ) do
    if read(row).decision == "allowed" and change_for(entry, changes) != nil,
      do: %{rule_option | rule_option: {:rule_added, :deny}},
      else: rule_option
  end

  def answered(rule_option, _row, _changes), do: rule_option

  @doc """
  The words of the toast, from the rule the domain made. `where` is the holder the rule
  went to: `:workspace`, `:this_target`, or `{:target, label}` for a target named by its
  label (`version_label/3`).
  """
  def toast(rule, action, host, path, where) do
    pathed? = is_list(rule.paths) and path not in [nil, ""] and rule.action == "allow"
    # The path is a text Forager sent, shown as one is.
    path = if(is_binary(path), do: Apiary.ExternalText.line(path), else: path)

    cond do
      pathed? and action == :allow -> path_allowed(where, path, host)
      pathed? -> path_no_longer_allowed(where, path, host)
      rule.action == "deny" -> host_denied(where, host)
      true -> host_allowed(where, host)
    end
  end

  defp path_allowed(:workspace, path, host),
    do: gettext("%{path} on %{host} is allowed for the workspace.", path: path, host: host)

  defp path_allowed(:this_target, path, host),
    do: gettext("%{path} on %{host} is allowed for this target.", path: path, host: host)

  defp path_allowed({:target, label}, path, host),
    do:
      gettext("%{path} on %{host} is allowed for %{label}.", path: path, host: host, label: label)

  defp path_no_longer_allowed(:workspace, path, host),
    do:
      gettext("%{path} on %{host} is no longer allowed for the workspace.",
        path: path,
        host: host
      )

  defp path_no_longer_allowed(:this_target, path, host),
    do:
      gettext("%{path} on %{host} is no longer allowed for this target.", path: path, host: host)

  defp path_no_longer_allowed({:target, label}, path, host),
    do:
      gettext("%{path} on %{host} is no longer allowed for %{label}.",
        path: path,
        host: host,
        label: label
      )

  defp host_denied(:workspace, host),
    do: gettext("%{host} is denied for the workspace.", host: host)

  defp host_denied(:this_target, host),
    do: gettext("%{host} is denied for this target.", host: host)

  defp host_denied({:target, label}, host),
    do: gettext("%{host} is denied for %{label}.", host: host, label: label)

  defp host_allowed(:workspace, host),
    do: gettext("%{host} is allowed for the workspace.", host: host)

  defp host_allowed(:this_target, host),
    do: gettext("%{host} is allowed for this target.", host: host)

  defp host_allowed({:target, label}, host),
    do: gettext("%{host} is allowed for %{label}.", host: host, label: label)

  # A row wants an allow when its last attempt was denied, or was let through with no rule.
  defp needs_allow?(%{decision: "denied"}), do: true
  defp needs_allow?(%{decision: "allowed", rule: rule}) when rule in [nil, ""], do: true
  defp needs_allow?(_c), do: false

  defp wall?(%{rule: "wall:" <> _}), do: true
  defp wall?(%{path_rule: "wall:" <> _}), do: true
  defp wall?(_c), do: false

  @doc "The mode of the row's last attempt, from either page's row shape, or nil."
  def mode(row), do: Map.get(row, :mode) || Map.get(row, :last_mode)

  @doc "A row's host as a rule would name it, or nil when no rule can."
  def host(host) when is_binary(host) and byte_size(host) <= 255 do
    host = host |> String.downcase() |> String.trim_trailing(".")
    if Grammar.host?(host) and not Grammar.wildcard?(host), do: host
  end

  def host(_host), do: nil

  @doc "The paths the host is held to in the policy, or nil when it is reached on every path."
  def held_paths(%Effective{paths: paths}, host) when is_binary(host) do
    case Enum.find(paths, fn {key, _paths} -> Grammar.covers?(key, host) end) do
      {_key, held} -> held
      nil -> nil
    end
  end

  def held_paths(_effective, _host), do: nil

  # As the gateway decides: `deny` first, in either mode, then `allow`, then the paths.
  defp allowed_now?(%Effective{allow: allow, deny: deny} = effective, host, path) do
    not Grammar.matches?(deny, host) and Grammar.matches?(allow, host) and
      case held_paths(effective, host) do
        nil -> true
        held -> path in [nil, ""] or Enum.any?(held, &Grammar.path_matches?(&1, path))
      end
  end

  defp hosts(%Effective{entries: entries}),
    do: Enum.filter(entries, &(&1.kind == :host and &1.in_force))

  defp allow_entry(effective, host) do
    allows = Enum.filter(hosts(effective), &(&1.action == :allow))

    Enum.find(allows, &(&1.host == host)) ||
      Enum.find(allows, &Grammar.covers?(&1.host, host))
  end

  defp deny_entry(effective, host) do
    denies = Enum.filter(hosts(effective), &(&1.action == :deny))

    Enum.find(denies, &(&1.host == host)) ||
      Enum.find(denies, &Grammar.covers?(&1.host, host))
  end

  defp locked(effective, host, action) do
    Enum.find(
      hosts(effective),
      &(&1.locked and &1.source == :workspace and &1.action == action and
          Grammar.covers?(&1.host, host))
    )
  end

  # The deny of the level above the workspace that covers the host: nothing here allows
  # it, whatever the holder.
  defp above_deny(effective, host) do
    Enum.find(
      hosts(effective),
      &(&1.source == :organisation and &1.action == :deny and Grammar.covers?(&1.host, host))
    )
  end

  # Both spellings of a connection (see `ApiaryWeb.RunComponents.connection_row/1`).
  defp read(row) do
    %{
      host: Map.get(row, :host),
      path: Map.get(row, :path) || "",
      decision: Map.get(row, :decision) || Map.get(row, :last_decision),
      rule: Map.get(row, :rule) || Map.get(row, :last_rule),
      path_rule: Map.get(row, :path_rule) || Map.get(row, :last_path_rule)
    }
  end

  ## The line after

  @doc """
  The change that made the rule of `entry`, from the newest page of the history of the
  entry's scope: `%{action:, version:, by:, by_id:, at:}` or nil when it is further back,
  `action` being `"rule_added"` or `"rule_changed"`. Handed the pages already read, so a
  page of rows costs one read a scope.
  """
  def change_for(%Entry{} = entry, changes) when is_map(changes) do
    key = if entry.source == :target, do: :target, else: :workspace

    changes
    |> Map.get(key, [])
    |> Enum.find(
      &(&1.subject == entry.host and &1.action in ~w(rule_added rule_changed) and
          host_rule?(&1, entry.host))
    )
    |> case do
      nil ->
        nil

      change ->
        %{
          action: change.action,
          version: change.version_after,
          by: ApiaryWeb.People.email(change.changed_by),
          by_id: change.changed_by_id,
          at: change.inserted_at
        }
    end
  end

  def change_for(_entry, _changes), do: nil

  # A change made while the policy still named credentials may name one like a host; it
  # says nothing of the host's rule.
  defp host_rule?(%{after: %{"rules" => rules}}, host) when is_list(rules),
    do: Enum.any?(rules, &(&1["kind"] == "host" and &1["host"] == host))

  defp host_rule?(_change, _host), do: false

  @doc """
  The newest page of changes of each scope the entries of these rule options were
  written in: `%{workspace: [...], target: [...]}`. At most two reads, and none when no
  row has a rule to speak of.
  """
  def changes(scope, target, rule_options) do
    sources =
      for %{rule_option: rule_option, entry: %Entry{source: source}} <- rule_options,
          match?({:rule_added, _}, rule_option) or rule_option in [:can_deny, :can_allow],
          uniq: true,
          do: source

    for source <- sources, into: %{} do
      holder = if source == :target, do: target, else: nil
      key = if source == :target, do: :target, else: :workspace

      {key, Policy.list_changes(scope, holder, 1).items}
    end
  end
end
