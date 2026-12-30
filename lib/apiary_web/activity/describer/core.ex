defmodule ApiaryWeb.Activity.Describer.Core do
  @moduledoc """
  The core's words for the Activity page (`ApiaryWeb.Activity.Describer`): the actions of
  the organisation, its members and invitations, its workspaces, their access keys, nodes,
  runs, retention, security policy, stored secrets and variables, model choices, time
  limits, the trail's pruning and the instance's commands. The page asks it after the
  edition's describer, and it says nil for an action it does not know, as it does for the
  edition's.
  """

  @behaviour ApiaryWeb.Activity.Describer

  use Gettext, backend: ApiaryWeb.Gettext
  use ApiaryWeb, :verified_routes

  import ApiaryWeb.RichText, only: [rich_gettext: 2, rich_ngettext: 4]
  import ApiaryWeb.Activity.Describer, only: [text: 1, from_to: 2]

  alias Apiary.{Access, Adapters, Features}
  alias Apiary.ModelKeys.Identity
  alias ApiaryWeb.{Format, People, SourceComponents}
  alias ApiaryWeb.InstanceLive.Features, as: FeaturesPage

  # What `connection.write` was before its split: an integration, a service, a runtime or a
  # model provider. The entries stored before the split are under `connection.write`.
  @connection_writes [:"connection.write", :"provider.write", :"runtime.write"]
  @choice_writes [:"model_choice.write" | @connection_writes]
  @sign_in_causes Apiary.ModelKeys.Login.causes()

  @impl true
  def label(:"organisation.create"), do: gettext("Organisation created")
  def label(:"organisation.rename"), do: gettext("Organisation renamed")
  def label(:"organisation.delete"), do: gettext("Organisation deleted")
  def label(:"organisation.restore"), do: gettext("Organisation's deletion cancelled")
  def label(:"member.invite"), do: gettext("Member invited")
  def label(:"member.change_level"), do: gettext("Member's level changed")
  def label(:"member.remove"), do: gettext("Member removed")
  def label(:"invitation.revoke"), do: gettext("Invitation revoked")
  def label(:"invitation.renew"), do: gettext("Invitation renewed")
  def label(:"invitation.accept"), do: gettext("Invitation accepted")
  def label(:"instance_admin.grant"), do: gettext("Owner made on Qory Apiary")
  def label(:"instance_admin.revoke"), do: gettext("Owner made a member on Qory Apiary")
  def label(:"account.password_link"), do: gettext("Password link made")
  def label(:"instance.mail_save"), do: gettext("Mail settings saved")
  def label(:"instance.mail_resend"), do: gettext("Mail test link sent again")
  def label(:"instance.mail_on"), do: gettext("Mail turned on")
  def label(:"instance.rename"), do: gettext("Name in the header changed")
  def label(:"instance.configure"), do: gettext("Configuration changed")
  def label(:"instance.support_save"), do: gettext("Support address saved")
  def label(:"instance.features_save"), do: gettext("Features saved")
  def label(:"connected_application.create"), do: gettext("Application added")
  def label(:"connected_application.edit"), do: gettext("Application changed")
  def label(:"connected_application.delete"), do: gettext("Application removed")
  def label(:"member.suspend"), do: gettext("Member suspended")
  def label(:"member.activate"), do: gettext("Member activated")
  def label(:"audit.prune"), do: gettext("Activity pruned")
  def label(:"workspace.create"), do: gettext("Workspace created")
  def label(:"workspace.rename"), do: gettext("Workspace renamed")
  def label(:"workspace.delete"), do: gettext("Workspace deleted")
  def label(:"workspace.restore"), do: gettext("Workspace's deletion cancelled")
  def label(:"workspace.purge"), do: gettext("Workspace purged")
  def label(:"access_key.create_code"), do: gettext("Command made")
  def label(:"access_key.cancel_code"), do: gettext("Command cancelled")
  def label(:"access_key.add"), do: gettext("Access key added")
  def label(:"access_key.revoke"), do: gettext("Access key revoked")
  def label(:"node.create"), do: gettext("Machine, pool or gateway created")
  def label(:"node.edit"), do: gettext("Machine, pool or gateway changed")
  def label(:"node.delete"), do: gettext("Machine, pool or gateway deleted")
  def label(:"node.clear_instance"), do: gettext("Machine cleared")
  def label(:"retention.edit"), do: gettext("Retention changed")
  def label(:"security_policy.edit"), do: gettext("Policy rules changed")
  def label(:"security_policy.lock"), do: gettext("Policy rule locked or unlocked")
  def label(:"security_policy.set_mode"), do: gettext("Policy mode changed")
  def label(:"secret.write"), do: gettext("Stored secret changed")
  def label(:"variable.edit"), do: gettext("Variable changed")
  def label(:"connection.write"), do: gettext("Integration changed")
  def label(:"provider.write"), do: gettext("Integration changed")
  def label(:"runtime.write"), do: gettext("Integration changed")
  def label(:"model_choice.write"), do: gettext("Model choice changed")
  def label(:"time_limit.edit"), do: gettext("Time limit changed")
  def label(:"collection.assign"), do: assign_label(nil)

  def label(:"collection.set_backlog"), do: backlog_label(nil)

  def label(:"target.set_further_repositories"), do: gettext("Also read")
  def label(:"work_item.take_in"), do: gettext("Work item taken in")
  def label(:"work_item.undo"), do: gettext("Take in undone")
  def label(:"work_item.close"), do: gettext("Work item closed")
  def label(:"run.cancel"), do: gettext("Run cancelled")
  def label(:"work_item.answer"), do: gettext("Work item questions answered")
  def label(:"work_item.confirm"), do: gettext("Work item proposal approved")
  def label(:"work_item.explore_again"), do: gettext("Work item explored again")
  def label(:"work_item.comment"), do: gettext("Work item comment added")
  def label(:"work_item.comment_delete"), do: gettext("Work item comment deleted")
  def label(:"work_item.link_change"), do: gettext("Change request link changed")
  def label(:"dispatch.handover"), do: gettext("Runs handed over")
  def label(:"dispatch.release"), do: gettext("Runs given back")
  def label(:"dispatch.prebuilt"), do: gettext("Images recorded")
  def label(:"dispatch.machine_end"), do: gettext("Machine removal reports")
  def label(:"adapter.install"), do: gettext("Adapter installed")
  def label(:"adapter.setup"), do: gettext("Adapter set-up started")
  def label(:"adapter.app_values_set"), do: gettext("Adapter secrets stored")
  def label(:"adapter.app_values_seal"), do: gettext("Adapter secrets sent")
  def label(:"adapter.connection_secrets_set"), do: gettext("Integration keys stored")
  def label(:"adapter.connection_secrets_seal"), do: gettext("Integration keys sent")
  def label(:"adapter.connection_secrets_delete"), do: gettext("Integration keys deleted")
  def label(:"adapter.uninstall"), do: gettext("Integration uninstalled")
  def label(:"adapter.end_grant"), do: gettext("Ended a grant")
  def label(:"run_credential.issue"), do: gettext("Run access sent or refused")
  def label(:"gate.approve"), do: gettext("Work item stage decided")
  def label(:"change_request.hand_over"), do: pgettext("plain", "Change request handover")
  def label(:"process.edit"), do: gettext("Process changed")
  def label(:"workspace_type.edit"), do: gettext("Workspace type changed")
  def label(:"machine_type.rekey"), do: gettext("Machine type key rewritten")
  def label(:"artifact.write"), do: gettext("Artifact version added")
  def label(:"artifact_type.edit"), do: gettext("Artifact type changed")
  def label(_action), do: nil

  # Turning a target's Backlog on or off names the items of the organisation's sources:
  # the words they share (`Apiary.Adapters.organisation_item_noun/1`), else tickets.
  @impl true
  def label(:"collection.set_backlog", scope),
    do: backlog_label(Adapters.organisation_item_noun(scope))

  # Assigning collections names the collections of the organisation's sources: the words
  # they share (`Apiary.Adapters.organisation_collection_noun/1`), else "collections".
  def label(:"collection.assign", scope),
    do: assign_label(Adapters.organisation_collection_noun(scope))

  def label(action, _scope), do: label(action)

  defp assign_label(collection_noun),
    do:
      gettext("Assigned %{collections}",
        collections: SourceComponents.collections(collection_noun)
      )

  defp backlog_label(item_noun),
    do:
      gettext("Taking %{items} into the Backlog turned on or off",
        items: SourceComponents.items(item_noun)
      )

  # The core offers every action it has in the filter, but the stored secrets', variables'
  # and integrations' only where the reader is shown them, and the nodes' and their access
  # keys' likewise: their actions belong to the `secrets` feature, or to the part `nodes`
  # (`Apiary.Access.shown_as/1`), and they ask `visible?/2` of it. Their entries still
  # show, by their labels. Of the feature `factory`'s actions only those of a person on the
  # work items (a take in, its undo, a close, an answer to Qory's questions, a
  # confirmation of its proposal, a run of Explore again and the comments), the assigning
  # of collections, the turning of a target's Backlog on or off, the release of a claimed
  # run, the choosing of what a target's runs also read, the setting of a model choice or
  # a time limit of a workspace or a target, a build of a target's environment asked for,
  # the installing of an adapter, the start of its set-up, the storing and sending of
  # its secrets, the storing, sending and deleting of the keys of a connection, the
  # uninstalling of an integration, the end of a grant, a run's access sent or refused and
  # a change request handed over for review or no longer have labels yet, so the filter
  # offers those alone, where the reader is shown the feature (the page asks it); the
  # others' entries show as any change. The filter offers `connection.write` alone of the three
  # actions that split it (`@connection_writes`), and its entries are those of the three
  # (`Apiary.Audit.list_entries/3`). Nothing writes `dispatch.handover` or
  # `dispatch.prebuilt` any more: the filter offers neither, and their labels and words
  # stay for the entries stored before.
  @impl true
  def offered?(_scope, action)
      when action in [:"provider.write", :"runtime.write", :"model_key.refresh"],
      do: false

  def offered?(scope, action) do
    case Access.shown_as(action) do
      :factory ->
        action in [
          :"work_item.take_in",
          :"work_item.undo",
          :"work_item.close",
          :"work_item.answer",
          :"work_item.confirm",
          :"work_item.explore_again",
          :"work_item.comment",
          :"work_item.comment_delete",
          :"work_item.link_change",
          :"model_choice.write",
          :"time_limit.edit",
          :"collection.assign",
          :"collection.set_backlog",
          :"dispatch.release",
          :"target.set_further_repositories",
          :"adapter.install",
          :"adapter.setup",
          :"adapter.app_values_set",
          :"adapter.app_values_seal",
          :"adapter.connection_secrets_set",
          :"adapter.connection_secrets_seal",
          :"adapter.connection_secrets_delete",
          :"adapter.uninstall",
          :"adapter.end_grant",
          :"run_credential.issue",
          :"change_request.hand_over"
        ]

      # The actions on a workspace's process with a label: a stage's decisions on a work
      # item, the changes to the process and to a workspace type's default, a person's
      # artifact versions, and the changes to the workspace's artifact types.
      :workflow_model ->
        action in [
          :"gate.approve",
          :"process.edit",
          :"workspace_type.edit",
          :"machine_type.rekey",
          :"artifact.write",
          :"artifact_type.edit"
        ]

      shown_as when shown_as in [:secrets, :nodes] ->
        Features.visible?(scope, shown_as)

      _shown_as ->
        true
    end
  end

  # A collection's Backlog turned on or off: the entry is the collection's, and names it
  # by the title it had then (`name`), in the words of the source behind its connection
  # (`Apiary.Audit.names/2`'s `item_nouns` and `collection_nouns`), else tickets and
  # collection. The title is its adapter's, shown as an external system's text is
  # (`Apiary.ExternalText.line/1`).
  @impl true
  def sentence(
        :"collection.set_backlog",
        %{subject_kind: "collection", details: %{"backlog" => on, "name" => name}} = entry,
        names
      )
      when is_boolean(on) and is_binary(name) do
    name = Apiary.ExternalText.line(name)
    items = SourceComponents.items(names[:item_nouns][entry.subject_id])
    collection = SourceComponents.collection(names[:collection_nouns][entry.subject_id])

    if on,
      do:
        gettext("Turned on taking %{items} into the Backlog from %{collection} %{name}",
          items: items,
          collection: collection,
          name: name
        ),
      else:
        gettext("Turned off taking %{items} into the Backlog from %{collection} %{name}",
          items: items,
          collection: collection,
          name: name
        )
  end

  # A target's Backlog turned on or off, for its collections: the entry is the target's,
  # and names its sources' items (`Apiary.Audit.names/2`'s `item_nouns`), else tickets.
  def sentence(:"collection.set_backlog", %{details: %{"backlog" => on}} = entry, names)
      when is_boolean(on) do
    items = SourceComponents.items(names[:item_nouns][entry.subject_id])

    if on,
      do: gettext("Turned on taking a collection's %{items} into the Backlog", items: items),
      else: gettext("Turned off taking a collection's %{items} into the Backlog", items: items)
  end

  # A collection ended because its adapter now lists it under another connection: the
  # entry is the collection's, in the trail of the organisation it left, and names it by
  # the title it had then (`name`), shown as an external system's text is
  # (`Apiary.ExternalText.line/1`), and the adapter by its title then, else its name then
  # (`integration`, `Apiary.Adapters.title/1`).
  def sentence(
        :"collection.move",
        %{details: %{"name" => name, "integration" => integration}},
        _names
      )
      when is_binary(name) and is_binary(integration) do
    gettext(
      "%{collection} left this organisation's Backlog: %{integration} now lists it under another connection.",
      collection: Apiary.ExternalText.line(name),
      integration: integration
    )
  end

  # Collections assigned to a workspace, or unassigned from theirs (the entry of an
  # unassign names no workspace, `"workspace_id"` nil), in the words of the source behind
  # the connection the entry names (`Apiary.Audit.names/2`'s
  # `connection_collection_nouns`), else "collection" and "collections".
  def sentence(
        :"collection.assign",
        %{details: %{"count" => count, "workspace_id" => workspace_id} = details},
        names
      )
      when is_integer(count) and (is_binary(workspace_id) or is_nil(workspace_id)) do
    noun = names[:connection_collection_nouns][details["connection_id"]]

    words = [
      number: Format.number(count),
      collection: SourceComponents.collection(noun),
      collections: SourceComponents.collections(noun)
    ]

    case workspace_id do
      id when is_binary(id) ->
        ngettext(
          "Assigned %{number} %{collection} to a workspace",
          "Assigned %{number} %{collections} to a workspace",
          count,
          words
        )

      nil ->
        ngettext(
          "Unassigned %{number} %{collection} from its workspace",
          "Unassigned %{number} %{collections} from their workspaces",
          count,
          words
        )
    end
  end

  # What a target's runs also read, the list as it is after the change, joined as a list
  # is on a page; the entry is the target's, which the subject names.
  def sentence(
        :"target.set_further_repositories",
        %{after: %{"further_repositories" => paths}},
        _names
      )
      when is_list(paths) do
    case paths do
      [] ->
        gettext("Set its runs to read no other target")

      paths ->
        gettext("Changed what its runs read: %{paths}", paths: Enum.join(paths, ", "))
    end
  end

  # A ticket taken in names the items of the work item's source (`Apiary.Audit.names/2`'s
  # `item_nouns`), else tickets, and one from a change request names that
  # (`source_change_nouns`); a take in again is the work item's. A test work item,
  # made from a typed line, has no ticket (`Apiary.WorkItems.take_in_test/2`).
  # A work item freed from the member who had it is an entry of this action too.
  def sentence(
        :"work_item.take_in",
        %{details: %{"freed" => true, "number" => number, "user_id" => id}},
        names
      ) do
    name = People.short(names[:users][id] || People.former_member())
    gettext("Freed work item #%{number} from %{name}", number: number, name: name)
  end

  def sentence(:"work_item.take_in", %{details: %{"again" => true}}, _names),
    do: gettext("Took a work item in again")

  def sentence(:"work_item.take_in", %{details: %{"test" => true}}, _names),
    do: gettext("Started a test run")

  def sentence(:"work_item.take_in", %{subject_id: id}, names) do
    case names[:source_change_nouns] do
      %{^id => noun} ->
        gettext("Took in a %{noun}", noun: SourceComponents.change_request(noun))

      _ticket ->
        items = SourceComponents.items(names[:item_nouns][id])
        gettext("Took in one of the Backlog's %{items} as a work item", items: items)
    end
  end

  # A change request's entry written again because its work item was handed over for
  # review, or moved back before that (`Apiary.Artifacts.Handover`), by the instance; the
  # entry is the work item's. The change request is said in the words of the work item's
  # integration (`Apiary.Audit.names/2`'s `change_nouns`), else "change request".
  def sentence(
        :"change_request.hand_over",
        %{details: %{"handed_over" => handed_over}} = entry,
        names
      )
      when is_boolean(handed_over) do
    noun = SourceComponents.change_request(names[:change_nouns][entry.subject_id])

    if handed_over,
      do: gettext("The %{noun} is handed over for review", noun: noun),
      else: gettext("The %{noun} is no longer handed over for review", noun: noun)
  end

  # The refresh of the sign-in of a model key (`Apiary.ModelKeys.Login`): the entry is the
  # provider's, by the instance. The key is named by its label, else by its identity line,
  # as the entry's details have them (`Apiary.ModelKeys.Identity.display_name/2`, stored
  # when the entry was written): the first clause puts the label in the line's place. An
  # entry written before the identity line existed has the key's value id, which no page
  # shows, and the provider's name: the second clause puts the provider's name there.
  # A call that did not end in a new
  # sign-in says its cause in words and, in brackets, the fixed word the details have
  # (`model_key_cause/1`); it is never a part of the provider's answer. The line of a refusal
  # that stays starts "Sign in again"; the line of a failure that may pass has the time of
  # the next call.
  # The filter does not offer the action.
  def sentence(
        :"model_key.refresh",
        %{details: %{"label" => label, "identity" => line} = details} = entry,
        names
      )
      when is_binary(label) do
    details =
      details |> Map.delete("label") |> Map.put("identity", Identity.display_name(label, line))

    sentence(:"model_key.refresh", %{entry | details: details}, names)
  end

  def sentence(
        :"model_key.refresh",
        %{details: %{"provider" => provider} = details} = entry,
        names
      )
      when is_binary(provider) and not is_map_key(details, "identity") do
    details = Map.put(details, "identity", provider)
    sentence(:"model_key.refresh", %{entry | details: details}, names)
  end

  def sentence(
        :"model_key.refresh",
        %{details: %{"outcome" => "refreshed", "identity" => identity}},
        _names
      )
      when is_binary(identity) do
    gettext("Qory Apiary refreshed the sign-in of %{identity}", identity: identity)
  end

  def sentence(
        :"model_key.refresh",
        %{
          details:
            %{
              "outcome" => "sign_in_needed",
              "identity" => identity,
              "cause" => "no_account"
            } = details
        },
        _names
      )
      when is_binary(identity) do
    gettext(
      "Sign in to %{product} again for %{identity}: Qory Apiary could not refresh the sign-in, because %{vendor} returned no account id (%{code})",
      product: entry_product(details),
      identity: identity,
      vendor: entry_vendor(details),
      code: "no_account"
    )
  end

  def sentence(
        :"model_key.refresh",
        %{
          details:
            %{
              "outcome" => "sign_in_needed",
              "identity" => identity,
              "cause" => cause
            } = details
        },
        _names
      )
      when is_binary(identity) and cause in @sign_in_causes do
    gettext(
      "Sign in again on %{identity}: Qory Apiary could not refresh its sign-in, because %{reason} (%{code})",
      identity: identity,
      reason: model_key_cause(cause, entry_vendor(details)),
      code: cause
    )
  end

  def sentence(
        :"model_key.refresh",
        %{
          details: %{
            "outcome" => "failed",
            "identity" => identity,
            "provider" => provider,
            "cause" => "bad_endpoint"
          }
        },
        _names
      )
      when is_binary(identity) and is_binary(provider) do
    gettext(
      "Qory Apiary could not refresh the sign-in of %{identity}: the refresh address in the description of %{provider} is not on the allowed list (bad_endpoint). Ask the author of that description to correct it",
      identity: identity,
      provider: provider
    )
  end

  def sentence(
        :"model_key.refresh",
        %{
          details:
            %{
              "outcome" => "failed",
              "identity" => identity,
              "cause" => cause
            } = details
        },
        _names
      )
      when is_binary(identity) and is_binary(cause) do
    case {model_key_cause(cause, entry_vendor(details)), details["retry_at"]} do
      {reason, retry_at} when is_binary(reason) and is_binary(retry_at) ->
        gettext(
          "Qory Apiary could not refresh the sign-in of %{identity}: %{reason} (%{code}). It tries again at %{time}",
          identity: identity,
          reason: reason,
          code: cause,
          time: expiry(retry_at)
        )

      _other ->
        nil
    end
  end

  # A run's harness credential, sent to its gateway or refused (`Apiary.Runs.WorkCredential`,
  # purpose `harness`): the sources it reads, or none for a hidden harness.
  def sentence(
        :"run_credential.issue",
        %{details: %{"outcome" => outcome, "purpose" => "harness"} = details},
        _names
      )
      when is_binary(outcome) do
    sources =
      case {details["sources"], details["harness_hidden"]} do
        {[_ | _] = sources, hidden} when hidden != true -> Enum.join(sources, ", ")
        _hidden -> nil
      end

    case {outcome, details["expires_at"], sources} do
      {"issued", expires_at, nil} when is_binary(expires_at) ->
        gettext("Received read access to the run's harness sources, until %{time}",
          time: expiry(expires_at)
        )

      {"issued", expires_at, sources} when is_binary(expires_at) ->
        gettext(
          "Received read access to the harness sources %{sources} for the run, until %{time}",
          sources: sources,
          time: expiry(expires_at)
        )

      {"issued", _none, nil} ->
        gettext("Received read access to the run's harness sources, with no end time")

      {"issued", _none, sources} ->
        gettext(
          "Received read access to the harness sources %{sources} for the run, with no end time",
          sources: sources
        )

      {cause, _expires_at, nil} ->
        gettext("Was refused read access to the run's harness sources: %{cause}",
          cause: refusal_cause(cause)
        )

      {cause, _expires_at, sources} ->
        gettext("Was refused read access to the harness sources %{sources} for the run: %{cause}",
          sources: sources,
          cause: refusal_cause(cause)
        )
    end
  end

  # A run's work credential, sent to its gateway or refused (`Apiary.Runs.WorkCredential`):
  # the entry is the run's, by the gateway's key. The words come from the entry's details,
  # which have no word of the adapter.
  def sentence(
        :"run_credential.issue",
        %{details: %{"outcome" => outcome, "access" => access} = details},
        _names
      )
      when is_binary(outcome) do
    words = [access: access_word(access), target: details["target_path"] || ""]

    case {outcome, details["expires_at"]} do
      {"issued", expires_at} when is_binary(expires_at) ->
        gettext(
          "Received %{access} access to %{target} for the run, until %{time}",
          words ++ [time: expiry(expires_at)]
        )

      {"issued", _none} ->
        gettext("Received %{access} access to %{target} for the run, with no end time", words)

      {cause, _expires_at} ->
        gettext(
          "Was refused %{access} access to %{target} for the run: %{cause}",
          words ++ [cause: refusal_cause(cause)]
        )
    end
  end

  # A time limit (`Apiary.TimeLimits`), by the change in the entry's details, under
  # whichever action its writer checked.
  def sentence(_action, %{subject_kind: "time_limit", details: %{"change" => change}}, _names),
    do: said_time_limit(change)

  # An entry from before its action went: nothing writes it any more, and `Apiary.Access`
  # has no such action, so `Apiary.Audit.action/1` reads nil for it.
  def sentence(nil, %{action: "work_item.decline"}, _names), do: gettext("Declined a work item")

  def sentence(nil, %{action: "target.rebuild_environment"}, _names),
    do: gettext("Asked for a build of its environment")

  def sentence(action, entry, names) do
    details = entry.details || %{}

    cond do
      left?(entry, action, details) -> gettext("Left the organisation")
      words = node_said(action, details, entry.actor_kind, node_kind(entry, names)) -> words
      true -> said(action, details, entry.actor_kind)
    end
  end

  # The kind of the machine, pool, gateway or adapter an entry is about: the kind its
  # creation recorded, else the prefix of the public id its details have (`nd_`, `np_`,
  # `ng_`, `na_`), else its subject's kind as it is now (`Apiary.Audit.names/2`); nil when
  # none of them is there.
  defp node_kind(%{after: %{"kind" => kind}}, _names) when is_binary(kind), do: kind

  defp node_kind(%{details: %{"node_id" => public_id}}, _names) when is_binary(public_id) do
    case public_id do
      "nd_" <> _ -> "node"
      "np_" <> _ -> "pool"
      "ng_" <> _ -> "gateway"
      "na_" <> _ -> "adapter"
      _other -> nil
    end
  end

  defp node_kind(%{subject_kind: "node", subject_id: id}, names),
    do: (names[:node_kinds] || %{})[id]

  defp node_kind(_entry, _names), do: nil

  # What was done to a machine, a pool, a gateway or an adapter, by its kind
  # (`node_kind/2`); nil for any other entry, and for those `said/3` words: a diagnostics
  # key's, a member key's, a code given to an installed adapter or cancelled for one, and
  # a revoke but the one that came with its machine's deletion.
  defp node_said(_action, %{"node_id" => "dg_" <> _}, _actor, _kind), do: nil
  defp node_said(_action, %{"node_id" => "mb_" <> _}, _actor, _kind), do: nil
  defp node_said(:"access_key.create_code", %{"installed" => true}, _actor, _kind), do: nil
  defp node_said(:"access_key.cancel_code", _details, :instance, _kind), do: nil

  defp node_said(:"access_key.revoke", %{"reason" => "node_deleted"}, _actor, kind),
    do: revoked_with(kind)

  defp node_said(:"node.create", _details, _actor, kind), do: created(kind)
  defp node_said(:"node.edit", _details, _actor, kind), do: changed(kind)
  defp node_said(:"node.delete", _details, _actor, kind), do: deleted(kind)
  defp node_said(:"node.clear_instance", _details, _actor, kind), do: cleared(kind)
  defp node_said(:"access_key.create_code", _details, _actor, kind), do: code_made(kind)
  defp node_said(:"access_key.cancel_code", _details, _actor, kind), do: code_cancelled(kind)
  defp node_said(:"access_key.add", _details, _actor, kind), do: key_added(kind)
  defp node_said(_action, _details, _actor, _kind), do: nil

  defp created("node"), do: gettext("Created a machine")
  defp created("pool"), do: gettext("Created a pool")
  defp created("gateway"), do: gettext("Created a gateway")
  defp created(_kind), do: gettext("Created a machine, pool or gateway")

  defp changed("node"), do: gettext("Changed a machine")
  defp changed("pool"), do: gettext("Changed a pool")
  defp changed("gateway"), do: gettext("Changed a gateway")
  defp changed(_kind), do: gettext("Changed a machine, pool or gateway")

  defp deleted("node"), do: gettext("Deleted a machine")
  defp deleted("pool"), do: gettext("Deleted a pool")
  defp deleted("gateway"), do: gettext("Deleted a gateway")
  defp deleted(_kind), do: gettext("Deleted a machine, pool or gateway")

  defp cleared("pool"), do: gettext("Cleared a machine of a pool")
  defp cleared("gateway"), do: gettext("Cleared a machine of a gateway")
  defp cleared(_kind), do: gettext("Cleared a machine")

  defp code_made("node"), do: gettext("Made a command to connect a machine")
  defp code_made("pool"), do: gettext("Made a command to connect a pool")
  defp code_made("gateway"), do: gettext("Made a command to connect a gateway")
  defp code_made("adapter"), do: gettext("Made a command to connect an adapter")
  defp code_made(_kind), do: gettext("Made a command to connect a machine, pool or gateway")

  defp code_cancelled("node"), do: gettext("Cancelled a command to connect a machine")
  defp code_cancelled("pool"), do: gettext("Cancelled a command to connect a pool")
  defp code_cancelled("gateway"), do: gettext("Cancelled a command to connect a gateway")
  defp code_cancelled("adapter"), do: gettext("Cancelled a command to connect an adapter")

  defp code_cancelled(_kind),
    do: gettext("Cancelled a command to connect a machine, pool or gateway")

  defp key_added("node"), do: gettext("Added an access key to a machine")
  defp key_added("pool"), do: gettext("Added an access key to a pool")
  defp key_added("gateway"), do: gettext("Added an access key to a gateway")
  defp key_added("adapter"), do: gettext("Added an access key to an adapter")
  defp key_added(_kind), do: gettext("Added an access key to a machine, pool or gateway")

  defp revoked_with("node"), do: gettext("Revoked an access key with its deleted machine")
  defp revoked_with("pool"), do: gettext("Revoked an access key with its deleted pool")
  defp revoked_with("gateway"), do: gettext("Revoked an access key with its deleted gateway")

  defp revoked_with(_kind),
    do: gettext("Revoked an access key with its deleted machine, pool or gateway")

  # A person who removed their own membership left: the removal names them in `details`.
  defp left?(%{actor_kind: :person, actor_id: id}, :"member.remove", %{"user_id" => id} = details)
       when is_binary(id),
       do: details["reason"] != "account_deleted"

  defp left?(_entry, _action, _details), do: false

  # What was done, one whole sentence an action, and one a kind of change where an action
  # takes several. Created by a person who had an account already, from the organisation
  # switcher; a sign-up's entry says it signed up.
  defp said(:"organisation.create", %{"sign_up" => false}, _actor),
    do: gettext("Created the organisation")

  defp said(:"organisation.create", _details, _actor),
    do: gettext("Signed up and created the organisation")

  defp said(:"organisation.rename", _details, _actor), do: gettext("Renamed the organisation")

  defp said(:"organisation.delete", _details, _actor),
    do: gettext("Deleted the organisation, to be purged after the grace period")

  defp said(:"organisation.restore", _details, _actor),
    do: gettext("Cancelled the organisation's deletion")

  defp said(:"member.invite", _details, _actor), do: gettext("Invited a member")
  defp said(:"member.change_level", _details, _actor), do: gettext("Changed a member's level")

  defp said(:"member.remove", %{"reason" => "account_deleted"}, :person),
    do: gettext("Deleted their account, which ended their membership")

  defp said(:"member.remove", %{"reason" => "account_deleted"}, _actor),
    do: gettext("Ended the membership of a deleted account")

  defp said(:"member.remove", _details, _actor), do: gettext("Removed a member")

  defp said(:"invitation.revoke", %{"reason" => "expired"}, :instance),
    do: gettext("Deleted an invitation that had been expired for 30 days")

  defp said(:"invitation.revoke", %{"reason" => "expired"}, _actor),
    do: gettext("Removed an expired invitation, sending a new one")

  defp said(:"invitation.revoke", %{"reason" => "undelivered"}, _actor),
    do: gettext("Withdrew an invitation that could not be delivered")

  defp said(:"invitation.revoke", _details, _actor), do: gettext("Revoked an invitation")

  defp said(:"invitation.renew", _details, _actor),
    do: gettext("Made a new link for an invitation")

  defp said(:"invitation.accept", _details, _actor), do: gettext("Accepted an invitation")

  defp said(:"instance_admin.grant", _details, _actor),
    do: gettext("Made a person an owner, by a command run on Qory Apiary")

  defp said(:"instance_admin.revoke", _details, _actor),
    do: gettext("Made an owner a member, by a command run on Qory Apiary")

  defp said(:"account.password_link", _details, :instance),
    do: gettext("Made a password link, by a command run on Qory Apiary")

  defp said(:"account.password_link", _details, _actor),
    do: gettext("Made a password link for a person")

  # A save's entry is written before its test send, so it has no result.
  defp said(:"instance.mail_save", _details, _actor),
    do: gettext("Saved the mail settings and started a test send")

  defp said(:"instance.mail_resend", %{"result" => "sent"}, _actor),
    do: gettext("Sent the test link again")

  defp said(:"instance.mail_resend", _details, _actor),
    do: gettext("Tried to send the test link again; the relay did not accept it")

  defp said(:"instance.mail_on", _details, _actor),
    do: gettext("Turned mail on, by the test link")

  defp said(:"instance.rename", _details, _actor), do: gettext("Changed the name in the header")

  defp said(:"instance.configure", _details, _actor),
    do: gettext("Changed the configuration of Qory Apiary")

  defp said(:"instance.support_save", _details, _actor),
    do: gettext("Saved the support address")

  defp said(:"instance.features_save", _details, _actor), do: gettext("Saved the features")

  defp said(:"connected_application.create", _details, _actor),
    do: gettext("Added an application")

  defp said(:"connected_application.edit", _details, _actor),
    do: gettext("Changed an application")

  defp said(:"connected_application.delete", _details, _actor),
    do: gettext("Removed an application")

  defp said(:"member.suspend", _details, _actor), do: gettext("Suspended a member")
  defp said(:"member.activate", _details, _actor), do: gettext("Activated a member")

  defp said(:"audit.prune", _details, _actor),
    do: gettext("Deleted the activity older than the retention period")

  defp said(:"workspace.create", _details, _actor), do: gettext("Created the workspace")
  defp said(:"workspace.rename", _details, _actor), do: gettext("Renamed the workspace")

  defp said(:"workspace.delete", _details, _actor),
    do: gettext("Deleted a workspace, to be purged after the grace period")

  defp said(:"workspace.restore", _details, _actor),
    do: gettext("Cancelled a workspace's deletion")

  defp said(:"workspace.purge", _details, _actor),
    do: gettext("Purged a deleted workspace and everything in it")

  # An adapter installed with Qory Apiary: the instance gives it its first code, and the
  # first once it has none, and cancels the codes it no longer needs.
  defp said(:"access_key.create_code", %{"installed" => true}, _actor),
    do: gettext("Gave an installed adapter a new one-time code")

  # The instance's diagnostics keys, whose node's public id is `dg_`
  # (`Apiary.AccessKeys.create_diagnostics_code/2`).
  defp said(:"access_key.create_code", %{"node_id" => "dg_" <> _}, _actor),
    do: gettext("Made a code for a diagnostics key")

  # A person's member keys, whose node's public id is `mb_`. An entry about a key that no
  # log-in from the terminal made has no computer: the account page made codes before.
  defp said(:"access_key.create_code", %{"node_id" => "mb_" <> _}, _actor),
    do: gettext("Made a code for a key for qory")

  defp said(:"access_key.cancel_code", _details, :instance),
    do: gettext("Cancelled an adapter's code it no longer needs")

  defp said(:"adapter.install", _details, _actor),
    do: gettext("Added an adapter installed with Qory Apiary")

  defp said(:"adapter.setup", _details, _actor), do: gettext("Started setting up an adapter")

  defp said(:"adapter.app_values_set", %{"revision" => revision}, _actor),
    do: gettext("Stored an adapter's secrets, revision %{revision}", revision: revision)

  # A read with no secret stored has no revision, and no sentence.
  defp said(:"adapter.app_values_seal", %{"revision" => revision}, _actor)
       when is_integer(revision),
       do:
         gettext("Sent an adapter its secrets, sealed to its access key, revision %{revision}",
           revision: revision
         )

  defp said(:"adapter.connection_secrets_set", %{"integration" => integration}, _actor),
    do: gettext("Stored the keys of %{integration}", integration: integration)

  defp said(:"adapter.connection_secrets_seal", _details, _actor),
    do: gettext("Sent an adapter the keys of an organisation, sealed to its access key")

  defp said(:"adapter.connection_secrets_delete", %{"integration" => integration}, _actor),
    do: gettext("Deleted the keys of %{integration}", integration: integration)

  defp said(:"adapter.uninstall", %{"integration" => integration}, _actor),
    do: gettext("Uninstalled %{integration}", integration: integration)

  defp said(:"adapter.end_grant", _details, _actor), do: gettext("Ended a grant")

  defp said(:"access_key.add", %{"node_id" => "dg_" <> _}, _actor),
    do: gettext("Added a diagnostics key")

  defp said(:"access_key.revoke", %{"node_id" => "dg_" <> _}, _actor),
    do: gettext("Revoked a diagnostics key")

  # The key of a log-in from the terminal, whose entry names the computer
  # (`Apiary.AccessKeys.create_login_code/3`).
  defp said(:"access_key.add", %{"node_id" => "mb_" <> _, "computer" => computer}, _actor),
    do: gettext("Logged in from %{computer}", computer: computer)

  defp said(:"access_key.revoke", %{"node_id" => "mb_" <> _, "computer" => computer}, _actor),
    do: gettext("Logged out %{computer}", computer: computer)

  defp said(:"access_key.add", %{"node_id" => "mb_" <> _}, _actor),
    do: gettext("Added a key for qory")

  defp said(:"access_key.revoke", %{"node_id" => "mb_" <> _}, _actor),
    do: gettext("Revoked a key for qory")

  defp said(:"access_key.revoke", _details, _actor), do: gettext("Revoked an access key")

  defp said(:"retention.edit", _details, _actor),
    do: gettext("Changed how long runs are kept")

  defp said(:"secret.write", %{"change" => change}, _actor), do: said_secret(change)
  defp said(:"variable.edit", %{"change" => change}, _actor), do: said_variable(change)

  defp said(action, %{"change" => change}, _actor) when action in @connection_writes,
    do: said_connection(change)

  defp said(:"model_choice.write", %{"change" => change}, _actor), do: said_choice(change)

  defp said(:"work_item.undo", _details, _actor),
    do: gettext("Undid a take in, before its first stage started")

  defp said(:"work_item.close", _details, _actor), do: gettext("Closed a work item")

  # A member's cancel of a running run (`Apiary.Runs.Cancel`): its number, as its entry
  # recorded it.
  defp said(:"run.cancel", %{"number" => number}, _actor) when is_integer(number),
    do: gettext("Cancelled run %{number}", number: number)

  # A reply to a review comment: an entry of `work_item.answer` with `"comment"` set and
  # the reply's position (`"reply"`).
  defp said(:"work_item.answer", %{"comment" => true, "reply" => _position}, _actor),
    do: gettext("Replied to a comment on a work item's proposal")

  # A comment on the whole proposal, before a Send had several: an entry of
  # `work_item.answer` with `"comment"` set.
  defp said(:"work_item.answer", %{"comment" => true}, _actor),
    do: gettext("Wrote a comment on a work item's proposal")

  # Answers with a comment, before a Send had several: the questions answered and the review
  # comment the comment was kept as (`"review_comment"`).
  defp said(
         :"work_item.answer",
         %{"questions" => [_ | _], "review_comment" => _id} = details,
         _actor
       ),
       do:
         ngettext(
           "Answered 1 question and wrote a comment on a work item",
           "Answered %{number} questions and wrote a comment on a work item",
           answered(details),
           number: Format.number(answered(details))
         )

  # Send with answers and comments (`"round_comments"`).
  defp said(
         :"work_item.answer",
         %{"questions" => [_ | _], "round_comments" => [_ | rest]} = details,
         _actor
       ) do
    questions = answered(details)

    if rest == [],
      do:
        ngettext(
          "Answered 1 question and wrote a comment on a work item",
          "Answered %{number} questions and wrote a comment on a work item",
          questions,
          number: Format.number(questions)
        ),
      else:
        ngettext(
          "Answered 1 question and wrote %{comments} comments on a work item",
          "Answered %{number} questions and wrote %{comments} comments on a work item",
          questions,
          number: Format.number(questions),
          comments: Format.number(length(rest) + 1)
        )
  end

  # Send with only comments: an entry of `work_item.answer` with the ids of the open review
  # comments that went to the next run (`"review_comments"`).
  defp said(:"work_item.answer", %{"review_comments" => [_ | _] = ids}, _actor),
    do:
      ngettext(
        "Sent 1 comment on a work item",
        "Sent %{number} comments on a work item",
        length(ids),
        number: Format.number(length(ids))
      )

  # The questions answered.
  defp said(:"work_item.answer", details, _actor),
    do:
      ngettext(
        "Answered 1 question on a work item",
        "Answered %{number} questions on a work item",
        answered(details),
        number: Format.number(answered(details))
      )

  defp said(:"work_item.confirm", %{"changed" => [_ | _]}, _actor),
    do: gettext("Changed a work item's proposal and approved it")

  defp said(:"work_item.confirm", _details, _actor),
    do: gettext("Approved a work item's proposal")

  defp said(:"work_item.explore_again", _details, _actor),
    do: gettext("Ran the first stage again on a work item")

  defp said(:"work_item.comment", _details, _actor), do: gettext("Commented on a work item")

  defp said(:"work_item.comment_delete", _details, _actor),
    do: gettext("Deleted a comment on a work item")

  defp said(:"work_item.link_change", %{"linked" => true}, _actor),
    do: gettext("Linked a change request to a work item")

  defp said(:"work_item.link_change", _details, _actor),
    do: gettext("Removed a change request's link to a work item")

  defp said(:"dispatch.handover", _details, _actor),
    do: gettext("Handed a claimed run over to the machine that runs it")

  # A run given back before its handover, or after it; the starter's reason is not shown.
  defp said(:"dispatch.release", %{"handed_over" => false}, _actor),
    do: gettext("Gave a claimed run back")

  defp said(:"dispatch.release", %{"handed_over" => true}, _actor),
    do: gettext("Gave back a run handed over to its machine")

  # What a pool's starter reported about the removal of a run's machine, by the state;
  # the entry is the pool's.
  defp said(:"dispatch.machine_end", %{"state" => "deleting"}, _actor),
    do: gettext("Reported that the removal of a run's machine was requested")

  defp said(:"dispatch.machine_end", %{"state" => "gone"}, _actor),
    do: gettext("Reported that a run's machine was removed")

  defp said(:"dispatch.machine_end", %{"state" => "delete_failed"}, _actor),
    do: gettext("Reported that the removal of a run's machine failed")

  # The image a run built, recorded; the entry is the run's.
  defp said(:"dispatch.prebuilt", _details, _actor),
    do: gettext("Recorded the image the run built")

  # A decision at a stage of a work item (`Apiary.Stages`), by its change; the entry is the
  # work item's.
  defp said(:"gate.approve", %{"change" => change}, _actor), do: said_stage(change)

  # A change to the workspace's process (`Apiary.Processes`), by its change, with the
  # version's number; the entry of an assign is the work item's.
  defp said(:"process.edit", %{"change" => change, "number" => number}, _actor)
       when is_integer(number),
       do: said_process(change, number)

  defp said(:"workspace_type.edit", _details, _actor), do: label(:"workspace_type.edit")

  # A machine type's key change, rewritten in the processes and workspace types
  # (`Apiary.MachineTypes.update/3`).
  defp said(:"machine_type.rekey", %{"from" => from, "to" => to}, _actor)
       when is_binary(from) and is_binary(to),
       do:
         gettext(
           "Changed the machine type key from %{from} to %{to} in the processes and workspace types that use it",
           from: from,
           to: to
         )

  # A version of the questions or the review comments that a member's answer or review
  # comment wrote (`Apiary.Artifacts.push/5`); the entry is the work item's. An
  # artifact's name is left out where it is the default, `main`.
  defp said(:"artifact.write", %{"type" => type, "name" => "main", "number" => number}, _actor),
    do: gettext("Added version %{number} of %{type}", number: number, type: type)

  defp said(:"artifact.write", %{"type" => type, "name" => name, "number" => number}, _actor),
    do:
      gettext("Added version %{number} of %{type} %{name}",
        number: number,
        type: type,
        name: name
      )

  # A change to the workspace's artifact types (`Apiary.Artifacts`), by its change.
  defp said(:"artifact_type.edit", %{"change" => "create", "type" => type}, _actor),
    do: gettext("Added artifact type %{type}", type: type)

  defp said(:"artifact_type.edit", %{"change" => "update", "type" => type}, _actor),
    do: gettext("Saved artifact type %{type}", type: type)

  defp said(:"artifact_type.edit", %{"change" => "delete", "type" => type}, _actor),
    do: gettext("Deleted artifact type %{type}", type: type)

  defp said(:"artifact_type.edit", %{"change" => "show", "type" => type}, _actor),
    do: gettext("Switched on artifact type %{type}", type: type)

  defp said(:"artifact_type.edit", %{"change" => "hide", "type" => type}, _actor),
    do: gettext("Switched off artifact type %{type}", type: type)

  defp said(_policy, %{"change" => "rule_added"}, _actor), do: gettext("Added a policy rule")

  defp said(_policy, %{"change" => "rule_changed"}, _actor),
    do: gettext("Changed a policy rule")

  defp said(_policy, %{"change" => "rule_removed"}, _actor),
    do: gettext("Removed a policy rule")

  defp said(_policy, %{"change" => "rule_locked"}, _actor),
    do: gettext("Locked a policy rule")

  defp said(_policy, %{"change" => "rule_unlocked"}, _actor),
    do: gettext("Unlocked a policy rule")

  defp said(_policy, %{"change" => "mode_changed"}, _actor),
    do: gettext("Changed the policy's mode")

  defp said(_policy, %{"change" => "first_version"}, _actor),
    do: gettext("Version 1: observe, with no rules")

  defp said(_policy, %{"change" => "rerendered"}, _actor),
    do: gettext("Rendered the run configurations again")

  defp said(:"security_policy.edit", _details, _actor), do: gettext("Changed the policy")
  defp said(:"secret.write", _details, _actor), do: gettext("Changed a stored secret")
  defp said(:"variable.edit", _details, _actor), do: gettext("Changed a variable")

  defp said(action, _details, _actor) when action in @connection_writes,
    do: gettext("Changed an integration")

  defp said(_action, _details, _actor), do: nil

  defp said_stage("approve"), do: gettext("Approved a stage of a work item")
  defp said_stage("request_changes"), do: gettext("Asked for changes in a stage of a work item")
  defp said_stage("move"), do: gettext("Moved a work item to another stage")

  defp said_stage("escalation_accept"),
    do: gettext("Accepted an escalated stage of a work item as it is")

  defp said_stage("escalation_another_round"),
    do: gettext("Started another round of an escalated stage of a work item")

  defp said_stage("escalation_move_back"),
    do: gettext("Moved a work item back to an earlier stage to resolve an escalation")

  defp said_stage("escalation_switch"),
    do: gettext("Switched a work item to another track to resolve an escalation")

  defp said_stage("escalation_close"), do: gettext("Closed a work item to resolve an escalation")

  defp said_stage("escalation_decline"),
    do: gettext("Declined a work item to resolve an escalation")

  defp said_stage(_change), do: nil

  defp said_process("save", number),
    do: gettext("Saved version %{number} of the process", number: number)

  defp said_process("save_trial", number),
    do: gettext("Saved version %{number} of the process as a trial", number: number)

  defp said_process("make_current", number),
    do: gettext("Made version %{number} the current process", number: number)

  defp said_process("drop_trial", number),
    do: gettext("Dropped the trial version %{number} of the process", number: number)

  defp said_process("assign", number),
    do: gettext("Assigned a work item to version %{number} of the process", number: number)

  defp said_process(_change, _number), do: nil

  defp access_word("write"), do: gettext("write")
  defp access_word(_read), do: gettext("read")

  # The vendor a refresh entry names (`Apiary.ModelKeys.Login`): the one the entry has, and
  # OpenAI for an entry written before entries had one, as every such entry was a refresh
  # of an OpenAI sign-in.
  defp entry_vendor(%{"vendor" => vendor}) when is_binary(vendor), do: vendor
  defp entry_vendor(_details), do: "OpenAI"

  # The product a refresh entry names, the one the person signs in with: the one the entry
  # has, and ChatGPT for an entry written before entries had one, for the same reason.
  defp entry_product(%{"product" => product}) when is_binary(product), do: product
  defp entry_product(_details), do: "ChatGPT"

  # The words of a cause of a refresh that did not end in a new sign-in
  # (`Apiary.ModelKeys.Login.causes/0` and `Apiary.ModelKeys.LoginRefresh`), with the
  # provider's `vendor`; nil for a word that is none of them.
  defp model_key_cause("refresh_token_expired", _vendor),
    do: gettext("the saved sign-in has expired")

  defp model_key_cause("refresh_token_reused", _vendor),
    do: gettext("this sign-in's refresh token was already used, for example by another program")

  defp model_key_cause("refresh_token_invalidated", vendor),
    do: gettext("%{vendor} ended this sign-in", vendor: vendor)

  defp model_key_cause("invalid_grant", vendor),
    do: gettext("%{vendor} no longer accepts this sign-in", vendor: vendor)

  defp model_key_cause("refresh_unauthorized", vendor),
    do: gettext("%{vendor} returned HTTP 401 to the refresh", vendor: vendor)

  defp model_key_cause("token_not_stored", _vendor),
    do: gettext("Qory Apiary could not save the new sign-in")

  defp model_key_cause("no_account", vendor),
    do: gettext("%{vendor} returned no account id", vendor: vendor)

  defp model_key_cause("timeout", vendor),
    do: gettext("the refresh request to %{vendor} timed out", vendor: vendor)

  defp model_key_cause("network", vendor),
    do: gettext("Qory Apiary could not connect to %{vendor}", vendor: vendor)

  defp model_key_cause("bad_response", vendor),
    do:
      gettext("%{vendor}'s response to the refresh was not in the expected form", vendor: vendor)

  defp model_key_cause("http_" <> status, vendor) do
    if String.match?(status, ~r/\A\d{3}\z/),
      do:
        gettext("%{vendor} returned HTTP %{status} to the refresh",
          vendor: vendor,
          status: status
        )
  end

  defp model_key_cause(_cause, _vendor), do: nil

  # The expiry in UTC, to the minute.
  defp expiry(expires_at) do
    case DateTime.from_iso8601(expires_at) do
      {:ok, time, _offset} -> Calendar.strftime(time, "%Y-%m-%d %H:%M UTC")
      _invalid -> expires_at
    end
  end

  # Why a run's work credential was refused (`Apiary.Runs.WorkCredential.causes/0`), in
  # a few groups.
  @answer_causes Enum.map(Apiary.Runs.RunCredentialIssue.causes(), &Atom.to_string/1)
  @wider_causes ~w(scheme_outside_entry host_outside_entry method_outside_entry
                   path_outside_entry)
  @check_faults ~w(now_invalid entry_invalid)

  defp refusal_cause("connection_gone"),
    do:
      gettext(
        "the connection is not connected, or does not match the run's organisation and adapter"
      )

  defp refusal_cause("harness_not_allowed"),
    do: gettext("the access to these sources has ended for this organisation")

  defp refusal_cause("machine_not_provided"),
    do: gettext("only machines that Qory Apiary provides may receive these sources")

  defp refusal_cause("adapter_key_missing"),
    do: gettext("the adapter is deleted or has no access key in use")

  defp refusal_cause("timeout"), do: gettext("the call to the adapter timed out")
  defp refusal_cause("refused"), do: gettext("the adapter returned a refusal")

  defp refusal_cause(cause) when cause in @check_faults,
    do: gettext("Qory Apiary could not check the credential from the adapter")

  defp refusal_cause(cause) when cause in @wider_causes,
    do: gettext("the credential from the adapter reaches beyond the run's access")

  defp refusal_cause("apply_moved"),
    do: gettext("the credential from the adapter differs from the one at the run's start")

  defp refusal_cause(cause) when cause in ["invalid_answer" | @answer_causes],
    do: gettext("the credential from the adapter is invalid")

  defp refusal_cause("run_not_live"),
    do: gettext("the run ended before the credential could be sealed")

  defp refusal_cause("seal_failed"),
    do: gettext("the credential could not be sealed for the gateway")

  defp refusal_cause("not_recorded"),
    do: gettext("the credential could not be recorded, so it was not sent")

  defp refusal_cause("other_credential_failed"),
    do: gettext("the request failed for another credential of the run, so this one was not sent")

  defp refusal_cause(_cause), do: gettext("the call to the adapter failed")

  defp said_secret("created"), do: gettext("Created a stored secret")
  defp said_secret("updated"), do: gettext("Changed a stored secret")
  defp said_secret("value_set"), do: gettext("Replaced a stored secret's value")
  defp said_secret("value_added"), do: gettext("Added a value to a stored secret")
  defp said_secret("value_renamed"), do: gettext("Renamed a value ID of a stored secret")
  defp said_secret("value_deleted"), do: gettext("Deleted a value of a stored secret")
  defp said_secret("deleted"), do: gettext("Deleted a stored secret")
  defp said_secret("locked"), do: gettext("Locked a secret")
  defp said_secret("unlocked"), do: gettext("Unlocked a secret")
  defp said_secret(_change), do: gettext("Changed a stored secret")

  defp said_variable("created"), do: gettext("Set a variable")
  defp said_variable("locked"), do: gettext("Locked a variable")
  defp said_variable("unlocked"), do: gettext("Unlocked a variable")
  defp said_variable("deleted"), do: gettext("Removed a variable")
  defp said_variable(_change), do: gettext("Changed a variable")

  defp said_connection("created"), do: gettext("Added an integration")
  defp said_connection("deleted"), do: gettext("Removed an integration")
  defp said_connection("release_changed"), do: gettext("Moved an integration to another version")
  defp said_connection("workspace_added"), do: gettext("Changed where an integration is used")
  defp said_connection("workspace_removed"), do: gettext("Changed where an integration is used")
  defp said_connection("release_requested"), do: gettext("Looked up an integration's release")
  defp said_connection("definition_created"), do: gettext("Wrote a service definition")
  defp said_connection("definition_updated"), do: gettext("Changed a service definition")
  defp said_connection("definition_deleted"), do: gettext("Deleted a service definition")
  defp said_connection("provider_created"), do: gettext("Added a model provider")
  defp said_connection("provider_deleted"), do: gettext("Removed a model provider")

  defp said_connection("provider_address_changed"),
    do: gettext("Changed a model provider's address")

  defp said_connection("provider_default_key_changed"),
    do: gettext("Changed a model provider's default key")

  defp said_connection("provider_keys_changed"), do: gettext("Changed a model provider's keys")
  defp said_connection("provider_key_moved"), do: gettext("Moved a model provider key")

  defp said_connection("provider_model_added"), do: gettext("Added a model to a model provider")

  defp said_connection("provider_model_changed"),
    do: gettext("Changed a model of a model provider")

  defp said_connection("provider_model_removed"),
    do: gettext("Removed a model from a model provider")

  defp said_connection("provider_default_model_changed"),
    do: gettext("Changed a model provider's default model")

  # The organisation's default model choice is written under `provider.write`, and before
  # the split of `connection.write` under that.
  defp said_connection("choice_" <> _ = change), do: said_choice(change)
  defp said_connection(_change), do: gettext("Changed an integration")

  defp said_choice("choice_set"), do: gettext("Set a model choice")
  defp said_choice("choice_changed"), do: gettext("Changed a model choice")
  defp said_choice("choice_removed"), do: gettext("Removed a model choice")
  defp said_choice("choice_locked"), do: gettext("Locked a model choice")
  defp said_choice("choice_unlocked"), do: gettext("Unlocked a model choice")
  defp said_choice(_change), do: gettext("Changed a model choice")

  defp said_time_limit("time_limit_set"), do: gettext("Set a time limit")
  defp said_time_limit("time_limit_removed"), do: gettext("Removed a time limit")
  defp said_time_limit(_change), do: gettext("Changed a time limit")

  # What was acted on, as it is called now.
  @impl true
  def subject(entry, action, names, scope, workspace) do
    id = entry.subject_id

    case entry.subject_kind do
      # The entry is about the instance's organisation: the application is in its details.
      "organisation"
      when action in [
             :"connected_application.create",
             :"connected_application.edit",
             :"connected_application.delete"
           ] ->
        text(entry.details["application_name"])

      "organisation" ->
        text(scope.organisation.name)

      "workspace"
      when action in [
             :"security_policy.edit",
             :"security_policy.lock",
             :"security_policy.set_mode"
           ] ->
        text(
          gettext("%{workspace}'s policy",
            workspace: names.workspaces[id] || gettext("n/a")
          )
        )

      "workspace" ->
        text(names.workspaces[id] || gettext("A deleted workspace"))

      "membership" ->
        case names.users[(entry.details || %{})["user_id"]] do
          nil -> text(gettext("Former member"))
          email -> text(email)
        end

      "invitation" ->
        text(gettext("An invitation"))

      "access_key" ->
        case names.access_keys[id] do
          %{label: label} when is_binary(label) and label != "" -> text(label)
          %{key_id: key_id} -> %{text: key_id, mono: true, href: nil}
          nil -> text(gettext("An access key"))
        end

      "node" ->
        text(names.nodes[id] || gettext("A machine, pool or gateway"))

      "run" ->
        case names.runs[id] do
          nil ->
            text(gettext("A run"))

          number ->
            href =
              workspace && Features.visible?(scope, :observability) &&
                ~p"/#{scope.organisation}/#{workspace}/runs/#{number}"

            %{text: gettext("Run %{run}", run: number), mono: false, href: href || nil}
        end

      "target" ->
        case names.targets[id] do
          nil -> text(gettext("A target"))
          target -> %{text: target, mono: true, href: nil}
        end

      # A source's collection, by its title as it is now, as a target's name is shown; the
      # source's word for it once its row is gone.
      "collection" ->
        case names[:collections][id] do
          title when is_binary(title) ->
            %{text: title, mono: true, href: nil}

          nil ->
            collection = SourceComponents.collection(names[:collection_nouns][id])
            text(gettext("Deleted %{collection}", collection: collection))
        end

      "rule" ->
        text(gettext("A policy rule"))

      # A secret and a variable are named in the entry itself: by name, never by value.
      kind when kind in ["secret", "variable"] ->
        case (entry.details || %{})["name"] do
          name when is_binary(name) -> %{text: name, mono: true, href: nil}
          _none when kind == "secret" -> text(gettext("A stored secret"))
          _none -> text(gettext("A variable"))
        end

      # A model choice, by the place it was set at: the workspace or the target as it is
      # called now, else as the entry named it, and the organisation for its default.
      "model_choice" ->
        details = entry.details || %{}

        case details["level"] do
          6 ->
            text(
              gettext("%{name}'s default model choice",
                name: details["name"] || scope.organisation.name
              )
            )

          level when level in [2, 3] ->
            text(
              gettext("%{name}'s model choice",
                name: names.targets[details["target_id"]] || details["name"] || gettext("n/a")
              )
            )

          _workspace ->
            text(
              gettext("%{name}'s model choice",
                name: names.workspaces[entry.workspace_id] || details["name"] || gettext("n/a")
              )
            )
        end

      # A time limit, by the place it was set at: the target or the workspace as it is
      # called now, else as the entry named it.
      "time_limit" ->
        details = entry.details || %{}

        name =
          case details["target_id"] do
            id when is_binary(id) -> names.targets[id]
            _workspace -> names.workspaces[entry.workspace_id]
          end

        text(gettext("%{name}'s time limit", name: name || details["name"] || gettext("n/a")))

      # An integration, a release and a service definition are named in the entry itself.
      kind when kind in ["connection", "integration_release", "service_definition"] ->
        case (entry.details || %{})["name"] do
          name when is_binary(name) ->
            %{text: name, mono: kind == "integration_release", href: nil}

          _none ->
            text(gettext("An integration"))
        end

      # A work item is not named yet: the page its stable address opens has no route, so
      # the entry shows its sentence and no subject until that page comes.
      _other ->
        nil
    end
  end

  # The change in a few words: what was, and what is.
  @impl true
  # A time limit, under whichever action its writer checked: the workflow, in a line, then
  # the minutes it set, or the minutes before and after. The Activity page puts the
  # workflow's name in place of its id (`ApiaryWeb.ActivityLive`).
  def change(_action, before, after_, %{"change" => "time_limit_" <> _, "workflow" => workflow})
      when is_binary(workflow) do
    minutes =
      case {minutes(before["minutes"]), minutes(after_["minutes"])} do
        {nil, to} -> to
        {_from, nil} -> nil
        {from, to} -> from_to(from, to)
      end

    Enum.reject([gettext("For %{workflow}", workflow: workflow), minutes], &is_nil/1)
  end

  def change(action, before, after_, _details)
      when action in [:"organisation.rename", :"workspace.rename"],
      do: from_to(before["name"], after_["name"])

  # A name set or emptied: an empty name shows as the edition's (`Apiary.ProductName`).
  def change(:"instance.rename", before, after_, _details),
    do:
      from_to(
        before["name"] || Apiary.ProductName.edition_name(),
        after_["name"] || Apiary.ProductName.edition_name()
      )

  # An address saved or emptied: an https address as it is, an email address, which the
  # trail does not keep, in words, and none as "None".
  def change(:"instance.support_save", before, after_, _details),
    do:
      from_to(
        support_address(before["support_address"]),
        support_address(after_["support_address"])
      )

  # The features a save turned on and off, a line each where it has one, by their titles
  # on Instance settings › Features (`ApiaryWeb.InstanceLive.Features.titles/1`).
  def change(:"instance.features_save", %{"features" => before}, %{"features" => after_}, _)
      when is_list(before) and is_list(after_) do
    turned_on = after_ -- before
    turned_off = before -- after_

    Enum.reject(
      [
        turned_on != [] &&
          gettext("Turned on: %{features}", features: FeaturesPage.titles(turned_on)),
        turned_off != [] &&
          gettext("Turned off: %{features}", features: FeaturesPage.titles(turned_off))
      ],
      &(&1 == false)
    )
  end

  def change(action, before, after_, _details)
      when action in [:"member.change_level", :"instance_admin.grant", :"instance_admin.revoke"] and
             is_map_key(before, "level"),
      do: from_to(level(before["level"]), level(after_["level"]))

  def change(:"instance_admin.grant", _before, %{"level" => level}, _details),
    do: as_level(level)

  def change(action, _before, _after, %{"purge_after" => at})
      when action in [:"workspace.delete", :"organisation.delete"] do
    case DateTime.from_iso8601(to_string(at)) do
      {:ok, at, _offset} -> gettext("Purged on %{date}", date: Format.date(at))
      _other -> nil
    end
  end

  def change(action, _before, _after, %{"relay" => relay, "port" => port})
      when action in [:"instance.mail_save", :"instance.mail_on"] and is_binary(relay),
      do: [{:m, "#{relay}:#{port}"}]

  def change(:"member.suspend", _before, _after, _details), do: gettext("Suspended")
  def change(:"member.activate", _before, _after, _details), do: gettext("Active")

  def change(:"invitation.accept", _before, %{"level" => level}, _details),
    do: as_level(level)

  def change(:"member.remove", %{"level" => level}, _after, _details), do: as_level(level)

  def change(:"access_key.add", _before, %{"key_id" => key_id}, _details),
    do: [{:m, key_id}]

  # A node created: its kind and the name it was created with, else its id.
  def change(:"node.create", _before, %{"kind" => kind, "name" => name}, _details)
      when is_binary(name) and name != "",
      do: [[kind_word(kind), " ", name]]

  def change(:"node.create", _before, %{"kind" => kind, "public_id" => id}, _details),
    do: [[kind_word(kind), " ", {:m, id}]]

  def change(:"node.edit", before, after_, _details) do
    for {field, label} <- [
          {"name", gettext("Name")},
          {"instance_limit", gettext("Machine limit")}
        ],
        Map.has_key?(after_, field) do
      rich_gettext("%{what}: %{from} → %{to}",
        what: label,
        from: limit_or_name(field, before[field]),
        to: limit_or_name(field, after_[field])
      )
    end
  end

  def change(:"node.clear_instance", _before, _after, %{"instance_id" => id} = details)
      when is_binary(id) do
    runs = if is_integer(details["runs"]), do: details["runs"], else: 0

    [
      [{:m, Apiary.ExternalText.sent(id)}],
      rich_ngettext("%{number} open run marked lost", "%{number} open runs marked lost", runs,
        number: Format.number(runs)
      )
    ]
  end

  def change(:"retention.edit", before, after_, _details) do
    for {field, label} <- [
          {"events_retention_days", gettext("Events")},
          {"log_retention_days", gettext("Log output")}
        ],
        Map.has_key?(after_, field) or Map.has_key?(before, field) do
      rich_gettext("%{what}: %{from} → %{to}",
        what: label,
        from: days(before[field]),
        to: days(after_[field])
      )
    end
  end

  # What an application's page changed, a line for each field: the key by its name alone.
  def change(:"connected_application.edit", before, after_, _details) do
    for {field, label} <- [
          {"name", gettext("Name")},
          {"address", gettext("Address")},
          {"return_address", gettext("Return address after sign-in")},
          {"public_key", gettext("Public key")}
        ],
        Map.has_key?(after_, field) do
      if field == "public_key",
        do: label,
        else:
          rich_gettext("%{what}: %{from} → %{to}",
            what: label,
            from: before[field],
            to: after_[field]
          )
    end
  end

  # The instance's settings, each by its row on Instance settings › Configuration, as it
  # was and as it is: a number of days, of invitations, or of GB.
  def change(:"instance.configure", before, after_, _details) do
    for {field, label} <- [
          {"audit_retention_days", gettext("Audit log entries")},
          {"audit_address_retention_days", gettext("IP addresses in the audit log")},
          {"prebuilt_image_max_gb", gettext("Largest environment image")},
          {"deletion_grace_days", gettext("Grace period")},
          {"invitations_per_day", gettext("Invitations a day")}
        ],
        Map.has_key?(after_, field) do
      rich_gettext("%{what}: %{from} → %{to}",
        what: label,
        from: configured(field, before[field]),
        to: configured(field, after_[field])
      )
    end
  end

  def change(:"audit.prune", _before, _after, %{"removed" => removed} = details) do
    rich_ngettext(
      "%{number} entry older than %{days}",
      "%{number} entries older than %{days}",
      removed,
      number: Format.number(removed),
      days: days(details["retention_days"])
    )
  end

  def change(:"secret.write", %{"value_id" => from}, %{"value_id" => to}, _details),
    do: from_to(from, to)

  def change(:"secret.write", _before, _after, %{"value_id" => value_id})
      when is_binary(value_id),
      do: [{:m, value_id}]

  def change(:"variable.edit", %{"name" => from}, %{"name" => to}, _details) when from != to,
    do: from_to(from, to)

  def change(action, _before, _after, _details)
      when action in [:"secret.write", :"variable.edit"],
      do: nil

  # A model choice for a workflow, levels 2 and 4: the workflow, in a line. The
  # organisation's default is written under `provider.write` (`connection.write` before the
  # split), the rest under `model_choice.write`.
  def change(action, _before, _after, %{"level" => level, "workflow" => workflow})
      when action in @choice_writes and level in [2, 4] and
             is_binary(workflow),
      do: gettext("For %{workflow}", workflow: workflow)

  # A model provider's change: the host or the default model before and after, the key's
  # name (its label, else its identity line) or the model's ID. A key's value ID shows
  # nowhere: an entry written before the key's name was stored shows no key.
  def change(action, _before, _after, %{"change" => change} = d)
      when action in @connection_writes and
             change in ["provider_created", "provider_keys_changed", "provider_key_moved"],
      do: key_name(d)

  def change(action, before, after_, %{"change" => "provider_address_changed"})
      when action in @connection_writes,
      do: from_to(before["host"], after_["host"])

  # The default key before and after, each by its name; an entry written before the names
  # were stored shows no key.
  def change(action, _before, _after, %{"change" => "provider_default_key_changed"} = d)
      when action in @connection_writes,
      do:
        from_to(
          Identity.display_name(d["from_label"], d["from_identity"]),
          Identity.display_name(d["label"], d["identity"])
        )

  def change(action, before, after_, %{"change" => "provider_default_model_changed"})
      when action in @connection_writes,
      do: from_to(before["default_model_id"], after_["default_model_id"])

  def change(action, _before, _after, %{
        "change" => "provider_model_" <> _,
        "model_id" => id
      })
      when action in @connection_writes and is_binary(id),
      do: [{:m, id}]

  def change(_policy, before, after_, %{"change" => "mode_changed"} = details),
    do: Enum.reject([from_to(before["mode"], after_["mode"]), version(details)], &is_nil/1)

  def change(_policy, _before, _after, %{"change" => _change, "subject" => subject} = details)
      when is_binary(subject),
      do: Enum.reject([[{:m, subject}], version(details)], &is_nil/1)

  def change(_policy, _before, _after, %{"change" => _change} = details), do: version(details)

  def change(_action, _before, _after, _details), do: nil

  defp minutes(n) when is_integer(n),
    do: ngettext("%{number} minute", "%{number} minutes", n, number: Format.number(n))

  defp minutes(_other), do: nil

  # A key by its label, else its identity line, as an entry's details have them, in plain
  # text: a name a person typed is not code.
  defp key_name(details), do: Identity.display_name(details["label"], details["identity"])

  # The version of the run configuration the change left in force.
  defp version(%{"version" => version}) when is_integer(version),
    do: gettext("Now v%{version}", version: version)

  defp version(_details), do: nil

  defp as_level("owner"), do: gettext("As an owner")
  defp as_level("admin"), do: gettext("As an admin")
  defp as_level("member"), do: gettext("As a member")
  defp as_level(_level), do: nil

  defp level("owner"), do: gettext("Owner")
  defp level("admin"), do: gettext("Admin")
  defp level("member"), do: gettext("Member")
  defp level(other), do: other

  defp kind_word("pool"), do: gettext("Pool")
  defp kind_word("gateway"), do: gettext("Gateway")
  defp kind_word(_node), do: gettext("Machine")

  defp limit_or_name("instance_limit", nil), do: gettext("No limit")
  defp limit_or_name("instance_limit", n) when is_integer(n), do: Format.number(n)
  defp limit_or_name(_field, value), do: to_string(value)

  defp configured("invitations_per_day", n) when is_integer(n), do: Format.number(n)
  defp configured("invitations_per_day", _other), do: gettext("n/a")
  defp configured("prebuilt_image_max_gb", nil), do: gettext("No limit")

  defp configured("prebuilt_image_max_gb", n) when is_integer(n),
    do: gettext("%{number} GB", number: Format.number(n))

  defp configured("prebuilt_image_max_gb", _other), do: gettext("n/a")
  defp configured(_days, n), do: days(n)

  defp support_address(nil), do: gettext("None")
  defp support_address("email"), do: gettext("An email address")
  defp support_address(url) when is_binary(url), do: url
  defp support_address(_other), do: gettext("n/a")

  defp days(nil), do: gettext("Forever")

  defp days(n) when is_integer(n),
    do: ngettext("%{number} day", "%{number} days", n, number: Format.number(n))

  defp days(_other), do: gettext("n/a")

  # The count of questions an entry of `work_item.answer` answered, one where it says none.
  defp answered(details) do
    case details["count"] do
      count when is_integer(count) and count >= 1 -> count
      _none -> 1
    end
  end
end
