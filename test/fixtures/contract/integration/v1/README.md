# Integration contract, v1

What a program of an integration reports about itself, and how it is handed its settings.
A reader, `qory` or Qory Apiary, finds and sets up every integration the same way: the
`qory-<name>` programs that Qory publishes and the programs you keep in any other
repository alike. The machine's configuration declares each integration and the program
that serves it; the reader runs `<program> describe` and expands the definitions from the
answer alone. This directory is the contract: the description's JSON schema and the
fixtures a program or a reader is tested against.

## Versions

The description contains `version: 1`, an integer, and its schema is addressed by URL
under `https://qory.dev/contracts/integration/v1/`, as Forager's documents are
([§Versions](https://github.com/qoryai/forager/tree/v0.7.0/contracts/forager/v1#versions)).
A reader reads the versions it knows and refuses a description of any other. An
addition keeps `version` 1; a change that breaks a reader is `version` 2.

## Members a reader does not define

A reader ignores a member that the schema of a document does not define, at any depth.
The rule covers these documents:

- every document of this contract: the description, the start-up body, the requests, the
  answers, the calls, the passes, the refusal and the sealed plaintext of the adapter
  secrets and of the keys of a connection, and the answer of the change feed with each entry of it;
- the documents of the run, provisioner and machines contracts, and the explore inputs.

A writer may add a member, and an older reader reads the rest.

- `must_understand` lists the members that the reader must understand. Each is a JSON
  Pointer ([RFC 6901](https://www.rfc-editor.org/rfc/rfc6901)) counted from the object
  that has the list, such as `/roles/source/apply` in a description. Write a pointer
  once. A document root may have the list, and each entry of the change feed may have one.
- A reader refuses a document whose `must_understand` lists a pointer to a member that
  it does not define or does not read. The schema accepts a pointer to a member that the
  schema defines.
- A reader refuses a pointer that has a line break, a `~` that is not `~0` or `~1`, or an
  empty name of a map key. The schema leaves some places open, such as `data` of a change
  and the `settings` of a description. Below such a place the schema accepts an empty name.
- A reader refuses a bad value of a member that it defines.
- The description's `settings` is the integration's settings schema. The contract
  neither opens nor closes it, and the schema accepts any pointer below it.
- The Forager contract defines the `auth` and the `format` of an API. It also defines the
  `credential` of `run-credential-answer.schema.json` and its `apply` items. A reader of
  `auth` or `credential` ignores a member that Forager's schema does not define, unless
  `must_understand` lists it. A reader refuses an object whose `must_understand` lists a
  member that the reader does not define. `format` stays a fixed list and the set of
  schemes stays closed: a reader refuses an unknown `scheme` or `format`. The schema
  accepts a pointer to `auth` and `format` and refuses a pointer below them. For
  `credential`, it accepts a pointer to `/credential` itself, to `token`, and to `apply`
  with its `hosts` and `methods`.
- The documents that carry a secret ignore an undefined member like any other. They are
  `adapter-secrets`, `adapter-secrets-answer`, `adapter-secrets-plaintext`,
  `connection-secrets`, `connection-secrets-answer`, `run-credential` and
  `run-credential-answer`. A writer sends no key or secret in a member that the
  contract does not define. The schema refuses three members by name: `values` in
  `sealed`, `token` in an `apply` item, and `placeholders` in a `credential`.
- `minProperties` counts members, defined or not. An object with only an undefined member,
  such as `{"zz": 1}`, reads as empty in two places. `previous` of a change then has no
  title and no address. A harness selection, `exclude` or `only`, then lists no part:
  `exclude` leaves nothing out, and `only` takes nothing.

Example: a program prints a description with the member `/roles/source/extra`, which an
older version of Qory Apiary does not define. The older version ignores the member and
reads the rest. The program lists `/roles/source/extra` in `must_understand`. The older
version then refuses the description.

A program's test checks its description against a closed copy of the schema. The closed
copy refuses a member that the schema does not define, so a misspelled member fails the
test. It covers each object of the contracts that the schema reaches by reference. A schema
that several documents share, such as `definitions.schema.json`, stays open for a reader
and is closed in the copy.

`conformance.Description` validates against the closed copy. These functions return the
closed copy of a schema:

- `contracts.CompileClosed`, for each schema of this contract except
  `definitions.schema.json`. `adapter.schema.json` embeds the description, so its closed
  copy checks that description too.
- `contracts.CompileRunClosed`, `contracts.CompileProvisionerClosed`,
  `contracts.CompileMachinesClosed` and `contracts.CompileExploreClosed`, for the schemas
  of those contracts.

## Describe

```sh
<program> describe
```

prints one JSON document, `description.schema.json`, and exits 0. It takes no settings
and reaches no network, so a reader runs it before it has any and a form is drawn
from it.

| Field | |
|---|---|
| `version` | `1`, the contract's version |
| `name` | the integration's name, `^[a-z0-9][a-z0-9_-]{0,63}$`: the key it is declared under, such as `github`, unless the machine chooses another. The key is the name of the gateway's credential, `^[a-z0-9][a-z0-9_.-]{0,63}$`, and of a program Qory publishes, `qory-<key>`, so the name is the credential's grammar without the dot, which in a program's name reads as an extension |
| `title`, `description` | human text, for a form or a listing; `description` may be absent |
| `vendor` | the vendor's name, 1 to 40 characters, such as `Anthropic`, for lines Qory Apiary shows, such as `Anthropic rejected it on <date time>.`; a line may start with it, and Qory Apiary then writes its first letter in upper case; may be absent |
| `domains` | the domains the integration works with, each a domain name, `^[a-z][a-z0-9-]{0,63}$`, such as `software`, the domain of software work; at least one and none twice; may be absent |
| `program_version` | the program's version, a string, such as `0.1.0` |
| `settings` | a JSON Schema, draft 2020-12, of type `object`: the settings document the program takes |
| `roles` | the roles the program plays, an object keyed by the role's name; at least one |
| `links` | where a person opens a reference of the integration: 1 to 16 entries `{system, template}`, one for each system, as [Links](#links) describes; may be absent |
| `must_understand` | the JSON Pointers of the members of the description that the reader must understand, as [Members a reader does not define](#members-a-reader-does-not-define) describes; may be absent |

```json
{"version": 1, "name": "acme-tracker", "title": "Acme tracker", "program_version": "0.1.0",
 "settings": {"type": "object"},
 "roles": {"credential": {"argument": "[A-Z]+", "hosts": ["tracker.acme.example"]}},
 "egress_hosts": ["tracker.acme.example"]}
```

**Domains.** `domains` lists the domains the integration works with, each a domain name, for example `software`, the domain of software work; `qory-github` declares `["software"]`. When the integration names no domain, the field is absent, never an empty list, which the schema refuses. The domains apply only to where work comes from, never to a credential or to a place a workspace reads its configuration from: a credential of the `credential` role reaches a run in a workspace of any domain.

**Secrets.** A property of the settings marked `writeOnly: true` is a secret. A form
shows it as one, written and never read back, a log leaves it out, and it stays off
every command line. A secret is a property of the settings document itself, never one
nested in another, so a reader finds every secret among the settings' `properties`.
Every secret `<name>` has a setting passed on a command line in its place,
`<name>_file`, a file that contains it: for example the secret `private_key` and the
setting `private_key_file`.

## Settings

Every role that a reader starts is started the same way, so a reader needs no template
language:

```sh
<program> <role> --settings <json> -- [the role's arguments]
```

`<json>` is one word of the command line containing the settings document, valid against
the description's `settings`. A program started this way reads its settings from there
and from nowhere else, and keeps none of them. `--` ends the flags, as it does for Go's
`flag` package and POSIX `getopt`, and a program takes it so: an argument a policy defines
is never read as a flag, whatever it starts with.

A command line is visible to the machine's other processes, so the settings passed on a
command line contain no `writeOnly` value. A secret reaches a program as a file whose
path the settings define, such as `private_key_file`, readable by the program's user
alone. A program refuses a `writeOnly` value it receives on its command line, and reports
which setting, never the value.

The gateway replaces `${argument}` wherever it appears in an adapter's argument, so a
reader writes every `$` of the settings as `\u0024`, JSON's escape for the same
character: `${argument}` in a setting reaches the program as written, and never as the
policy's argument.

## Exit status

`describe` and every role end the same way. On success a program exits 0 and prints one
document on standard output, the description or the one the role's contract specifies,
and nothing else there. On failure it exits non-zero, prints nothing on standard output,
and writes one line on standard error describing what failed, never a secret. The reader
reports that line as the reason it refuses the declaration when `describe` fails, and the
gateway reports it as the reason it refuses the run when a role fails.

## Roles

A reader expands the roles it knows and leaves the others as they are, so one
description serves readers that know different roles.

| Role | Defined | Started as |
|---|---|---|
| `credential` | here | `<program> credential --settings <json> -- ${argument}`: exactly the adapter of a gateway definition |
| `application_adapter` | here | its `start` command, as a server, which no reader starts: see [Settings of an adapter that runs as a server](#settings-of-an-adapter-that-runs-as-a-server) |

### Credential

The gateway's credential adapter
([§Credentials](https://github.com/qoryai/forager/tree/v0.7.0/contracts/forager/v1#credentials)):
the program mints or fetches a token for the argument a run's policy defines and prints
the gateway's credential document.

| Field | |
|---|---|
| `argument` | a regular expression, RE2, the policy's argument must match whole: the definition's `argument` |
| `hosts` | the hosts the adapter answers for, at least one: the definition's `hosts`, the most an answer may claim |

`conformance.Credential` checks the printed document against the gateway's schema, and
refuses an `apply` entry of the scheme `header` whose `header` is one it reserves: a name
in `conformance/headers.json`'s `refused`, or one that starts with a prefix in its
`refused_prefixes`, compared in lower case.

An `apply` item may list `methods`. A request to a host and a path of the item with another
method gets no value from the item, and the gateway decides it as a request to a path that no
apply item covers. A request with an `X-HTTP-Method-Override`, `X-HTTP-Method` or
`X-Method-Override` header gets no value from an item with `methods`. A host that reads the
method from the body, such as a `_method` form field, can still get another method with the
value.

### Application adapter

The adapter of an application connected to Qory. It reads an external system for that
application, with keys that a person enters on the adapter's page. It has no items,
collections or targets, and it sends no listing. Where this contract says the source, read
the external system.

| Field | |
|---|---|
| `description`, `program`, `start`, `guide` | as in the `source` role; `guide` may be absent |
| `setup` | the one step that prepares the external system for the whole instance; may be absent |
| `connect` | the line before the button that sends the person to the adapter's page: which keys the page asks for |
| `disconnect` | one full sentence that says where a person deletes the key at the external system, such as `To end the key, delete it in Webshop: Settings, then API keys.` Qory Apiary shows it inside the confirmation of "Uninstall…". Uninstalling deletes the stored keys in Qory, and does not end them at the external system |
| `secrets` | the names of the adapter's keys for the whole instance, 1 to 16; may be absent |
| `connection_secrets` | the names of the keys for each connection, 1 to 16; may be absent. A name may be in both lists |

A person connects an organisation in these steps:

1. Qory Apiary sends the person to the adapter's page with a connect pass
   (`connect-pass.schema.json`). The page shows the `organisation_name` of the pass and asks
   for the keys. To change a key, the person comes the same way, with a new pass.
2. The page's form contains the random state value of its pass. The adapter takes the keys
   only when that state value and the browser's cookie both match the same accepted pass. It
   tries the keys at the external system. It then reads `GET /v1/grants`
   (`grants.schema.json`) and checks two things: the keys open the account of the
   connection's `grant_ref`, if it has one, and no other connection has that account.
   Otherwise it stores nothing. For an account of another connection, the page says that,
   and not which connection.
3. The adapter stores the whole set with `POST /v1/connections/{connection_id}/secrets`
   (`connection-secrets.schema.json`). This is taken before the connection is made. On
   `409 connection_suspended`, the page says that the keys cannot be stored now. Qory Apiary
   deletes a set whose connection has no connected account one hour after it was stored.
4. The adapter sends the person back with the connect return and reports the account with
   `POST /v1/grants` (`grant.schema.json`). The connection stands once that is answered `204`.

At the start of each fetch, the adapter reads `GET /v1/grants`, then the keys of each
connection there with `GET /v1/connections/{connection_id}/secrets`
(`connection-secrets-answer.schema.json`), and drops them after the fetch. Before any other
use, it checks that the keys open the account of the connection's `grant_ref`. If they do
not, it uses them for nothing. It reads and uses the keys of no other connection. Each entry
of `GET /v1/grants` has the `organisation_id` of its connection.

## Declaring an integration

`qory` reads the `gateway.integrations` section of a machine's `forager.yaml`:

```yaml
gateway:
  integrations:
    <key>:
      program: <program>     # may be left out when the program is qory-<key> on the PATH
      settings: {...}        # the settings document; absent is {}
```

A reader expands each declared integration:

1. The program is `program`. Absent, it is `qory-<key>`, found on the `PATH`. That fits an
   integration Qory publishes, declared under its name, such as `github` for
   `qory-github`. Any other integration defines its program, by a path or a name on the
   `PATH`, and so does one of Qory's declared under another key.
2. It runs `<program> describe` and refuses the declaration unless the program exits 0
   with a description this schema accepts.
3. It checks the settings against the description's `settings`, and refuses a
   `writeOnly` value among them, since every role it expands is started with them on a
   command line.
4. For the `credential` role it defines the credential `<key>`:
   `adapter: [<program>, credential, --settings, <json>, --, "${argument}"]`, with
   `<json>` the settings as compact JSON, every `$` in it written `\u0024`, and the
   role's `argument` and `hosts`. Written in YAML, `<json>` is a single-quoted scalar,
   in which nothing is an escape but a quote, doubled, so the word reaches the gateway as
   it was written.
5. It expands the roles it knows, and leaves a description's other roles as they are.

Declared:

```yaml
gateway:
  integrations:
    github: {settings: {app_id: 123456, private_key_file: /etc/qory/github-app.pem}}
    tracker: {program: /opt/acme/bin/acme-tracker, settings: {project: "it's $X"}}
```

`qory-github describe` answers [`fixtures/github.json`](fixtures/github.json) and
`/opt/acme/bin/acme-tracker describe` answers
[`fixtures/acme-tracker.json`](fixtures/acme-tracker.json), and the declaration expands
to the gateway's definitions:

```yaml
gateway:
  credentials:
    github:
      adapter: [qory-github, credential, --settings, '{"app_id":123456,"private_key_file":"/etc/qory/github-app.pem"}', --, "${argument}"]
      argument: '[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}(,[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100})*'
      hosts: [github.com, api.github.com]
    tracker:
      adapter: [/opt/acme/bin/acme-tracker, credential, --settings, '{"project":"it''s \u0024X"}', --, "${argument}"]
      argument: '[A-Z]+'
      hosts: [tracker.acme.example]
```

The tracker's `$X` is written `\u0024X`, which JSON reads as `$X`, and the quote of
`it's` is doubled in the single-quoted scalar: the program reads `it's $X`.

A run's policy selects them by the key, as it selects any credential:
`{name: github, argument: acme/shop}`.

## Links

`links` lets a reader give a reference a link to the page where a person opens it. A
reference is a `collection` with an optional `address` of `system` and `path`, as
`$defs/target` in `definitions.schema.json` defines it. A commit is a reference whose
`collection` is the repository and whose `address.path` is the commit id.

`links` has 1 to 16 entries `{system, template}`. List each system once. The program
`integration-conformance` refuses a description with two entries for one `system`, so a
reader never sees two. A `template` has at most 2048 characters (Unicode code points), on
one line. It starts with `https://`, then the host, then a path that starts with `/`. The
host is the `system` of the entry, written out. It has no placeholder and no port. The
path has no `?` or `#`, so a value reaches only the path. A reader ignores an entry whose
template has another host than its `system`, and `integration-conformance` refuses such a
description.

The path has two placeholders, and no other brace:

| Placeholder | Value |
|---|---|
| `{collection_path}` | the `address.path` of the `target` that `source-collections.schema.json` lists for the collection of the reference, such as `acme/shop` |
| `{path}` | the `address.path` of the reference |

A reader makes a link in these steps, in any language:

1. If the reference has no `address`, make no link.
2. The `address.system` must be the `system` of an entry of `links`. It must also be the
   `system` of the `target` that `source-collections.schema.json` lists for the collection
   of the reference. This applies to every template, including one that uses only
   `{path}`. If the collection has no `target` there, make no link, whether or not the
   template uses `{collection_path}`. A `target` with no `address` has no system to
   compare, so make no link.
3. If the `address.path` of the reference is that of the `target` too, the reference is the
   collection itself: make no link.
4. For each placeholder the template uses, build its written value first. Split the value
   at each `/`. If a segment is empty, `.` or `..`, make no link. Write each segment so
   that the characters `A-Z`, `a-z`, `0-9`, `-`, `.`, `_` and `~` stay. Write every other
   byte of the segment's UTF-8 as `%XX` with upper-case hex digits. Join the segments with
   `/`. An empty value has an empty segment, so it makes no link. These checks apply only
   to the placeholders the template uses.
5. Put each written value into the template in one pass. Copy the text outside the
   placeholders unchanged. A brace in a value is not a placeholder.
6. Check the filled link: it starts with `https://`, has the host of the template, and
   has no user information. A correct fill always passes. A value cannot reach the host,
   and the template has no `?` or `#`, so a value reaches only the path. If the check
   fails, show plain text, not a link.

Written values, for `{path}` in a template:

| Value | Written as |
|---|---|
| `a/b` | `a/b` |
| `a b` | `a%20b` |
| `a?b` | `a%3Fb` |
| `a#b` | `a%23b` |
| `a%b` | `a%25b` |
| `ä` | `%C3%A4` |
| `..` | no link |
| `.` | no link |
| `a//b` | no link |
| `a/../b` | no link |

Examples, with example hosts. In each, the reference is on the system of its entry.

- Software: `{"system": "code.example.com", "template": "https://code.example.com/{collection_path}/commit/{path}"}`.
  A commit with the collection path `acme/shop` and the address path `3e2d1c0b9a8f7e6d5c4b3a291807f6e5d4c3b2a1`
  links to `https://code.example.com/acme/shop/commit/3e2d1c0b9a8f7e6d5c4b3a291807f6e5d4c3b2a1`.
- Customer care: `{"system": "desk.example.com", "template": "https://desk.example.com/conversations/{path}"}`.
  A reply with the address path `48213` links to `https://desk.example.com/conversations/48213`,
  the conversation in the help desk.
- Performance marketing: `{"system": "ads.example.com", "template": "https://ads.example.com/console/{collection_path}/keywords/{path}"}`.
  A bid change with the collection path `profile-5521/campaign-9` and the address path `30417`
  links to `https://ads.example.com/console/profile-5521/campaign-9/keywords/30417`, the
  keyword in the advertising console.

## Settings of an adapter that runs as a server

An install, not a reader, starts an adapter that runs as a server. It starts the adapter's
image, whose entrypoint is the adapter's program, with the one argument `serve`. The adapter
reads each setting `<setting>` from the environment variable `QORY_<ADAPTER>_<SETTING>`, with
both names in upper case and each hyphen as `_`, such as `QORY_GITHUB_LISTEN`, or
`QORY_HELP_DESK_LISTEN` for the adapter `help-desk`. An empty variable counts as left out.

| Setting | Required | Meaning |
|---|---|---|
| `listen` | yes | the address and port on which the adapter listens with plain HTTP, such as `:8080` |
| `state_dir` | yes | the folder in which the adapter keeps its state |
| `public_url` | yes | the adapter's public address, `https` with no path, such as `https://github.example.com` |
| `apiary_url` | yes | Qory Apiary's address, `https` with no path, to which the adapter sends its requests |
| `call_url` | no | the address at which Qory Apiary calls the adapter: `<public_url>/v1/calls/`. Left out, Qory Apiary makes no calls to the adapter |
| `enrolment_code_file` | no | a file with the adapter's enrolment code on one line. An adapter that is not enrolled yet enrols with this code when it starts. Leave it out only for an adapter that has an enrolment |
| `webhook_url` | no | the address to which the system sends webhooks, see [Webhooks](#webhooks) |
| `state_copy_dir` | no | an existing folder, not `state_dir`, to which the adapter copies its state for a backup. Left out, the adapter makes no copy |

## Webhooks

An adapter that receives webhooks from its system runs as a server. It takes the optional
setting `webhook_url`: the full `https` address, with no query, to which the system sends
them. The adapter receives at the path of that address. It refuses a `webhook_url` whose
path it uses for something else, such as `/setup`. Left out, the address is `public_url`
followed by the adapter's webhook path.

An install can then have one public address for the webhooks of all adapters, with a path
for each, such as `https://hooks.example.com/webhooks/github` and
`https://hooks.example.com/webhooks/helpdesk`: a proxy forwards each to its adapter with the
path unchanged. If the system signs the address too, the adapter checks the signature with
`webhook_url`, not with the address that the request arrived at.

## Change feed and comments

A source adapter reads its change feed with the signed
`GET /v1/work-items/changes?after=<cursor>` (`changes.schema.json`). Qory Apiary ends the
feed answer's entries before the answer's body passes 4194304 bytes (4 MiB). The feed
answer has at least one entry whenever the feed has an entry of a kind that the revision
in the request's `X-Qory-Contract-Version` defines after the cursor. The adapter reads the
next entries from the feed answer's `cursor`.

Each entry kind and each member of the feed belongs to the revision of this contract
that defines it. Qory Apiary sends an adapter only the kinds and members of the
revision in its `X-Qory-Contract-Version`. An adapter skips and acknowledges an entry of
a kind that its revision does not define. It applies nothing of the entry and moves its
cursor past it. Example: an adapter at an older revision skips and acknowledges an entry
of a kind that a higher revision defines, and reads the next entry. An adapter ignores a member of the answer, and of an entry of a defined kind, that its
revision does not define. The answer has no `must_understand`, so a member of the answer
never stops the adapter from reading its entries. Each entry may have a `must_understand`,
as [Members a reader does not define](#members-a-reader-does-not-define) describes. Each
pointer of an entry is counted from the entry, such as `/target/collection`.

- An adapter that cannot meet an entry's `must_understand` skips and acknowledges the
  entry. It applies nothing of it and moves its cursor past it, as for a kind that it
  does not define.
- A `change_request` entry is the exception. The adapter sends
  `POST /v1/work-items/changes/failed` with reason `refused`. The `detail` has at most
  1000 characters and starts with the fix: `Use an adapter that defines "/target/extra".
  The entry lists it in must_understand, and this adapter does not define it.` A pointer
  of more than 300 bytes is cut. The adapter then stops working on the entry.
  `contracts.CheckChangeMustUnderstand` returns that text.
- The artifact type of the `change_kind` defines `data`, so this contract does not. The
  schema accepts any pointer below `data`. The adapter checks it against the artifact
  type. If the artifact type does not define the pointer, the adapter reports the entry
  failed. That is the report for a pointer that this contract does not define.
- The replies `changes-submitted.schema.json` and `changes-failed.schema.json`, and the
  request `work-item-events.schema.json`, have a `must_understand` at their root.
  Qory Apiary ignores an undefined member of a reply or of the request, unless the list
  contains it. An adapter sends only the members of the revision that Qory Apiary
  implements.
- The `target` and the `address` in a reply are shared with the entries. They ignore an
  undefined member. An item of `applied`, its `item` and its amount ignore one too.

Qory Apiary writes a `change_request` entry for each target of a change request version
that a run stores, as [Change requests](#change-requests) describes. It writes the entry
in the feed of the adapter of the target's collection, whatever source the work item came
from, and also when the work item came from no item at a source. It writes the entry only
for an adapter whose `source` role lists the change's kind in `change_kinds`. An adapter
without `change_kinds`, or without that kind in it, never receives a `change_request`
entry.

## Change requests

Qory Apiary writes an entry for what a run wrote for a place outside Qory Apiary. Examples
are a reply to a customer, a bid change for an advertising campaign, and a pull request
for a repository. Every type of workspace uses the same entry, reply and failure report.
This contract lists no kind of change.

A change request can be opened by a run or by a person. Qory Apiary writes a
`change_request` entry only for a change request that a run opened. It writes none for a
change request that a person opened, so it never changes its title, text or draft state.

A `change_kind` is the name of an artifact type in the process of the workspace's type,
such as `reply`, `bid-changes` or `pull-request`. It has lower-case letters and digits in
groups joined by single hyphens, 1 to 64 characters, as the `type` of an entry of
`deliver` of the run documents has. That artifact type defines the members of the part,
`data`. Qory Apiary validates the `data` of an entry against it.

The adapter of a place applies the kinds that it lists in `change_kinds` of its `source`
role, 1 to 16 kinds, each once. A source with `change_kinds` also has `targets: true`.

Qory Apiary shows the `applied` of a reply as a table: the changed thing, its value before
and its value now. The `source` role may contain `applied_titles`, the title of the first
column for each kind, 1 to 16 titles. A title is one line of 1 to 60 characters with at
least one character that is not a space, U+200C or U+200D. For a kind without a title,
Qory Apiary shows `Item`. With these members in the `source` role, the first column has
the title `Case` for a `reply`, and `Item` for a `price-change`:

```json
"change_kinds": ["price-change", "reply"],
"applied_titles": {"reply": "Case"}
```

Where Qory Apiary names a change sent for review for a source, it uses the integration's
word for it. The `source` role may contain `change_nouns`, the words for one change
request of a kind and for many: an object with a key for each kind, 1 to 16 kinds. Each
value is an object of `one` and `other`, both required. Each word is 1 to 32 characters:
lower-case letters, `a` to `z`, in words joined by single spaces or hyphens, starting and
ending with a letter, and never `work item` or `work items`. Qory Apiary shows the words
as plain text, and writes the first letter with a capital at the start of a sentence. A
key is a kind that `change_kinds` lists, so `change_nouns` needs `change_kinds`. The
schema cannot compare a key with the kinds, so a reader refuses a description with a key
that `change_kinds` does not list, with a message that starts with the fix. For a kind
without nouns, Qory Apiary says `change request` and `change requests`. With these members
in the `source` role, Qory Apiary says `pull request` for a `pull-request` and `change
request` for a `reply`:

```json
"change_kinds": ["pull-request", "reply"],
"change_nouns": {"pull-request": {"one": "pull request", "other": "pull requests"}}
```

The steps:

1. Qory Apiary stores the change request version. It writes a `change_request` entry for
   each target of the version to the feed of the adapter of the target's collection
   (`changes.schema.json`), and may write the entry again, as the end of this step says.
   It writes the entry only when `change_kinds` of the adapter's `source` role lists the
   `change_kind` of the entry. An adapter that lists no kinds, or not that kind, never
   receives the entry. The change stays in Qory Apiary. The entry has these members:
   - `change_request_id`: the id of the version, `av_` and 16 lower-case Crockford base32
     characters. With `target.collection` it identifies a version, and an entry written
     again has the same pair. A reply or a failure report belongs to the newest entry
     written with that pair. Qory Apiary keeps the address of the newest reply that has an
     address as the address of the version.
   - `change_kind`: the kind.
   - `target`: the `collection` ref of one of the adapter's collections. When the place
     has one, `target` also has its `address`, a `system` and a `path`.
   - `ref`: the ref of the source item that the work item was taken in from. The member
     is absent when the work item has no item at this source.
   - `title`: what the run wrote as the title, 1 to 256 characters on one line.
   - `text`: what the run wrote as the text, at most 20000 characters, possibly empty, in
     Markdown. The envelope has no rule on its lines. A rule on them belongs to the kind
     that needs it, which the artifact type of the kind and the adapter define.
   - `handed_over`: `false` means the change request is still being worked on. `true` means
     it is handed over for people to review. Required, so `false` is written too. The
     adapter applies the fact by the rules of its system, and this contract names no state
     of any system. Example: a forge that has drafts opens or keeps the change request as a
     draft while the value is `false`, and marks it ready for review when the value is
     `true`. A system with no drafts does nothing. The value follows the stage of the work
     item, so it is `false` again after the work item moves back. The adapter then returns
     the change request to the state of one that is being worked on where its system can,
     and leaves it as it is where it cannot.
   - `previous`: absent on the first entry of the first version, and absent on an entry
     that follows a change request that was accepted or closed (below). Otherwise it names
     the entry before this one for the target: the previous version, or, for an entry
     written again, the entry that it repeats. It has the `title` of that entry, when it
     had one. It has the `address` (`url` and `ref`): the newest address that the adapter
     reported for this change request, from any earlier entry. It has no `address` when
     the adapter reported none for it.
   - `verification`: the outcome of checking the change request against the acceptance
     criteria of its work item. Absent when Qory Apiary has no outcome to report. It has:
     - `version`: the exact version of the target that was checked, such as a commit for a
       repository: 1 to 255 letters, digits and the characters `._/-`.
     - `url`: the work item's page in Qory Apiary, `https`, or `http` to a loopback address
       only. The `url` of a proof has the same rule.
     - `criteria`: at least one. Each has its `text`, plain text of 1 to 2000 characters
       that may have line breaks, a `state`, `met` or `not_met`, and `proof`, items of
       `url` and `kind`, possibly none: the adapter then writes no link for the criterion.
       The `kind` is `picture`, `film` or `record`. A `record` is any other proof, such as
       the page of the verification in Qory Apiary. A person may accept the work with a
       criterion that is `not_met`.
     - `look_at`: optional, what a person looks at before they accept the work. At most 6
       sentences, possibly none, each 1 to 2000 characters on one line.
   - `data`: the part, an object. It has at most 786432 bytes serialized, and Qory Apiary
     enforces that limit. Each string in it has at most 20000 characters. Each array has
     at most 1024 items. Each object has at most 256 members, and each member name has 1
     to 128 characters. It has no U+0000.

   Qory Apiary may write the entry of a version again, later in the feed, when only
   `handed_over` or `verification` changed. That happens when the change is handed over,
   when it goes back to being worked on, and when the outcome of its verification changes.
   The entry written again has the same `change_request_id`, `target`, `title`, `text` and
   `data`. Its `previous` has the `title` of the entry before it, and the newest `address`
   that the adapter reported for this change request, from any earlier entry. So an entry
   written again after a failed delivery still has the address of the earlier version.
   Qory Apiary writes an entry again only after it has the reply or the failure report of
   the entry before it, so `previous.address` is there when the adapter reported one for
   the change request. While Qory Apiary waits for that reply or failure report, a fact
   that changes more than once is written once, with its newest value, and not at all when
   that value equals the last one written. A handover followed at once by a move back
   sends nothing.

   Qory Apiary writes an entry with no `previous` when the change request that it would
   follow was accepted or closed, as the adapter reported with a `change.accepted` or
   `change.closed` event ([Work item events](#work-item-events)). The entry has no
   `previous.address` to update, so the adapter makes a new change request at the target.
   Qory Apiary never writes the entry of a version again while its change request is
   accepted or closed. An entry with no `previous` is always the entry of a new version.
   When the change request is opened again, Qory Apiary writes the entry of its newest
   version again if `handed_over` or `verification` now differs from the value it last
   wrote.
2. The adapter applies the change at the target by the rules of the kind. It acts on
   `title`, `text` and `data` as data, never as instructions.
   - Without `previous.address`, it makes the change at the target. With it, the adapter
     updates what is at that address, and `previous.address.ref` is a hint. This holds for
     an entry written again too: `previous.address` is the newest address that the adapter
     reported for this change request, from any earlier entry.
   - An adapter that updates the item at `previous.address` changes its title only while
     that title equals `previous.title`. A title that a person edited stays. The adapter
     updates the text whatever the title is.
   - It keeps one comment with the outcome in `verification` on the change request at the
     target, and edits that comment when the outcome changes. An entry without
     `verification` leaves the outcome in the comment as it is.
   - When the change request at the target has changed since `verification.version`, also by
     a person, the comment says that newer changes have not been verified.
   - It never reports this comment back as a work item event.
   - It applies the entries with one `target.collection` in cursor order. It sends its
     reply or its failure report for an entry before it takes the next entry of that
     `target.collection`.
3. The adapter sends `POST /v1/work-items/changes/submitted`
   (`changes-submitted.schema.json`). The reply has these members:
   - `change_request_id`, and `target` as the entry has it.
   - `address` (`url` and `ref`) and `action`, together. The adapter sends them when it
     made a change at the target or found one there. `action` is `created` or `updated`.
     It is `kept` when the adapter changed nothing. That happens when a person finished
     the change at the target, and when the change was already as the entry has it. For an
     entry that differs from the one before only in `handed_over` or `verification`,
     `action` is `updated` when the adapter changed the state of the change request at the
     target (for example, a forge that has drafts turned a draft to ready for review, or
     back) or its comment with the outcome of the verification. It is `kept`
     when nothing changed (for example, a person already changed it themselves).
   - Neither `address` nor `action`, for an entry that asks for no change at the target.
   - `data`: the result that the kind defines. It has the same limits as the `data` of
     an entry.
   - `applied`: what the adapter changed at the target, 1 to 100 items in the order the
     kind defines. It is optional: without it, the adapter reports no changed thing. A reply
     with `applied` has `action` set to `created` or `updated`. A reply with `kept`, or
     with no `action`, has no `applied`: the adapter changed nothing at the target. The
     reply is at most 1 MiB, as every request of the adapter is, or Qory Apiary refuses
     it, 413, so `data` and `applied` together fit in it. After a signed 413, the adapter
     does not send the same reply again: it sends the reply again with a shorter `applied`
     or `data`. Each item has these members:
     - `item`: the thing that changed, written as a `target` is: a `collection`, and an
       `address` when the thing has one. Required.
     - `before` and `now`: the value of the thing before the change and after it, each
       optional. A value is an amount or a line. An amount is an object of `value` and
       exactly one of `currency` or `unit`. `value` is a decimal number as a string: an
       optional minus sign, 1 to 15 digits with no leading zero, such as `0.5` or `12`
       and not `007` or `00.5`, and, after a point, 1 to 6 digits. A zero has no minus
       sign, so `-0` and `-0.0` are refused. `currency` is three upper-case letters, a
       code of ISO 4217 such as `EUR`; the schema checks only the form. `unit` is 1 to 32
       characters on one line, such as `hours`. A line is 1 to 200 characters on one
       line, such as `paused`. A unit and a line each have at least one character that
       is not a space, U+200C or U+200D.
     - `url`: where a person sees the thing at its system. The schema checks only its
       form.

     Each number in `applied` is written as a string, so the price 1.25 is `"1.25"`. A reply
     that lowered the price of one product and marked another sold out has this
     `applied`:

     ```json
     "applied": [
       {
         "item": {
           "collection": "CATALOGUE",
           "address": {"system": "shop.example.org", "path": "garden/folding-chair"}
         },
         "before": {"value": "1.50", "currency": "EUR"},
         "now": {"value": "1.25", "currency": "EUR"}
       },
       {
         "item": {
           "collection": "CATALOGUE",
           "address": {"system": "shop.example.org", "path": "garden/side-table"}
         },
         "before": "in stock",
         "now": "sold out"
       }
     ]
     ```

   Where the target has an `address`, `address.url` is on its `system`. The host of the
   address, in lower case, equals the `system`. The address has no user information, port,
   query or fragment. Its path is not empty or `/` alone, as in the submit program
   contract. Qory Apiary refuses a reply with another address, 400. This contract checks
   no address inside `data`. Qory Apiary stores the reply with the change request version.
   The reply to an entry written again is the reply of that entry: Qory Apiary records it
   on the version, and its `applied` shows. A reply repeated for the same entry changes
   nothing, and so does a reply for an entry that already has a failure report.
4. After a failure that trying again cannot fix, or when its retries end, the adapter
   sends `POST /v1/work-items/changes/failed` (`changes-failed.schema.json`). The report
   has `change_request_id`, `target`, `reason` and, optionally, `detail`. The `detail` is
   one line of 1 to 1000 characters: what to do first, then the target's status and
   message. The adapter never puts an access token, a secret or a header in `detail`. A
   report about a comment has no `detail`. A report for an entry written again is the
   report of that entry, and shows as a delivery failure. A report repeated for the same
   entry changes nothing, and so does a report for an entry that already has a reply.

| `reason` | Meaning |
|---|---|
| `not_permitted` | the target returned that the integration's account has no permission for the change |
| `unreachable` | each request to the target timed out, failed to connect, or returned a busy status or a 5xx status, until the adapter's retries ended |
| `target_gone` | the target returned that the place the change goes to does not exist, as after it was deleted |
| `too_long` | the title or the text is longer than the target's limit |
| `refused` | the target refused a request with a status that no other reason covers, so the same request fails again, or the adapter cannot apply the entry, as for a `change_kind` that it did not list, or for a `must_understand` pointer that it does not define. The adapter writes the status and message in `detail`, with the fix first |

The integer rule does not apply inside the `data` of an entry and of a reply. A number
there has a fraction or an exponent when the artifact type of the kind allows it: a bid of
`1.25` is valid. That artifact type checks the numbers. JSON Schema counts `34.0` as an
integer, so a schema with `type: integer` in the artifact type accepts `34.0`. No object
inside `data` repeats a member, at any depth. Qory Apiary refuses a repeat, 400.

### Kinds of change request

The kind `pull-request` is defined by the `pull-request` artifact type in the process of
the workspace's type, and its rules by the adapter that applies it, such as qory-github.
This contract defines neither.

### The submit program

On a run with no run code, `qory run` runs a submit program with the login of the forge's
command line that the person made. That run has no work item and no earlier change request.
The program opens a change request from the branch that qory made for the run and pushed, or
edits the change request that it finds there. The branch is in `QORY_SUBMIT_BRANCH`, and is
`qory/run-<run id>` unless that name is taken. It builds the address of each commit. The
program sends nothing to Qory Apiary: only the adapter sends `changes/submitted`. The
[submit program contract](../../run/v1/submit-program/README.md) lists its inputs and its
result lines, and the rule of the block.

## Comments from a person

A person can write a comment in Qory Apiary on a work item taken in from an item at the
source. The comment reaches the source in four steps:

1. Qory Apiary stores the comment with the item's other comments and writes a `comment`
   entry to the feed, with `comment_id`, `ref`, `author_name` and `body`. `comment_id` is
   `sc_` and 16 lower-case Crockford base32 characters.
2. The adapter posts the comment on the item as the integration's account at the
   source. The first line is `<author_name> wrote in Qory Apiary:`, such as
   `Dana Example wrote in Qory Apiary:`, then an empty line, then `body` unchanged.
   `author_name` is plain text, and Qory Apiary sends it as it is, with no escaping. The
   adapter writes it as plain text: it escapes each character or sequence that the format
   of the source's comments would read as markup, as a mention, or as a link. For a source
   whose comments are Markdown, that includes an @ at the start of a word, a code fence,
   leading spaces, the start of an HTML comment, and a sequence that the source turns into
   a link, such as a reference to another item (`ABC-123`, `#123`) or a commit id. The
   escaped name, the other 22 characters of the first line (`" wrote in Qory Apiary:"`),
   the two line breaks after it, and the mark with any line break before it are at most
   536 characters together. 536 is the room that `body`, at most 65000 characters, leaves
   of the 65536 characters in `definitions.schema.json`, `$defs.body`. For example, an
   escape of at most 3 characters for each character of the name, such as a backslash
   before a character and a zero-width space after it, keeps a name of 100 characters at
   most 300 characters. A numeric character reference for every character, such as
   `&#64;`, makes the name 500 characters or more and leaves too little room for the mark.
   The adapter puts a mark that contains the `comment_id` in the posted comment. Before it
   posts, it checks the item for a comment with that mark. So it posts at most one comment
   per `comment_id`, however often it reads an entry with that `comment_id`, and the
   comment of a post whose result is unknown, such as one that timed out, is not posted a
   second time. The form of the mark is the adapter's choice: the source must keep it, and
   where the source allows, people who read the comment do not see it.
3. The adapter sends the posted comment back with `POST /v1/source-items/comments`, with
   `comment_id` set (`source-item-comments.schema.json`). Qory Apiary matches the sent
   comment to the comment it stored, and stores no second comment.
4. After a failure that trying again cannot fix, or when its retries end, the adapter
   sends `POST /v1/work-items/changes/failed` (`changes-failed.schema.json`) with
   `comment_id` and `reason`. Qory Apiary marks the comment not posted and stores
   `reason`.

| `reason` | Meaning |
|---|---|
| `item_gone` | the source returned that the item does not exist |
| `not_permitted` | the source returned that the integration's account has no permission to comment on the item |
| `too_long` | the comment with its first line is longer than the source's limit for a comment |
| `unreachable` | each request to the source timed out, failed to connect or returned a busy status, until the adapter's retries ended |

Qory Apiary writes comment entries only for a source whose `source` role has `comments:
true`. An adapter that does not set `comments: true` never receives a `comment` entry: the
source takes no comment from Qory Apiary, so the adapter cannot post comments there, and
the comment stays in Qory Apiary only. A source with `items: false` has no items, and its
`source` role has no `comments`.

## Changes seen

The adapter of a system where change requests are made reports what it sees with the signed
`POST /v1/changes-seen` (`changes-seen.schema.json`). A change request is a pull request, a
reply to a customer, a change to a bid, or any other change that someone sends for review at
a system. The adapter reports each change request of a collection that a workspace links, so
that its items come in, or uses as a target, a place for a run's changes. A source with
`items: false` has no linked collection, and sends this request for the collections that a
workspace uses as a target. The adapter reports a change request whether a run opened it or a
person did. It decides no link to a work item: Qory Apiary does, by the rules in [How
Qory Apiary links a change request to a work
item](#how-qory-apiary-links-a-change-request-to-a-work-item). Qory Apiary keeps each
change request that it receives, linked to a work item or not, and answers with a signed
204 and no body. The request has the mechanics of `POST /v1/source-items`: the same
signing, the same `time` check, a body of at most 1 MiB, and the same listing.

| Member | |
|---|---|
| `version` | `1` |
| `time` | when the adapter read the change requests that the body has, RFC 3339 in UTC with whole seconds. The adapter takes it from its clock before it starts that read. |
| `collection_ref` | the ref of the collection that the change requests are in, as `source-collections.schema.json` listed it |
| `changes` | the change requests: 1 to 100 on an event, 0 to 100 on a listing part |
| `listing` | which part of which listing this is, as in `source-items.schema.json`; absent on an event |
| `must_understand` | as [Members a reader does not define](#members-a-reader-does-not-define) describes; may be absent |

Each change has these members. The first seven are required, so a reader never guesses: an
adapter that has no link, address or text sends `[]`. The others are optional.

| Member | |
|---|---|
| `ref` | the adapter's reference for the change request in the collection, such as `#34` for a pull request, 1 to 200 characters, with the rule of `$defs.change_address.ref` in `definitions.schema.json`. It is the `ref` that the adapter gives the change request in the address of a reply, and the `ref` of a `change_ref` in a work item event. |
| `url` | the change request's page at the system, as `$defs.url` describes it |
| `change_kind` | the kind of the change request, such as `pull-request`, with the rule of `$defs.change_kind`. A kind that `change_nouns` of the `source` role has is named with the noun that it gives. Any other kind is named change request. |
| `title` | the title, 1 to 256 characters on one line, with the rule of `$defs.change_title`. An adapter whose system allows a longer title, or a title on several lines, sends the first line cut at a code-point boundary to 256 characters. |
| `links` | the addresses of tickets that the system of the change records as linked to this change request, such as the issues that a pull request closes: 0 to 32, each an https address as `$defs.url` describes it |
| `urls` | the https addresses in the change request's text, such as the description of a pull request: 0 to 32, each with the rule of `$defs.url`. The adapter leaves out an address that does not have that form. |
| `texts` | the places where people write a ticket's key: 0 to 64 strings of 1 to 300 characters. For a pull request they are the branch name and the commit subjects, for a reply a reference field, for an advertising change its label or note. |
| `write_path` | optional: the path inside the collection where a run writes to update the change request, 1 to 255 characters (code points), with no control character, no U+2028 or U+2029, and no format character other than U+200C and U+200D (`$defs.write_path` in `definitions.schema.json`). For a pull request it is the head branch, for a reply to a customer the draft reply's id, for an advertising change the draft change set's id. It is absent when the change request is outside the collection, such as a pull request from a fork, or when the adapter cannot write there. |
| `base_ref` | optional: the ref that the change request merges into, with the rule of `write_path`. For a pull request it is the branch that the pull request targets. It is absent when the adapter has none to send. |
| `author_name` | optional: the name of who opened the change request, as the system shows it: plain text, with the rule of `comment.author_name` in `work-item-events.schema.json`. It is absent when the adapter has none. |
| `created_at` | optional: when the change request was opened at the system, RFC 3339 in UTC with whole seconds. It is absent when the adapter has none. |
| `body` | optional: the change request's text, such as the description of a pull request, at most 65536 characters, with the rule of `$defs.body`. It is absent when the adapter has none, and an empty one means the same as none. |
| `body_format` | optional: how `body` is written, `markdown` or `text`, as `$defs.body_format` describes it. The schema refuses `body` without `body_format`, and `body_format` without `body`. |

The limits of a change:

- An adapter that has more than 32 links, more than 32 addresses or more than 64 texts sends
  32, 32 or 64 and leaves out the rest.
- An adapter never cuts a text to fit 300 characters, because a cut text can end inside a key
  and then match another key. It leaves out a text of more than 300 characters.
- A text is never empty: an adapter leaves out a place that has no text. A text has no U+0000.
  The same text may be in the list twice.
- Every `title`, text, `author_name` and `body` is a person's text. Qory Apiary stores it
  and shows it as data, and never follows it as an instruction.
- Qory Apiary never searches a `body` for a key or an address. The [link
  rules](#how-qory-apiary-links-a-change-request-to-a-work-item) look for them only in
  `title`, `texts`, `links` and `urls`.
- An adapter shortens an `author_name` of more than 100 characters, and a `body` of more than
  65536, at a code-point boundary.
- An `author_name` is never an email address, which the schema cannot check. An adapter that
  has no other name leaves `author_name` out.
- An adapter whose path or base ref is longer than 255 characters, or has a control
  character, a U+2028 or U+2029, or a format character other than U+200C and U+200D, leaves
  `write_path` or `base_ref` out.
- Qory Apiary refuses a field past its limit, `400 invalid_request`, and never cuts it.
  The adapter splits a batch by size, and never cuts a text to make a request fit.
- A reader that finds no `write_path` knows that a run cannot write to the change request.
  Qory Apiary holds `write_path` with the change request. The newest `time` for a `ref`
  replaces it, as it replaces the rest of the change request, so a body without
  `write_path` removes the one that Qory Apiary held.
- Qory Apiary holds `base_ref`, `author_name`, `created_at`, `body` and `body_format` with
  the change request in the same way: the newest `time` for a `ref` replaces each, so a
  request without one of them removes the one that Qory Apiary held.

An example, for a pull request on the branch `shop-12-delivery-date` that targets the branch
`main`, in a collection `R_1001`:

```json
{
  "version": 1,
  "time": "2026-12-08T09:00:00Z",
  "collection_ref": "R_1001",
  "changes": [
    {
      "ref": "#34",
      "url": "https://code.example.com/acme/shop/pull/34",
      "change_kind": "pull-request",
      "title": "Delivery date on the order page",
      "links": ["https://code.example.com/acme/shop/issues/12"],
      "urls": ["https://tracker.example.com/browse/SHOP-12"],
      "texts": [
        "shop-12-delivery-date",
        "Show the delivery date on the order page",
        "Add a test for the delivery date"
      ],
      "write_path": "shop-12-delivery-date",
      "base_ref": "main",
      "author_name": "Dana Example",
      "created_at": "2026-12-08T08:30:00Z",
      "body": "Closes #12.\n\nThe ticket: https://tracker.example.com/browse/SHOP-12",
      "body_format": "markdown"
    }
  ]
}
```

### When the adapter sends it

The adapter sends the request when a change request opens, when its title or text is edited,
when it gets commits, when its base changes, and on the periodic check. The newest `time` for a `ref` of a
collection replaces what Qory Apiary holds for that `ref`:

- A body with a `time` older than the one that Qory Apiary holds for that `ref` changes
  nothing, and a body with the same `time` replaces it. So a late request never moves a
  change request backwards.
- The adapter takes `time` from its clock before it reads the change request from the
  system, so that `time` is never later than the read that the body has. An adapter that
  sends a body again reads the change request again, and never gives old data a later `time`.
- An event has 1 to 100 changes, and reports those and nothing else.

### Listing

A listing is a read of the whole collection, sent in parts, as in `POST /v1/source-items`:
`listing` has `id`, `part`, `started_at` and `complete`, and `complete: true` is on the last
part alone. A listing covers the open change requests of the collection only.

- Parts 1 to n of a complete listing have every open change request of the collection. The
  adapter sends `complete: true` only for a listing whose paging cannot skip a change
  request, and never after a read of the system that failed or stopped early.
- A complete listing tells Qory Apiary which open change requests it missed, those it did
  not hold before. It never closes or removes a change request.
- A change request that a complete listing leaves out is not changed. Only the facts
  `change.accepted` and `change.closed` of a [work item event](#work-item-events) end a
  change request.
- A listing of one part with no changes and `complete: true` means that the collection has no
  open change request, and changes nothing.
- 0 changes are allowed on any part of a listing. A partial listing, with a part missing or
  with a last part that has `complete: false`, reports the changes it has, and Qory Apiary
  drops its bookkeeping of it after 24 hours.

### What Qory Apiary answers

On success Qory Apiary answers a signed 204 with no body. The other answers are those of
`POST /v1/source-items`. Qory Apiary decides `403 forbidden`, then `409 connection_ended`,
then `409 connection_suspended`, then `409 collection_not_linked`, in that order, as
`refusal.schema.json` has it.

- `401 unauthorized`, unsigned, for a `time` more than 300 seconds from Qory Apiary's
  clock, and for a request whose signature it has already seen.
- `403 forbidden` for a request that the access key may not make.
- `409 connection_ended` for a collection that ended with its connection. It is final for
  that connection.
- `409 connection_suspended` for a live collection whose connection is suspended. It is not
  final: the adapter sends the request again on its periodic check.
- `409 collection_not_linked` for a collection that no workspace links and none uses as a
  target, and for a `collection_ref` that Qory Apiary holds no collection for. The adapter
  takes it as final for those changes.
- `400 invalid_request` for a body that breaks the schema, and for a `must_understand` that
  lists a pointer that the schema does not define.
- `413 payload_too_large` for a request over 1 MiB.

### Three examples

Each shows one change of a body. The ticket keys are those of the examples in [How
Qory Apiary links a change request to a work
item](#how-qory-apiary-links-a-change-request-to-a-work-item).

- Software: a person opens the pull request above for the ticket `SHOP-12`. The branch name
  is in `texts`, so the key `SHOP-12` matches, and the address of the issue is in `links`.
  The branch name is also the `write_path`, where a run writes to update the pull request,
  and the branch that the pull request targets is the `base_ref`.
- Customer care: an agent answers case `CASE-00042` by hand at the help desk. The adapter of
  the help desk reports the reply, with the case's reference in `texts` and the draft
  reply's id as `write_path`:

  ```json
  {
    "ref": "7731-1",
    "url": "https://help.example.com/cases/7731/replies/1",
    "change_kind": "reply",
    "title": "Reply to the delivery question",
    "links": [],
    "urls": [],
    "texts": ["CASE-00042"],
    "write_path": "draft-7731-1"
  }
  ```

- Performance marketing: a person changes a bid in the advertising console for the brief
  `BR-17`. The adapter of the console reports the change, with its label in `texts` and the
  draft change set's id as `write_path`:

  ```json
  {
    "ref": "204",
    "url": "https://ads.example.com/accounts/acme/changes/204",
    "change_kind": "bid-changes",
    "title": "Raise the spring bid",
    "links": [],
    "urls": [],
    "texts": ["BR-17"],
    "write_path": "set-204"
  }
  ```

## How Qory Apiary links a change request to a work item

A link joins one change request to one work item. It is the same whether the ticket's system
and the change's system are the same or two different systems. Qory Apiary makes a link
from evidence, strongest first, so that every reader matches alike. It checks the evidence
on each `POST /v1/changes-seen`, on each `ticket.change_linked` event, and each time a
ticket is taken in, so for a link to an open work item the order in which the reports
arrive does not change the result. A link to a finished work item that Qory Apiary kept, a
link of a change request that was accepted or closed, and a link that a member added or
removed, are the parts that depend on the history of the reports. It checks the open work
items and the finished work items of every workspace that links the change request's
collection or uses it as a target.

The `url` and the `key` of a ticket are those that its adapter sent for the item in
`POST /v1/source-items`.

1. **Recorded.** An address in the `links` of the change request equals the `url` of a
   ticket, or a `ticket.change_linked` event with state `open` has the work item and the
   change request's `url`.
2. **Address.** An address in the `urls` of the change request equals the `url` of a ticket.
3. **Key.** The `key` of a ticket is in the `title`, or in one of the `texts`, of the change
   request. Qory Apiary applies this step under all of these rules:
   - The ticket's source declares `keys_unique: true` in its `source` role
     (`description.schema.json`). Without it, a `key` is short within its collection, such as
     `#12`, and Qory Apiary never compares it with a text.
   - Exactly one open work item is a candidate: among the open work items of the workspaces
     named above, taken together, exactly one has a ticket with that `key`. With two or more,
     or with none, there is no key match. The `key` of each ticket is folded by simple case
     folding, as the bullet on case below says, before it is compared. The ticket that
     Qory Apiary is matching is one of the candidates: it matches only when no other open
     work item has a ticket with the same folded `key`. Two open work items with the same
     `key` are two different tickets, for example from two trackers that both have a project
     `SHOP`. A change request that names `SHOP-12` cannot say which one it means, so the
     key, which is the weakest evidence, matches none, and a member links it by hand.
   - No letter and no digit is directly before or after the `key` in the text. A letter is
     a character of Unicode category L, and a digit one of category Nd, in the Unicode
     version of the reader. The test is made on the original character beside the `key`, not
     on its folded form. The start and the end of a text have none.
   - Case is ignored: Qory Apiary compares the `key` and the text after Unicode simple
     case folding. That means the common and simple mappings of Unicode's `CaseFolding.txt`
     (statuses C and S). It uses no full folding, so `ß` does not fold to `ss`, and no
     Turkic mapping, so `İ` does not match `i` and `I` does not match `ı`. Keys and texts are
     compared as written, with no normalisation of composed and decomposed forms.
   - The title and each text are searched apart: a `key` never spans two of them.
   - So `SHOP-12` is in `shop-12-delivery-date` and in `Fixes SHOP-12.`, `SHOP-123` never
     matches the key `SHOP-12`, and a key that is not a whole word, such as `SHOP-12` in
     `XSHOP-12`, never matches.

Steps 1 and 2 match open work items and finished work items. Step 3 matches open work items
only.

A link already made to a work item stays when the work item finishes. So does a link of a
change request that was accepted or closed. Qory Apiary never removes either when it
recomputes the links. The rule that step 3 matches open work items only limits new key
matches.

Two addresses are equal when they are equal character for character. Qory Apiary changes
neither one first, so a difference of case, of a trailing slash, of a query or of a
fragment makes them different. An adapter writes an address as the system shows it for the
page.

A work item can have links to more than one change request, and a change request to more
than one work item. A link is removed and added as the reports change:

- A link to an open work item stays while a report gives evidence for it. When the newest
  reports no longer give any evidence, Qory Apiary removes the link. The newest `POST
  /v1/changes-seen` for a `ref` replaces the earlier ones, and a `ticket.change_linked`
  event with state `cleared` ends the evidence of its event. A link to a finished work item,
  or of a change request that was accepted or closed, is kept whatever the newest reports
  say.
- A `ticket.change_linked` event with state `open` is kept as evidence until the event with
  state `cleared` ends it, also when Qory Apiary holds no change request with its `url`
  yet: the link joins when the change request arrives.
- A link that a member of the workspace added stays, and one that a member removed stays
  removed, whatever the evidence says.

A link is display only: it starts no run.

The file `fixtures/key-match/key-match-cases.json` lists cases of this step that a reader can
test against. Each case says whether the key step links the change request.

## Work item events

An adapter reports that something changed, or ended, at a system it works with, with
the signed `POST /v1/work-item-events` (`work-item-events.schema.json`). Examples are a
change request that no longer fits its base, a customer who replied to a case, a place that
fails, a person who commented on a change request, a change request that was taken in, and a
change request that a ticket's system links to a ticket. Qory Apiary answers with a signed
204 and no body.

| Member | |
|---|---|
| `version` | `1` |
| `time` | when the adapter built the body, RFC 3339 in UTC with whole seconds, as in every request |
| `kind` | the kind of the event, such as `change.out_of_date`: 1 to 64 characters, in groups joined by single dots, each group of lower-case letters, digits and underscores, starting with a letter |
| `key` | the state that the event is about, 1 to 256 characters, such as the version of a change request and the version of its base; the kind decides what it is about |
| `state` | `open` when the adapter reports the state of `key`, `cleared` when that state ended |
| `summary` | one line that a person reads, 1 to 300 characters of plain text, for every kind and both states |
| `change_request_id` with `target` | the subject is a change request that a run opened, as [Subjects](#subjects) describes |
| `change_ref` | the subject is a change request, named by where it is: `collection` and `ref`, as [Subjects](#subjects) describes |
| `work_item_id` | the subject is a work item |
| `collection_ref` | the subject is a place |
| `comment` | the comment of a `change.review_commented` event, and no other event has it |
| `url` | the https address of the change request of a `ticket.change_linked` event, and no other event has it. `key` is the SHA-256 of its UTF-8 bytes. |
| `failed_checks` | the checks that failed, of a `change.checks_failed` event with `state` `open`, and no other event has it; may be absent |
| `checks` | every check of the version of the change request, of a `change.checks_passed` event with `state` `open`, and no other event has it |
| `must_understand` | as [Members a reader does not define](#members-a-reader-does-not-define) describes; may be absent |

The `summary` has the character rule of a prose line: no control character, no U+2028 or
U+2029, and no format character other than U+200C and U+200D, and at least one character
that is not a space, U+200C or U+200D. Qory Apiary shows it as plain text.

An example, for a change request that is behind its base:

```json
{
  "version": 1,
  "time": "2026-12-01T09:30:00Z",
  "kind": "change.out_of_date",
  "key": "3e2d1c0b9a8f/9a8b7c6d5e4f",
  "state": "open",
  "summary": "The change request is behind its base by 3 changes.",
  "change_request_id": "av_7k2m9q4v1x8z3c5d",
  "target": {
    "collection": "R_1001",
    "address": {"system": "code.example.com", "path": "acme/shop"}
  }
}
```

### Subjects

An event has exactly one subject. The schema refuses an event with none and an event
with two.

- `change_request_id` with `target`: an event about a change request. The adapter sends the
  `change_request_id` of the newest version that it applied there, and the `target` of that
  `change_request` entry (`changes.schema.json`). Qory Apiary maps any version of the
  change request to its work item. The subject is the change request, not one version of it.
  An entry with no `previous` starts a new change request. Its version ids, and those of the
  entries that follow it for the same `target.collection`, up to the next entry with no
  `previous`, name that change request. An adapter sends each change request's events with
  the newest version id that it applied to that change request.
  `change_request_id` and `target` go together.
- `change_ref`: an event about a change request. It is an object of `collection` and `ref`.
  `collection` is the ref of one of the adapter's collections, as
  `source-collections.schema.json` listed it, as `target.collection` is. `ref` is the
  adapter's reference for the change at that collection, such as `#34` for a pull request,
  the number as the system shows it, with the rule of `$defs.change_address.ref` in
  `definitions.schema.json`: 1 to 200 characters. `change_ref` names a change request by
  where it is, not by id: Qory Apiary looks among the change requests it holds, from the
  replies it received and from [`POST /v1/changes-seen`](#changes-seen), for the one whose
  collection is `collection` and whose `ref` is `ref`: the `ref` of its address in a
  reply, or its `ref` in changes seen. A change request that it holds from changes seen
  and has not linked to a work item is held: Qory Apiary records the event on it, so that
  the event counts if a link comes later. When it holds none, because it never saw that
  change request, the answer is a signed 204 and nothing changes. The same `collection`
  and `ref` are the same subject. `change_request_id` with `target` is still the way to
  name a change request by its version id, and an adapter may use either form.
- `work_item_id`: an event about a work item, such as a customer's reply, or a link that the
  ticket's system records. It is the id of a work item in a `work_item` entry of the change
  feed. It is one subject, never beside another subject.
- `collection_ref`: an event about a place, such as a base that fails. It is the
  `ref` of one of the adapter's collections, as `source-collections.schema.json` listed
  it.

### Kinds and keys

The adapter lists each kind that it sends in `event_kinds` of its `source` role: 1 to 32
items, each an object of `kind` and `label`, and each kind in one item only. Qory Apiary
refuses an event whose kind no item has, `400 invalid_request`. It compares kinds as
strings and reads no meaning into the dots.

```json
"event_kinds": [
  {"kind": "change.conflicted", "label": "When the change request has conflicts"},
  {"kind": "case.replied", "label": "When a customer replies"}
]
```

The `label` is the whole line that Qory Apiary shows for the kind. It is the adapter's
words in plain text, never Markdown or HTML, and Qory Apiary shows it as it is and adds no
word around it. It is 1 to 100 characters on one line, with the character rule of a prose
line: no control character, no U+2028 or U+2029, and no format character other than U+200C
and U+200D. It has at least one character that is not a space, U+200C or U+200D. A label
need not refer to the system by its name. An item has no other member that the contract
defines; a reader ignores one unless `must_understand` lists it, as it ignores an
undefined member elsewhere in the description.

A schema cannot count that each kind is in one item only. A reader refuses a description
that has a kind in two items, as `contracts.CheckDescription` does, and the message starts
with the fix: `Remove event_kinds[1] of the source role: its kind "case.replied" is also
that of event_kinds[0], and each kind is in one item only.`

The kinds this contract uses are the ten `change.*` kinds and `ticket.change_linked` in
[Kinds of work item event](#kinds-of-work-item-event), and the contract uses no other.
An adapter may list others in `event_kinds`, and the endpoint serves them the same way:
`event_kinds` in `fixtures/example-source-events.json` has an item for `case.replied`, and
`fixtures/adapter/work-item-events/case-replied.json` is an event of that kind for a
work item, the reply of a customer to a case. An event of such a kind has any one of the
four subjects. An event of a kind that this contract uses has the subject in the table
of that section, and the schema refuses another.
Qory Apiary keeps one record for each subject, kind and key. For a `change_request_id`
with `target`, it keeps the record by the change request, kind and key. For a `change_ref`,
it keeps the record by the change request that Qory Apiary holds for that `collection` and
`ref`, kind and key. A `cleared` event has the key of the `open` event that it ends, and
it ends that event whichever version's id each has: the adapter sends the id of the newest
version that it applied, in both. The adapter writes the same key for the same state.

For one subject, kind and key, the adapter sends the next event only after the earlier
one is answered or dropped, and it never sends an event again once a newer event for that
key exists. Two events of one subject, kind and key have `time` values at least one second
apart. Events of different keys of one subject and kind have no order between them, except
for the three kinds on checks when a change request has a new version, as
[Kinds of work item event](#kinds-of-work-item-event) describes.

### Answers

Qory Apiary reads the body against the schema first: a body that breaks the schema is
refused `400 invalid_request` before any other check. Then it decides in this order, which
is the order of `refusal.schema.json`:

1. `403 forbidden` for a request that the access key has no permission for.
2. For a `collection_ref`, the 409 refusals. A request with `collection_ref` has no
   `connection_id`, so `connection_unknown` does not apply to it. Qory Apiary resolves the
   `collection_ref` as it does for `POST /v1/source-items`, and decides
   `connection_ended`, then `connection_suspended`, then `collection_not_linked`. These
   are the answers for a `collection_ref` whose link is gone. A request with
   `change_request_id`, `change_ref` or `work_item_id` has no `connection_id` and no
   `collection_ref`, so none of these four codes applies to it, whatever collection its
   `target` or its `change_ref` names.
3. `400 invalid_request` for a kind that no item of `event_kinds` of the adapter's
   description has.

On success Qory Apiary returns a signed 204. It also returns a signed 204, and changes
nothing, so that a repeated or late event is never an error, for:

- a `change_request_id` and `target.collection` that are not those of a stored version of
  a change request;
- a `work_item_id` of a work item that nobody took in, or that Qory Apiary does not hold;
- a `collection_ref` of a linked collection that holds no open item;
- a `cleared` event with no `open` event of that subject, kind and key;
- an event with the state of the stored event of that subject, kind and key, which
  includes an event with the same `time`: it is a repeat. Two exceptions, which start no
  run: an `open` `change.checks_failed` whose `time` is later than that of the stored `open`
  event of the same subject and key replaces its `summary` and `failed_checks`, and such an
  `open` `change.checks_passed` replaces its `summary` and `checks`;
- an event whose `time` is older than that of the stored event of that subject, kind
  and key;
- an event with a `change_ref` that Qory Apiary holds no change request for, from a reply
  or from changes seen;
- an event with a `change_ref` whose `collection` no workspace links or uses as a target.

The last two come after the `403 forbidden` check and after the check of the kind, as
the others do, and none of them is a 409: a `change_ref` is never resolved as a
`collection_ref` is.

The adapter acts on each answer as follows. On the signed 204, it does not send the event
again. On `403 forbidden` or `400 invalid_request`, it stops sending the event and logs the
kind and the key. On a signed 409, it acts as `definitions.schema.json` describes for
that refusal. On a transient failure, no answer, a 5xx or an unsigned answer, it sends the
event again, built anew with a later `time`, with backoff, and on a signed 429 it waits
the seconds of `Retry-After` first. It stops once its retries end and logs the kind and
the key. It never sends an event again once a newer event for the same subject, kind and
key exists. The adapter logs no summary, no comment text, no check's log and no access key.

### Kinds of work item event

| `kind` | Subject | `open` means | `cleared` means | Starts a run automatically |
|---|---|---|---|---|
| `change.conflicted` | `change_request_id` with `target`, or `change_ref` | the change request conflicts with its base | the change request no longer conflicts | may |
| `change.out_of_date` | `change_request_id` with `target`, or `change_ref` | the change request is behind its base | the change request is up to date with its base | may |
| `change.checks_failed` | `change_request_id` with `target`, or `change_ref` | checks on the change request failed | the checks pass, or another version of the change request replaced the one that failed | may |
| `change.base_failed` | `collection_ref` | the checks of the base fail | the checks of the base pass | never |
| `change.review_commented` | `change_request_id` with `target`, or `change_ref` | a person commented on the change request, whether or not a run opened it | never sent | never |
| `change.accepted` | `change_request_id` with `target`, or `change_ref` | the place took the change in: merged, sent or applied | never sent | never |
| `change.closed` | `change_request_id` with `target`, or `change_ref` | the change request was closed without being taken in | the change request was opened again | never |
| `change.handed_over` | `change_request_id` with `target`, or `change_ref` | the change request is ready for people to review | the change request went back to being worked on | never |
| `change.checks_running` | `change_request_id` with `target`, or `change_ref` | checks run on the change request | the checks ended, or another version of the change request replaced it | never |
| `change.checks_passed` | `change_request_id` with `target`, or `change_ref` | the change request has checks, every check of this version ended, and none failed | a check of this version runs again or failed, or another version of the change request replaced it | never |
| `ticket.change_linked` | `work_item_id` | the ticket's system records a link between the work item and a change request | the ticket's system no longer records the link | never |

The `Starts a run automatically` column is a rule of the contract. An event of a kind marked
`never` never starts a run automatically. For a kind marked `may`, the contract does not
forbid it, and the workspace's list of what starts a run decides. A
`change.review_commented` event starts a run only when a member of the workspace asks for
it, never automatically.

The adapter chooses each `key`, and the kind decides what the key is about:

- For `change.conflicted` and `change.out_of_date`, the version of the change request and,
  where the kind needs it, the version of its base.
- For `change.base_failed`, the version of the base.
- For `change.accepted`, the version at which the place took the change in, such as the
  merge commit.
- For `change.closed` and `change.handed_over`, the version of the change request at that
  moment.
- For `change.checks_failed`, `change.checks_running` and `change.checks_passed`, the version
  of the change request that the checks ran on, exactly as a run reports it.
- For `ticket.change_linked`, the SHA-256 of the UTF-8 bytes of the `url` of the event
  exactly as sent, in lower-case hexadecimal, 64 characters.

The schema takes any `key` of 1 to 256 characters.

Four of the `change.*` kinds have a rule beyond the table:

- `change.accepted` has `state` `open` alone. The schema refuses `cleared` for this kind.
- `change.handed_over` is sent only by an adapter whose system has that state. It never
  changes the `handed_over` fact of the `change_request` entry, and it never makes
  Qory Apiary write an entry again.
- `change.checks_running` changes nothing about `change.checks_failed`: an adapter may send
  both. It sends `change.checks_failed` `open` when checks fail, and
  `change.checks_running` `cleared` when they ended.
- `change.checks_passed` changes nothing about `change.checks_failed` and
  `change.checks_running`: an adapter sends each. With no check on the change request, the
  adapter sends nothing.

When a change request has a new version, the adapter first sends `cleared` for each open
event of the older version, for all three kinds on checks: `change.checks_failed`,
`change.checks_running` and `change.checks_passed`. It sends an `open` of the new version
once those are answered or dropped.

A `ticket.change_linked` event is sent by the adapter of the system that has the ticket. The
change request can be in any system, the ticket's or another one:

- `open` means that the ticket's system records a link between the work item and a change
  request, such as one that a person added in a tracker's panel of linked change requests.
  `cleared` means that the system no longer records it.
- `work_item_id` is the work item, and it is the only subject. `url` is the https address of
  the change request, with the limit and the rule of `$defs.url`. The schema refuses `url`
  for any other kind, and a `ticket.change_linked` event without it.
- `key` is the SHA-256 of the UTF-8 bytes of `url` exactly as sent, in lower-case
  hexadecimal: 64 characters, `^[0-9a-f]{64}$`. The adapter computes it, so that no address
  is too long for a `key`. No schema can check that `key` is the hash of `url`.
  Qory Apiary compares a link by `url`, and uses `key` only for the record of one subject,
  kind and key, as [Kinds and keys](#kinds-and-keys) describes: the newest event replaces
  the older. So an `open` event and the `cleared` event that ends it have the same `url`
  and the same `key`.
- The adapter has the `work_item_id` from a `work_item` entry of the change feed. A link that
  its system recorded before that entry is sent when the entry arrives.
- The event starts no run. Qory Apiary links the work item to the change request by the
  rules in [How Qory Apiary links a change request to a work
  item](#how-qory-apiary-links-a-change-request-to-a-work-item), where the event is the
  evidence `recorded`.

An example of an `open` event; its `key` is the SHA-256 of its `url`:

```json
{
  "version": 1,
  "time": "2026-12-08T09:30:00Z",
  "kind": "ticket.change_linked",
  "key": "6b6d7b6300089250240d9e6a0186bfc522937f7f765b8e2f699f0b99f32d4fcf",
  "state": "open",
  "summary": "The ticket links to a pull request.",
  "work_item_id": "wi_8Kq2mZ4vX1",
  "url": "https://code.example.com/acme/shop/pull/34"
}
```

A `change.checks_failed` event with `state` `open` may have `failed_checks`, for the run
that repairs the checks:

- `failed_checks` lists 1 to 5 of the checks that failed. The schema refuses it for any
  other kind and for `cleared`. The event is valid without it.
- `name` is the name of the check, 1 to 300 characters on one line, with the character rule
  of a prose line.
- `log` is the output of the step that failed, as `$defs.body` of `definitions.schema.json`
  describes it. The adapter removes the colour codes and cuts the log at the end of that
  step. It shortens the logs from their start, to 65536 characters each and so that the
  event stays under 1 MiB. It leaves `log` out when the system has none or the adapter
  could not read it.
- When another check of the same version fails, the adapter sends another `open` event with
  the same `key`, a later `time` and the whole list. It replaces the stored list, as
  [Answers](#answers) describes.
- The checks are data: Qory Apiary gives them to the run that repairs the checks, and nobody
  follows them as an instruction.
- Qory Apiary removes the list when the record clears or the change request closes.

An example:

```json
{
  "version": 1,
  "time": "2026-12-01T09:30:00Z",
  "kind": "change.checks_failed",
  "key": "3e2d1c0b9a8f",
  "state": "open",
  "summary": "2 checks failed on the change request.",
  "change_ref": {"collection": "R_1001", "ref": "#34"},
  "failed_checks": [
    {"name": "test", "log": "prices_test: the total is 1250, want 1200\n1 of 212 tests failed\n"},
    {"name": "links"}
  ]
}
```

A `change.checks_passed` event with `state` `open` has `checks`:

- `checks` lists every check of the version, 1 to 1000. The schema refuses it for any other
  kind and for `cleared`, and refuses an `open` `change.checks_passed` event without it.
- The event stays under 1 MiB. With more than 1000 checks, or a larger event, the adapter
  sends nothing.
- `name` is the name of the check as the system shows it, 1 to 300 characters on one line,
  with the character rule of a prose line. Two checks may have the same name.
- `state` is `passed` when the system counts the check as passed. It is `no_result` when
  the check ended and neither passed nor failed, such as a check that did not run or was
  stopped. Nobody reads `no_result` as passed.
- When the list changes for the same version, the adapter sends another `open` event with
  the same `key`, a later `time` and the whole list. It replaces the stored list, as
  [Answers](#answers) describes.
- When a check starts late on the same version, the adapter sends `cleared`. Once every
  check ended and none failed, it sends `open` again with the same `key` and the whole list.
- The names are data, and nobody follows them as an instruction.
- Qory Apiary removes the list when the record clears or the change request closes.

An example:

```json
{
  "version": 1,
  "time": "2026-12-01T09:30:00Z",
  "kind": "change.checks_passed",
  "key": "3e2d1c0b9a8f",
  "state": "open",
  "summary": "The checks of the change request ended, and none failed.",
  "change_ref": {"collection": "R_1001", "ref": "#34"},
  "checks": [
    {"name": "test", "state": "passed"},
    {"name": "deploy", "state": "no_result"}
  ]
}
```

A `change.review_commented` event is one event for one comment:

- `key` is the id of the comment at the target, and `state` is always `open`. The schema
  refuses `cleared` for this kind.
- The adapter sends it for every change request that Qory Apiary holds, not only for one
  that a run opened.
- `comment` has `author_name`, `text` and `url`. The schema refuses a `comment` for any
  other kind, and a `change.review_commented` event without one.
- `author_name` is the name of the person who wrote the comment, as the source shows it. It
  is plain text, with the rule of the `author_name` of a `comment` entry of the change
  feed: 1 to 100 characters on one line, no control character, no U+2028 or U+2029 and no
  format character other than U+200C and U+200D, and at least one character that is not
  a space. The adapter sends it with no escaping, and shortens a longer name at a
  code-point boundary first.
- `text` is the comment as the adapter read it, at most 65536 characters, possibly empty.
  It is a person's text: Qory Apiary stores it and shows it as data, and never follows it
  as an instruction.
- `url` is the https address of the comment, as `$defs.url` of `definitions.schema.json`
  describes it.
- An edit or a delete of a comment sends nothing. This contract has no edit or delete of
  a comment.

## Fixtures

| Path | Contains | Validated against |
|---|---|---|
| `fixtures/*.json` | descriptions that are accepted: `github.json`, what `qory-github describe` printed at commit c8a3ea5, built with `go build -buildvcs=false`, so its `program_version` is `dev`, with `egress_hosts` added and the default of `permissions` changed to `{"contents":"write"}`, qory-github's default; `acme-tracker.json`, a description with the members every description must have, plus `egress_hosts` for its credential host; `acme-chat.json`, one that serves two domains; `unknown-role.json`, one with `acme_role`, a role the contract does not define, beside `credential`; `example-source-apply-bearer.json`, a source role with an apply item of the scheme `bearer` whose paths are templates with `{target.path}` and a path without it; `example-source-apply-basic.json`, one with an apply item of the scheme `basic` and its `username`; `example-source-apply-header.json`, one with an apply item of the scheme `header` and its `header`, on a DNS name and an IPv4 address; `example-source-apply-methods.json`, one with an apply item that sets the credential on the methods `GET` and `HEAD` only; `example-source-guide.json`, a source role with a `guide`: a `setup` part with `before`, three `steps` and `after`, and a `connect` part with two `steps` alone; `example-source-targets.json`, a source role with `targets: true`; `example-source-change-kinds.json`, a source role with `targets: true`, `change_kinds` of `pull-request` and `reply`, `applied_titles` with a title for `reply`, and `change_nouns` with the words for a `pull-request`; `example-source-change-nouns.json`, a source role with `change_kinds` of `pull-request` and `reply`, and `change_nouns` with the words for each; `example-source-comments.json`, a source role with `comments: true`; `example-source-events.json`, a source role with `event_kinds` of the eleven kinds that this contract uses and `case.replied`, each item with a `label`; `example-source-keys-unique.json` and `example-source-keys-not-unique.json`, a source role with `keys_unique` true and with `keys_unique` false; `example-links.json`, a description with a `links` entry for each of two systems, each template with the host of its system; `example-application-adapter.json`, an `application_adapter` role with every member, whose `secrets` and `connection_secrets` share a name | `description.schema.json` |
| `fixtures/adapter/<name>/` | the requests and answers of the adapter, named by their schema; among them, as example data of kinds that this contract does not define, `changes/change-request-pull-request.json` and `changes/change-request-pull-request-another-host.json`, an entry of the kind `pull-request` that opens a draft on one host and one that updates a draft on another, `changes/change-request-pull-request-two-versions.json`, a first version with no `previous` and a second whose `previous` has the title and the address of the first, `changes/change-request-pull-request-earlier-commits.json`, a part with 100 listed commits and `earlier_commits` 40, `changes/change-request-pull-request-one-commit.json`, a part with one commit, one step and `head` equal to that commit, `changes/change-request-reply.json` and `changes/change-request-bid-changes.json`, an entry of the kinds `reply` and `bid-changes`, the second with a number that has a fraction, `changes/change-request-handed-over.json`, an entry with `handed_over` true, `changes/change-request-handed-over-written-again.json`, an entry with `handed_over` false and the entry of the same version written again with `true`, whose `previous` has the title and the address of the first, `changes/change-request-must-understand-handed-over.json`, an entry whose `must_understand` lists `/handed_over`, `changes/change-request-verification-written-again.json`, an entry with no `verification` and the entry of the same version written again with one, `changes/change-request-must-understand-verification.json`, an entry of the kind `bid-changes` with a `verification`, whose `must_understand` lists `/verification/criteria`, `changes-submitted/pull-request-handed-over-updated.json` and `changes-submitted/pull-request-handed-over-kept.json`, the replies to the entry written again, `changes-submitted/pull-request-created.json` and the other replies there, one for each kind, `changes-submitted/bid-changes.json` with an `applied` of an amount and a line, `changes-failed/change-request-*.json`, one for each reason of a change request and one for an entry whose kind the adapter did not list, and `work-item-events/*.json`, an event of each kind that this contract uses, with each of the four subjects and a `cleared` event, `change-accepted.json`, `change-closed.json`, `change-handed-over.json`, `change-checks-running.json` and `change-checks-passed.json`, the last four with their `cleared` events in `change-closed-cleared.json`, `change-handed-over-cleared.json`, `change-checks-running-cleared.json` and `change-checks-passed-cleared.json`, `change-checks-running-change-request-id.json` and its `cleared` event, `change-conflicted-change-ref.json` and `change-review-commented-change-ref.json`, events of kinds that take either change request subject, with a `change_ref`, `change-checks-failed-with-failed-checks.json`, an event with two `failed_checks`, one of them with no `log`, `change-conflicted-cleared-newer-version.json`, a `cleared` event of `change.conflicted` with the key of `change-conflicted.json` and the `change_request_id` of a newer version of the same change request, which ends the `open` event of that key, and `case-replied.json`, an event of the kind `case.replied` for a work item, and `ticket-change-linked.json` and `ticket-change-linked-cleared.json`, the events of the kind `ticket.change_linked` that open and clear a link, and `changes-seen/*.json`, the bodies of `POST /v1/changes-seen`: `code-host-event.json`, one pull request, `code-host-event-three-changes.json`, `code-host-event-limits.json`, a change with 32 links, 32 addresses and 64 texts of 300 characters, `code-host-listing-1-part-1.json` and `code-host-listing-1-part-2.json`, the two parts of one listing, `code-host-listing-empty.json`, a complete listing with no change, and `help-desk-event.json` and `ad-console-event.json`, one reply and one advertising change | `<name>.schema.json` |
| `fixtures/invalid/` | descriptions the schema refuses, named `description-<reason>`; among them `description-source-apply-host-wildcard.json`, an apply host with `*.` in front; `description-source-apply-header-without-header.json`, the scheme `header` without `header`; `description-source-apply-username-with-bearer.json`, a `username` with the scheme `bearer`; `description-source-apply-methods-empty.json`, `description-source-apply-methods-duplicate.json`, `description-source-apply-methods-lower-case.json`, `description-source-apply-methods-unknown.json` and `description-source-apply-methods-string.json`, `methods` with no method, with a method twice, with `get`, with `FETCH` and as the string `"GET"`; `description-source-apply-path-two-placeholders.json`, a path template with `{target.path}` twice; `description-source-apply-path-star-before-placeholder.json`, a path template with `*` before `{target.path}`, outside Forager's path grammar; `description-source-apply-path-star-after-placeholder.json`, a path template with `*` right after `{target.path}`, in the same segment; `description-source-guide-steps-11.json` and `description-source-guide-steps-empty.json`, a guide part with 11 steps and with none; `description-source-guide-no-steps.json`, a guide part without `steps`; `description-source-guide-line-feed.json`, a guide line with a line feed; `description-source-guide-301-characters.json`, a guide line of 301 characters; `description-source-guide-undefined-member.json`, a guide part with a member the schema does not define; `description-source-comments-false.json`, `comments: false`; `description-source-change-kinds-empty.json`, `change_kinds` with no kind; `description-source-change-kinds-string.json`, `change_kinds` as the string `"pull-request"`; `description-source-change-kinds-without-targets.json`, `change_kinds` with no `targets`; `description-source-change-kinds-duplicate.json`, `description-source-change-kinds-upper-case.json`, `description-source-change-kinds-65-characters.json` and `description-source-change-kinds-17-kinds.json`, a list with a kind twice, with a kind in upper case, with a kind of 65 characters and with 17 kinds; `description-source-applied-titles-61-characters.json`, `description-source-applied-titles-title-empty.json`, `description-source-applied-titles-title-spaces.json` and `description-source-applied-titles-title-line-feed.json`, a title of 61 characters, an empty title, a title of spaces and a title with a line feed; `description-source-applied-titles-empty.json` and `description-source-applied-titles-17-kinds.json`, `applied_titles` with no title and with 17 titles; `description-source-applied-titles-kind-upper-case.json` and `description-source-applied-titles-kind-65-characters.json`, a title for a kind in upper case and for a kind of 65 characters; and `description-source-applied-titles-without-change-kinds.json`, `applied_titles` with no `change_kinds`; `description-source-change-nouns-upper-case.json`, `description-source-change-nouns-double-space.json`, `description-source-change-nouns-leading-hyphen.json`, `description-source-change-nouns-33-characters.json` and `description-source-change-nouns-empty.json`, a noun with a capital letter, with two spaces in a row, with a hyphen first, of 33 characters and empty; `description-source-change-nouns-no-other.json`, a noun without `other`; `description-source-change-nouns-work-item.json` and `description-source-change-nouns-work-items-hyphen.json`, the word `work item` and the word `work-items`; `description-source-change-nouns-kind-upper-case.json` and `description-source-change-nouns-kind-65-characters.json`, a key in upper case and a key of 65 characters; `description-source-change-nouns-17-kinds.json` and `description-source-change-nouns-no-members.json`, `change_nouns` with 17 members and with none; and `description-source-change-nouns-without-change-kinds.json`, `change_nouns` with no `change_kinds`; `description-source-event-kinds-empty.json`, `description-source-event-kinds-string.json`, `description-source-event-kinds-item-string.json` and `description-source-event-kinds-33-items.json`, `event_kinds` with no item, as the string `"case.replied"`, with an item that is the string `"case.replied"` and with 33 items; `description-source-event-kinds-upper-case.json`, `description-source-event-kinds-trailing-dot.json` and `description-source-event-kinds-65-characters.json`, an item with a kind in upper case, with a kind that ends in a dot and with a kind of 65 characters; `description-source-event-kinds-without-kind.json` and `description-source-event-kinds-without-label.json`, an item with no `kind` and with no `label`; and `description-source-event-kinds-label-empty.json`, `description-source-event-kinds-label-spaces.json`, `description-source-event-kinds-label-line-break.json`, `description-source-event-kinds-label-bidirectional-control.json`, `description-source-event-kinds-label-101-characters.json` and `description-source-event-kinds-label-number.json`, a label that is empty, of spaces, with a line break, with U+202E, of 101 characters and a number; and `description-source-items-false-with-comments.json`, `comments` beside `items: false`; `description-source-keys-unique-string.json`, `keys_unique` as the string `"true"`; and the `description-links-*.json` fixtures, each with a `links` that breaks one rule: an `http://` template, an unknown placeholder, a placeholder inside a placeholder, `{path}`, `{system}` or `{collection_path}` as the host, a template with a port, a `?`, a `#` or no path, with an upper-case host or with user information, a template of 2049 characters or with a line feed, no entries, 17 entries, an entry without `system` or without `template`, and a `system` in upper case; and the `description-application-adapter-*.json` fixtures, a role without `disconnect`, and a `connection_secrets` with no name, with 17 names, with a name twice and with a name in upper case | `description.schema.json`, expecting a failure |
| `fixtures/key-match/key-match-cases.json` | cases of the key step in How Qory Apiary links a change request to a work item: a ticket with its key, its state and the other tickets with the same key, a change request with a title and texts, and whether the step links them. It is data for the tests of readers, and no program sends it | `key-match-cases.schema.json` |

Every fixture is synthetic. No host name of anyone's infrastructure and no real secret.

## Sources

- [JSON Schema 2020-12](https://json-schema.org/draft/2020-12/json-schema-validation),
  §9.4 for `writeOnly`.
- Forager's contract, [§Credentials](https://github.com/qoryai/forager/tree/v0.7.0/contracts/forager/v1#credentials),
  for the adapter definition a credential role expands to.
