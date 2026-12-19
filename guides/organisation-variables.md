# The organisation's variables

This guide covers the organisation's variables, with the `organisation_variables` feature,
which holds the organisation's secrets and variables: names and values every workspace of
an organisation inherits, above each workspace's variables. The quick start says where a
workspace's variables are kept and what a lock does; this guide says what the organisation
adds above them.

<!-- feature: organisation_variables -->
## The feature

`organisation_variables` is a feature and needs `security` and `secrets`. It is on by
default, and support can turn it off for an organisation. It holds the organisation's
secrets and its variables, granted together as Organisation secrets and variables. Where
an organisation does not have it, its **Secrets and variables** has no Variables tab, or
is not there at all where the features `factory` and `secrets` are off too, and its
people can't open or change the organisation's variables; variables it already has still
reach every workspace. They do not need the organisation's policy
(`organisation_policy`): they reach every workspace whether or not the organisation has a
policy, and with none they add nothing to the workspaces' security policy.

The organisation's variables are in its settings, under Organisation settings › Secrets
and variables, on the **Variables** tab.

**A run receives the variables that its workspace and target inherit from the
organisation, as they are when it starts.** Qory Apiary keeps the variables, checks them
and resolves them at every level, for each workspace and repository, and puts the result
in the run's configuration when the run starts. A later change reaches the next run, and a
run already started keeps what it received. A prebuild receives none of them. A run takes at most 63 variables and
secrets from all levels together, each counted once, and 64 KiB of names and values. A run over either limit does not start,
and its work item shows why. A run never receives a variable named PATH, a name ending in
_PROXY, or another name on the deny list.

**In a walled run, the agent reads every variable under its name.** Qory Apiary sends
each variable a second time with `AGENT_` before its name, and the agent reads the
names that start with `AGENT_`, without the prefix: it reads `AGENT_TEST_USER` as
`TEST_USER`. Where a level sets `AGENT_TEST_USER` itself, the agent reads that value of
`TEST_USER`, unless a lower level sets `TEST_USER`, or a level above locks `TEST_USER`. A run without a wall receives none of these variables, unless its machine accepts them;
then it receives every variable under the name as typed. The setup container receives
every variable, with `AGENT_` removed from the names that start with it. If a variable
without the prefix has the same name, such as `TEST_USER` beside `AGENT_TEST_USER`, the
setup container receives that variable's value. A setup that runs inside the agent's
container (`wall.setup` inside) receives only the agent's variables. `QORY_RUN_SYSTEM` and
`QORY_RUN_REPOSITORIES`, which Qory Apiary adds to a run of a software workspace, reach
the agent and the setup without the prefix, as before. A value that a setup command writes
into the working folder, such as a `.env` file, is readable by the agent. An `AGENT_` name
whose name without the prefix is on the deny list, such as `AGENT_GITHUB_TOKEN`, is saved,
and no run receives it.

## Three levels

A workspace's variables reach each of its repositories. On a target's **Secrets and
variables** tab, you override them for that repository, or add new names.
The organisation's sit above both: they reach every workspace of the organisation, and
each of their repositories.

- **A lower value overrides the organisation's, unless the organisation locks the name.**
  A workspace that sets a name the organisation sets and does not lock resolves to its
  override, for itself and its repositories, and a repository's override replaces its
  workspace's value, as without the organisation.
- **A name the organisation locks** is set at no level below it. A workspace or a
  repository that set it before the lock keeps its value, set aside: the organisation's
  is the one in force, and unlocking the name puts the lower values back in force.
- **Names are compared without case.** `LOG_LEVEL` and `log_level` are one name: an
  organisation sets a name once, and a workspace or a repository that spells a name the
  organisation sets otherwise is refused, as the organisation is when a workspace or a
  repository already spells it otherwise. The refusal names the workspace.

## What a name and a value may be

The organisation's variables keep the rules of a workspace's variables, with the same
sentences:

- A name starts with a letter or `_` and holds only letters, digits and `_`, at most 128
  of them.
- A name beginning `QORY_`, whatever its case, is refused ("names beginning QORY_ are
  reserved for Qory").
- A name beginning `AGENT_`, in capitals, is refused with nothing after the prefix ("needs
  a name after AGENT_"), with a digit after it ("must continue after AGENT_ with a letter
  or _"), or with `QORY_` after it, whatever its case ("names beginning AGENT_QORY_ are
  reserved for Qory").
  `agent_x` is an ordinary name, and `AGENT_AGENT_X` reaches the agent as `AGENT_X`.
- A value is one line of text, at most 4096 bytes; it may be empty.
- A write at any level that would raise one workspace's or one repository's variables
  above 63 variables and secrets, or above 64 KiB of names and values, counting every level that reaches it,
  is refused. A change
  of the organisation's that would take
  the organisation's variables alone, a workspace or a repository over either limit is
  refused, and the refusal names the workspace. A value a lock sets aside does not count,
  so unlocking a name, or deleting a locked one, is refused where the values it puts back
  would be over. A workspace deleted but still in its grace period counts as one in use,
  so restoring it never takes it over a limit or brings back another spelling.

The limits and the one spelling are checked on every write, the organisation's and its
workspaces', and on nothing else.

## Who

Owners and admins of the organisation change its variables: they create one, change its
value, lock it, unlock it and delete it. Owners and admins read them, and so does support,
who changes nothing. A member does not read the organisation's variables, only the
workspace's they reach. A suspended organisation is read-only.

Each change is in the organisation's audit log (Audit log, in the organisation sidebar's
first group), by the variable's name and never its value: who set, changed, locked,
unlocked or removed it.
<!-- /feature -->
