# The console's pages

The rules the pages of the console follow, for a contributor who adds a page or changes
one. The words on them are in [lingo.md](lingo.md); where the code lives is in
[architecture.md](architecture.md).

## The shell

Every page behind sign-in renders inside `ApiaryWeb.Layouts.app/1`, which takes the
page's active navigation item (`nav`), the counts the sidebar shows (`counts`), the width
of its column (`width`), on a page of a level's settings the level's sections and the
page's section (`sections`, `section`), on a list narrowed to one target that target
(`narrowed`) and, in `crumb` slots, the page's segments of the breadcrumb. The shell shows
one scope's sidebar at a time, the one the page belongs to, or, on a person's
page and an Instance page, the one the person came from (Two levels, below). It fills
`QoryUI.Frame.shell/1`, the frame of the shared look, with the entries of that scope: the bar
(`top_bar/1`), the sidebar (`side_menu/1`), the second column and the page.

- **A page belongs to one scope**: a workspace, an organisation, the person or the
  Instance. The navigation is data, `ApiaryWeb.Nav.Entry` values, and the entry a page
  passes as `nav` names its scope (`place`) and so the sidebar it shows. A new item of the
  core goes in `nav_entries/1` of `ApiaryWeb.Layouts`, an edition's in its
  `ApiaryWeb.Edition.nav_entries/1`, and never in a page. A page that no entry names
  passes its scope as `place` instead: its sidebar is that scope's, with no entry current.
  An Instance page passes `:instance`, and keeps the sidebar the person came from.
- **The top bar** (`QoryUI.Frame.top_bar/1`) is one `<header aria-label="Top bar">`, 48 px, across the window and
  above the sidebar, first in the tab order after Skip to content. From the left: the
  **breadcrumb** (`<nav id="breadcrumb">`: the organisation first, its tile and its name,
  then the workspace, each a link to its home, and the page's segments, a target or a
  record, the last one the page with `aria-current="page"`. A page of a workspace or an
  organisation starts them with its section's name as the sidebar words it: a link to the
  section's page on a page under it (`Acme / Main / Runs / Run 14`, also where that
  run is not found, and `Acme / Main / Runs` where the address is no run's number), the page
  itself on the section's page (`Acme / Main / Runs`, `Acme / Main / Overview`,
  `Acme / Main / Policy`, `Acme / Overview`, `Acme / Audit log`). A thing with tabs (a
  target, a machine, a run) is the page itself on its first tab and a link
  to it on the others; on a page of a level's settings the frame writes the level (`#breadcrumb-settings`, "Workspace settings" or
  "Organisation settings", a link to its General) and the section (`#breadcrumb-section`,
  the page itself, or a link where segments follow it), so the page adds only what follows
  the section; on a person's page Your
  settings, its section and the page's segments, such as an edition's `Your settings /
  Organisations / New organisation`, and on an Instance page Instance settings and its
  section the same way, the section a link where segments follow it), then **Search or jump to**,
  **New** and the **account menu**. The bar has no mark: Qory Apiary is the sidebar's
  foot. A page's title stays its `<h1>`; the breadcrumb is navigation. A page without a
  person has no sidebar, and the Qory Apiary menu opens downward from the bar's left.
- **The organisation menu and the workspace menu** (`QoryUI.Frame.switcher/1`). The chevron beside the organisation
  opens the organisation menu, and the one beside the workspace the workspace menu, each a
  separate dropdown under its segment (a disclosure: the chevron's `aria-expanded` and
  `aria-controls`, the panel a named `role="group"`; the `Switcher` hook). A menu shows only
  when there is another place to go or an entry: the organisation menu with more than one
  place, or an edition's entry after the places (`ApiaryWeb.Edition.switcher_entries/1`);
  the workspace menu with another workspace of the organisation, or an edition's entry for
  it (`ApiaryWeb.Edition.workspace_switcher_entries/1`). So an instance with one
  organisation and one workspace shows neither, and the segments are links and nothing
  more.
  The organisation menu has a search, then two panels that each scroll separately: on the
  left, under Your organisations, the organisations the person reaches, by name; on the
  right, under a heading that names it, the workspaces of the organisation pointed at, by
  name. After an operator's workspaces come the workspaces it operates in other
  organisations, as "workspace · organisation", by organisation and then by name
  (`ApiaryWeb.Edition.switcher_place/1`), for a person who reaches them through the
  operator alone. A person who reaches such a workspace through its organisation finds it
  under the organisation only, and an organisation is listed only for its members. The menu
  opens on the page's organisation where that organisation lists the page's workspace, else
  on the organisation that lists it, else on the page's organisation, and marks that
  organisation and the page's workspace current. That organisation is pointed at and
  scrolled to; then the one with focus, or the one under the mouse once it has rested there
  for 100 ms, so a pointer crossing others on its way to the right panel changes nothing.
  Each organisation's `›` shows its workspaces. An organisation's link lands in the
  workspace the person last used there; a workspace's lands in that workspace. At its foot
  are Your organisations and the edition's entries.
  The workspace menu has a search, then this organisation's workspaces by name, and no
  other organisation's; at its foot, the edition's entries for it.
  Every link goes through `/:org/:workspace/switch/:section` or `/:org/-/switch/:section`
  (`ApiaryWeb.SwitchController`), which asks the destination's scope when it is
  followed and lands on the reader's page there, its list page where the page names one
  thing by its id, else the section, else the overview; from an organisation's
  page, on the overview. The search filters as the reader types: the organisation menu by
  an organisation's name and slug, keeping one with a matching workspace with only those
  workspaces, a workspace listed with its organisation matching by that organisation's
  name and slug too; the workspace menu by a workspace's name and slug. ↓ from the search
  goes to the first row, ↑ and ↓ move within a panel, → and ← between an organisation and
  its workspaces, Enter in the search follows the first match, Escape closes and gives
  focus back. On a phone a menu is a sheet under the bar showing one panel at a time: `›`
  shows an organisation's workspaces in place of
  the organisations, under a button back to them, Organisations. A phone's bar names the
  page alone, so there the drawer's head holds, where either has a menu, the organisation
  and, on a workspace's page, the workspace (`#drawer-place`), each a button that opens
  its menu where it has one, else its name: the drawer closes, the menu opens as the sheet
  under the bar, and Escape closes it and gives focus to the bar's Open menu button.
- **Search or jump to** (⌘K, Ctrl+K, and / outside a field) is a `<dialog>` under the
  `Palette` hook, which asks `ApiaryWeb.JumpController` what matches, 150 ms after the
  reader stops typing, at the sidebar's level: `/:org/:workspace/jump` where the sidebar is
  a workspace's, as on a person's page or an Instance page shown with one, else
  `/:org/jump`. It finds the pages of the navigation, the sections of each
  Settings and of the Instance, and Preferences' theme and shortcuts, each
  named by whose it is where two scopes share a name (Workspace overview, Organisation
  settings › People, Instance settings › Configuration; an edition's entry by its `long_label`) and found by its other words too (members, audit, dark), targets,
  runs by id or title, places, what New offers and, for what is typed, the deletions the
  reader may take. Every word of it comes from the server; words Forager reported are written
  as text.
- **New** offers only what the reader may do where the page is
  (`ApiaryWeb.Layouts.new_entries/2`): on a workspace's page New machine, and New pool
  for one who may set a pool's limit too (`node.set_limit`), then, on every page, Invite
  people; before the core's, whatever the edition offers there
  (`ApiaryWeb.Edition.new_entries/2`); each entry asked of the workspace or the
  organisation as its place says. **The account menu** holds who they are, their email
  over "Your personal account" (`#user-menu-account`; an account has no name), then
  Settings (`#user-menu-settings`, the person's settings, `/users/settings`) and Your
  organisations, the theme (Auto, Light, Dark), then Log out; an edition's entries follow
  the core's of their group (`ApiaryWeb.Edition.account_menu_entries/1`), its group
  `:instance` after the theme. Nothing in it is about Qory Apiary itself, and so not the
  Instance level: Instance settings is the Qory Apiary menu's (below).
- **The sidebar** (`QoryUI.Frame.side_menu/1`) holds the scope's pages, in groups, and at
  its foot the way out of them: the connected applications, the scope's settings and the
  Qory Apiary menu. Each group is a named `<nav>`: a workspace's Overview, then Record (Runs, Targets, Machines) and Guard
  (Network access, then Policy, which carries the policy's mode word alone, how many
  targets override the mode in its title; without `security` Network access alone, the record
  of it), then the targets the person pinned (`counts.pins`, the first seven in the
  order pinned, `Apiary.Targets.list_pins/2`; on a target's page its pin is the current
  entry); an organisation's
  Overview and Audit log, then the edition's groups (`ApiaryWeb.Edition.nav_sections/0`);
  the person's Account, Preferences and Organisations under Your settings, the sidebar of
  those pages only where there is no workspace to show (Two levels, below). It is
  never replaced: a page of a scope's settings keeps the scope's sidebar. A group whose
  feature is off, or hidden from the reader, is absent, not greyed.
- **The current entry.** `aria-current="page"` marks only the entry of the exact page; a
  parent of the page carries `aria-current="true"`: the sidebar's Workspace settings or
  Organisation settings while its sections are the second column, whose entry is the exact
  page, and a second column's section on a page under it, one that passes `crumb` segments
  (Invite people). A section's tabs are one page, the section's: the column
  marks it as the page on each.
- **The sidebar's foot** holds a link to each connected application
  (`#nav-application-<id>`, `counts.applications`,
  `Apiary.ConnectedApplications.list_for/2`), by its name with the arrow of a link that
  leaves Qory Apiary, a long name cut with an ellipsis and whole on hover. It opens the
  application in the page's organisation, in the same tab. It shows only where the
  application reads that the person is in that organisation (the ID token's
  `organisations`, by the same query, `Apiary.Organisations.list_active_memberships/1`):
  not in a suspended organisation, not in one the person opened as its operator, and not in
  a person's sidebar, which has no organisation. Then the scope's settings, named after the
  level: **Workspace settings**
  (`#nav-settings`) or **Organisation settings** (`#nav-organisation`), never a
  bare Settings, and so its tooltip while folded; the current entry on every page of them
  (General, or an entry of the section `:settings`, such as People), marked as their
  parent (The current entry, above),
  then, under a rule, **the Qory Apiary menu** (`#brand-menu`): the mark and the product's
  name on the instance (`Apiary.ProductName.button_name/0`: the name an instance admin set
  in Instance settings › General, else the edition's,
  `c:ApiaryWeb.Edition.product_name/0`, Qory Apiary in the core's), a name too long for
  the sidebar cut with an ellipsis and whole on hover, no version, opening upward to what
  is about the product rather than the
  person: first, only for whoever may open a section of the Instance level
  (`ApiaryWeb.Layouts.instance_sections/1`, read with the navigation's counts), **Instance
  settings** (`#brand-menu-instance`), leading to the first, under it a rule; then Docs,
  Changelog with the running version faint at its right (`#brand-version`), a rule and
  Source on GitHub; and at the right of it the fold. Folded, and from the bar on a page
  without a sidebar, it is the same menu. Beside a name an instance admin set that is not
  Qory Apiary (`Apiary.ProductName.powered_by?/0`), the foot says "Powered by Qory Apiary"
  in plain text: a faint line under the menu's row (`#powered-by`), in the sidebar and the
  drawer; folded, and from the bar, the menu's last line instead (`#brand-menu-powered`).
- **Two levels.** The sidebar is the level's, a workspace's or an organisation's, on every
  page of the level, its settings included. A page of a level's settings, of Your settings
  or of the Instance opens the level's sections as a **second column** beside the sidebar
  (`Layouts.app/1`'s `sections` and `section`): from 1024 px a column under its heading,
  which names the level (Workspace settings, Organisation settings, Your settings,
  Instance settings; `#<column>-heading`) and, beneath it, the place (the workspace's or the
  organisation's name, `#<column>-place`), and names the column's navigation. Below
  1024 px, at every width, the heading is one full-width button under the top bar,
  `[ Workspace settings · Main ▾ ]` (`#settings-disclosure`, `aria-expanded`,
  `aria-controls` the list), that opens the same links in place, one per line, pushing the
  page down: not a modal, not sticky. Escape on it or on a link closes it and gives it the
  focus; a navigation renders it closed. The drawer holds none of its sections. The level
  leaves the page: a settings page's `<h1>` is its section. Each keeps the ids its
  list had: `#settings-tabs` and `settings-tab-<key>` for a level's Settings,
  `#nav-group-account` and `nav-<key>` for a person's, `#instance-tabs` and
  `instance-tab-<key>` for the Instance's. A level with fewer than two sections gets no
  second column, and Runs, Network access and Targets never get one. A person's
  page and an Instance page keep the sidebar the person came from, the workspace the session
  remembers; with no workspace, the person's sidebar is their sections alone. A thing's
  page, a target, a machine or a run, keeps its tabs (`PageComponents.page_tabs/1`), and a
  machine's Settings tab lists its few sections in the page.
- **Narrowing.** On Runs and on Network access narrowed to one target, the sidebar's Runs
  and Network access carry the target (`Layouts.app/1`'s `narrowed`, built with
  `ApiaryWeb.Narrowing.carried/2`): its id in the address, named by its path, and its
  system only where two systems share the path, each entry's accessible name and tooltip
  saying so ("Runs, narrowed to acme/shop",
  "Network access, narrowed to acme/shop"). Nothing else carries it, and the palette's Go
  to never does.
- **The sidebar folds to icons** from 768 px, by the fold (`#sidebar-collapse`, an icon
  button named Collapse sidebar, or Expand sidebar while folded, in its label and its
  tooltip) or the `[` key; the fold is a reading preference in `localStorage`, set before
  the first paint by the root layout's script, and while folded each item's name is its
  title. Folded, the foot is the fold over the mark alone, which still opens the menu,
  upward and to the right; the groups are split by rules, their headings gone.
- **Below 768 px the sidebar is a drawer** behind the bar's Open menu button, its head, where
  either has a menu (above), the organisation and the workspace, each opening its menu
  where it has one, else its name, then a Close menu button, and its foot the same,
  without the fold. Open, it is a modal dialog
  (`role="dialog"`, `aria-modal`). The `NavDrawer` hook moves focus into the drawer, makes
  the top bar, `#shell-content` and Skip to content inert and stops the page scrolling
  behind it; the scrim, Escape, the Close menu button and any navigation close
  it, and focus returns to the menu button. It scrolls as one piece, its Close menu button
  kept at the top, so on a short screen the foot never squeezes the main entries. Under
  its head it holds the sidebar alone; on a settings page the foot's Workspace settings
  is drawn lighter, the page's parent, while the disclosure under the bar (Two levels,
  above) names the level and lists its sections. The bar names the last segment of the breadcrumb only, and before
  it, on a page under a parent, the parent as a link back, a chevron before its name
  (`‹ Runs / Run 14`): the item of the one
  breadcrumb the wider bar shows too (`q-trail-up`), so a screen reader hears one trail.
  Where the two do not fit, the page's name is cut short first, with an ellipsis, and the
  parent keeps up to 8rem. A section's page shows its name alone. On a core
  Instance page, which has one section and so no disclosure, it keeps both,
  `Instance settings / Configuration`.
- **Landmarks.** A Skip to content link is the first thing in the tab order and targets
  the one `<main id="main">`. A page has one `<h1>`, the title of its header
  (`QoryUI.Page.page_header/1`, or `<.header>`), which also holds a one-line
  description and at most one primary and one default action, or, where the page makes
  two peer kinds (Machines: New machine and New pool), two default actions and no
  primary. Card titles are `<h2>`.
- **Dead ends.** A path under an organisation the person reaches that leads nowhere for
  them is a `404` inside the shell, with the organisation's sidebar
  (`ApiaryWeb.DeadEnd`): a workspace address that matches no workspace they reach,
  "Workspace not found", "You have no workspace at this address in Acme. Its address
  changes when the workspace is renamed.", and the workspaces of Acme they reach, as
  links; New workspace for a person who may not create one, "New workspace" with no kind
  cards and one line: where the organisation has as many workspaces as the edition allows,
  the limit's line in an information notice, as the owner sees it there, since nobody
  creates another; else who creates workspaces.
  A workspace they do not reach gets the same page as an address that matches none. An
  organisation they do not reach is the plain `404`, "Not Found".
- **A work item's permanent address.** `/work-items/wi_…`, the link other systems and
  runs get (`Apiary.WorkItems.stable_url/1`), redirects to the work item's page,
  `/:org/:workspace/work/:number`, at the organisation's and the workspace's addresses
  when the link is followed, without the query. A visitor signs in first, whatever the
  id, and then comes back to it. A person who may not open the work item gets the plain
  `404`, "Not Found", the same as for an unknown or malformed id: a dead end would list
  the organisation's workspaces.

## No modals

Nothing opens over a page but **Search or jump to**, the palette (above), and the
confirmation before an act that spends (below). Every other act happens on a page, in
place:

- **An act that spends is confirmed in a dialog over the page** (`ApiaryWeb.SpendDialog`):
  each act that starts a run, which takes a machine.
  Its title is the act's name as a question ("Run Build again?"), then one line on what
  starts, with the stage the run is in first, then the pool by the name the pages show
  ("Starts Explore on the Qory Pool."): for Approve the stage it enters, or a later one
  where that stage passes on; for Accept as
  it is the same stage, or the next one where the stage passes on; for Send, Run Build again
  and Check the harness again the same stage, unless a Send at a gate returns the work
  item to an earlier stage, or starts the process that starts on `feedback` ("Runs Analyze
  feedback."); for Move back the stage it goes to, or a later one where that stage passes
  on; for Switch the stage after the gate that recorded the track, or a later one where
  that stage passes on. Then, while the workspace has a trial process version, the field
  **Process version** for owners and admins (`process.edit`): "Current", chosen, or "Trial
  4". The line follows the pick: none where the act starts no run in Current. A
  trial in which it starts none is not listed. Then Cancel with the act's name. A note and
  its ticks stay on the page, and the dialog does not repeat them. A Switch has a second
  line, "Approvals after Explore no longer count.". Move back names the stage in its title,
  "Move back to Shape?", or "Restart Build?" for the stage the work item is in. Focus goes
  to Cancel, not to the act's button, so an Enter held down on the button that opened the dialog starts nothing. For a
  dialog whose first focus belongs on a field, set `focus` on
  `ApiaryWeb.SpendDialog.frame/1` to the field's id. Use a textarea or another control
  where Enter does not submit: Enter in a single-line input confirms the spend. Focus
  stays in the dialog; Cancel, Escape and a click outside close it, change nothing and
  keep what was typed on the page, and focus goes back to the button that opened it. An
  act that starts a run only in some states (Approve, Send at a gate, Accept as it is,
  Move back, Check the harness again) opens the dialog only where it starts one, and acts
  at once otherwise. A Switch always opens it, as does the accept of a review with an
  unknown result: with no run to start, the dialog has only the line on what the act
  changes. Where an accept of an escalation starts a run of the stage, or
  an entry whose workflow the stage then waits for, the block's button reads "Go on to" and
  the name of that entry, from the process, else its workflow's name, and its dialog's
  title the button's words as a question: **Go on to Record demos** and "Go on to Record
  demos?" in place of **Accept as it is** and "Accept as it is?". Where the accept takes
  the stage to its gate, or the stage escalates again, the button stays **Accept as it
  is**. Where the next entry only runs after another in one run, as a review does, the
  block has no accept, and the button that runs another round can name an earlier workflow.
  The button under the points
  of "Your decision on Build" that runs another round names the workflow the round starts
  (`Apiary.Stages.starts_in/4`), with the note typed or without it: **Write acceptance
  checks again**, the loop's workflow, or the stage's first entry where the note starts
  the stage again. Its dialog's title, the button's words as a question ("Write
  acceptance checks again?"), and its button follow that note too. Where the round
  starts no run, it reads **Run Build again**.
  A work item's page has one filled button at a time. While a red confirmation is open,
  Close work item's, a comment's Delete comment on the Thread tab, Cancel Build's on a
  run's line, or Remove link's in Details, its red button is that one: every other is plain
  until it closes, and opening one closes the others. The form of **Link a change request**
  in Details counts as one of them, with its **Link** filled. Where the stage offers only
  another round (a question of a process that starts besides at take in, whose block has no
  other button; or the run's verdict escalated, the run stopped or a check failed, with no
  switch, not paused, and every point a `run_again` point with no fix), the another-round
  button under the points of "Your decision on Build" is the filled button, and the
  accept button, **Go on to** the entry or **Accept as it is**, is plain, as Move back is
  (`ApiaryWeb.WorkItemLive.StageComponents.another_round_first?/1`). Elsewhere, as at a
  round or return limit, the accept button is the filled button and the another-round
  button is plain. In the column of comments (below) the form that is open has the filled
  button, **Add** or **Save**, else **Add** of the field with the menu once it has text, else
  **Send** where it has something to send, else **Approve** where it is on. While the stage is
  escalated the column has none, except on a tab without the block, and where the block has no
  filled button.
  The Thread tab's **Comment** is plain where a stage action on the page is the filled
  button: a button of the column of comments, the filled button of the block, or Run Explore
  again or Confirm on the step card; it is filled where none is. Where the block is on the page,
  the card has no "Waits for you" line: the block lists the points. On another tab, at
  Explore, the card links to the block: "Waits for you: 2 points", or "Your decision on
  Explore" where the block lists no point. To a member who may not decide, the block's heading
  is the stage and its state, "Build · Waits for a person", "Build · Needs answers" or "Build ·
  Paused", and under it is only why, with no form; at Explore, the card's link to a block with
  points has the same words. The block has the points, the note, "Criteria
  this note changes" and one row with every button that sends them, in this order, and no
  output of the stage: the stage's tab shows those.
  An open finding in a point has no finding id. Below the points the block lists the
  findings that sent the work item back to the stage: the blocking findings still open of
  every return from the later stage that returned it last, on every target, each with its
  severity, its text and the name of the stage it comes from. Findings that the stage
  answered as fixed are not listed: the later stage checks them. Accept closes the listed
  ones as accepted by the member. If one was added or closed after the page was drawn,
  accept changes nothing and the page reads the stage again. A member's Move back is not
  such a return, and a paused stage lists none.
  The note under the points has no hint. Under it are only buttons that send it, and every
  button that sends it is there: the another-round button, **Go on to** the entry or
  **Accept as it is**, and **Move back**. The row stays at the bottom of the window while the
  block reaches below it. The stage's card has only the stage and its state, with no control.
  Move back opens a menu of the
  earlier stages, nearest first, and last the escalated stage, "Build, from its first
  step", and picking one moves back to it. A first stage whose return names it has one
  option, the stage itself, and the button reads "Restart Explore". A first stage with no
  such return has no Move back. Switch buttons, in the same row, show only where
  the stage offers a switch. **Close work item…** is in the work item's **More** menu, not
  in the block.
  A review whose verdict has a kind Qory Apiary does not know, such as
  `approve-with-conditions`, reads as `escalate`, and its block reads differently
  (`ApiaryWeb.WorkItemLive.StageComponents.review?/1`): the first line is "The review of
  Verify found 2 problems outside the acceptance criteria.", followed by "Answer question
  1, then click Send: Verify runs again on both." where a point needs an answer,
  each point its text and under it "To fix: …" or "Needs your answer: question 1" with the
  question, and under the points, small, "The review sent the result
  `approve-with-conditions`, which this Qory Apiary does not know, so Verify waits for
  you." The dialog of its accept says "Verify counts as passed, and these 2 problems stay
  open." Close keeps its question and its line "To bring it back, use Take in again in the
  Backlog.".

- **A form is a page** of its section at a separate path, never a dialog over a list:
  Invite people, New machine, a policy's New rule and Edit rule,
  an export. Its
  breadcrumb ends with the section and the page; its title is the act and what it acts
  on, with one sentence under it; its form fills the 720 px column, its first field takes
  the focus, and its foot is the primary button with Cancel back to where it was opened
  from (`SettingsComponents.save/1`, `cancel`). Its header has no Back link: Cancel and
  the breadcrumb lead back (`QoryUI.Page.page_form/1`, `page_form_foot/1`). A step of
  the set-up has Back at its foot instead (The set-up, below). A save goes back with a
  flash; a refused one stays, the error under its field. What a save shows once,
  such as a generated key's secret, it shows on the page the save leads to, never again
  once the reader leaves it.
  A settings page whose form needs context has a column beside the form, **About this
  page** (`QoryUI.Page.context_column/1`, the `context` slot of `settings_page/1` and
  `SettingsComponents.layout/1`): why the page exists, what it changes, and the steps the
  reader takes outside it, never a field, an option or a button the form shows. It is
  300 px wide beside the form once the section has 840 px for both (from a 1366 px screen
  with the sidebar and the second column open), the form keeping up to 720 px, and under
  the form below that; in reading order it comes after the form.
  A form is a page, under Settings, says the rest.
- **A confirmation is in place** (`<.inline_confirm>`, Components): a row's Delete,
  Revoke, Remove, Suspend or Clear turns that row into the question, what is lost,
  "Yes, delete" and Cancel; a danger zone's line expands
  under its sentence, with the field to type where one is asked; a setting on the page,
  such as the policy's mode, opens its choices in place and asks under them. Each keeps
  the path it had, which opens the page with that confirmation showing and never acts by
  itself; Cancel and Escape go back.
- **What is undone as easily as it is done acts at once**, with a flash that says what it
  did: a plain Remove of a policy rule. It asks in place
  only when something is lost or set aside.
- **What only reads** is a page too, or opens in place under its row: the keys of the
  policy pages (`?`).
- **Menus, Filter, the switcher and Jump to date** drop down under their button: a
  disclosure, its button's `aria-expanded` and `aria-controls`, its panel a menu or a
  named group, closed by Escape or a click elsewhere. They are no dialog either.

## Settings

Configuration is not navigation: what is set up once and changed rarely lives in the
settings. There are five kinds, on the model of GitHub's repository, organisation and
personal settings: a workspace's, an organisation's, a machine's, a person's and the
instance's. Each is a separate place, reached from its scope, that lists its sections
and no other kind's: no "Elsewhere", no link across. A navigation item never
replaces the navigation it is in.

- **A workspace's** (`/:org/:workspace/settings/…`), from the workspace sidebar's
  Workspace settings: General (name, slug, and its danger zone), People (`/settings/people`,
  `ApiaryWeb.MemberLive.Workspace`: who reaches the workspace and at what level, read
  only, on the row spec of the organisation's People, the edition's `:member_access`
  beside each name; no suspended membership, which reaches nothing),
  and Runs (`/settings/runs`: how long the workspace keeps runs, their events and their
  logs; `/settings/retention`, its path before, sends on with its query). A workspace's
  keys are its machines' and pools' (Machines, below): `/settings/keys` and `/:org/:workspace/keys`,
  the paths of the Access keys page that was removed, are unknown paths, 404.
- **An organisation's** (`/:org/settings/…`), from the organisation's pages (the
  breadcrumb's organisation leads to its overview, whose sidebar has Organisation
  settings): General
  (name, slug, owners, and its danger zone; the slug is text under the name, follows the
  name, and once the name typed changes it, a warning says which addresses stop
  working; saving opens the page at the new address), People (`/settings/people`: members,
  found by their email with Find a person, `?q=`; invitations, suspensions; Invite
  people, the section's action, is a page of it at `/settings/people/invite` (A form is a
  page, below), its one field the email address, and a sent invitation goes back to
  People with a flash; without mail its button is Create invitation link, and the link
  shows once in place of the form (`one_time_link/1`: "Copy this link and send it to
  dana@example.com yourself.", the link with an icon Copy, "Works once, until 17 Oct,
  14:05 (7 days). It is shown only now.", Done back to People), and a pending
  invitation's ⋯ menu has Make a new link, whose link its row shows in place of its
  cells, once, with Done; removing, leaving and suspending, each from a member's ⋯ menu, are
  confirmed in place, the member's row turned into the question, what happens, Yes,
  remove (Yes, leave, Yes, suspend) and Cancel (`inline_confirm/1`), at their paths
  `/settings/people/:id/remove` and `…/suspend`, whose Cancel or Escape goes back to
  People; on the instance's organisation, while no mail is set, an instance admin's ⋯
  menu of each other member has Make a password link, which, after a recent sign-in (an
  older one leads to the log-in page first), shows the link once above the list, to copy
  and send, until Done, and the link's page, `/users/password/:token`, sets
  the account's password), Workspaces
  (whoever may rename or delete a workspace, `Apiary.Organisations.lists_workspaces?/1`,
  owners and admins in the core; Delete… and the note under the list only for whoever
  may delete one; each with its address beside its name, `/acme/payments`, and its targets, `Apiary.Targets.count_by_workspace/1`;
  `SettingsComponents.workspace_list/1`, which an edition's page over the same list
  renders too, with the edition's way of adding one in the section's actions, the
  `:workspaces_heading` slot; with no workspace in use, one line, "Acme has no workspace
  yet.", and a link to the overview, which shows the kind cards to whoever may create
  the first workspace and who creates it to anyone else), and the
  edition's sections
  (`ApiaryWeb.Edition.settings_tabs/1`). The audit log is not a section of them: it is a
  page of the organisation's sidebar, beside its overview (`/:org/audit-log`,
  `ApiaryWeb.ActivityLive`; `/:org/settings/audit-log` and `/:org/activity`, its paths
  before, send on with their query). From a workspace the palette's Go to, New ›
  Invite people and, for whoever manages members, the workspace People's Manage people
  lead there too, since membership is the organisation's; nothing else in a workspace
  does.
- **A machine's** (`/:org/:workspace/machines/:node_id/settings`), the last tab of the
  machine's page (Machines, below): General (name, kind, a pool's machine limit, and its
  danger zone). The page's header is the machine's, so the section list and the section sit under the
  tabs without a separate heading (`SettingsComponents.layout/1`, `kind={:node}`,
  given its `sections`): the list is in the page, never a second column.
- **A person's** (`/users/settings`, `/users/settings/preferences`,
  `/users/organisations`), from the account menu's Settings: Account (email,
  password, Computers (with the feature `secrets`), and its danger zone), Preferences
  (language and time zone, kept with the account; the theme, the account menu's, and the
  keyboard shortcuts, reading preferences of the browser), Organisations. Each is a settings page (`PageComponents.settings_page/1`),
  its `<h1>` its section's title; the sidebar stays the one the person came from, and the sections are
  its second column (`#nav-group-account`, `nav-<key>`); with no workspace to show, the
  sidebar is the person's, and lists them itself. Account and the account's deletion ask
  for a recent sign-in (`UserAuth`'s sudo mode); Preferences does not.
- **The instance's**, Instance settings (`/instance/…`, the routes of
  `ApiaryWeb.Routes.instance_routes/2`, each page with `place={:instance}`), from the Qory
  Apiary menu's Instance settings, shown only when the person may open a section of it
  (`ApiaryWeb.Layouts.instance_sections/1`) and leading to the first, as `/instance`
  itself does. For the instance's admins the core's General comes first
  (`/instance/general`, `ApiaryWeb.InstanceLive.General`, its `<h1>` General): one field,
  Name, the product's name on the instance (`Apiary.ProductName`), its placeholder and its
  hint's "Empty: …" the edition's name (`Apiary.ProductName.edition_name/0`), which the
  menu's button shows where no name is set, while titles, log-in pages and emails show
  Qory Apiary there; and under Save, where the edition says "Powered by Qory Apiary", the
  note of when it does. Saving reloads the page with the toast "Instance renamed to …"; a
  name breaking an organisation's name's rules shows its error under the field. When the
  server's last backup is more than 48 hours old (`Apiary.LastBackup`), a warning notice
  above the form reads "Last backup: 27 Dec", with the year when it is not this year
  (`Format.day/2`); otherwise nothing about backups shows. Then the
  core's Features (`/instance/features`, `ApiaryWeb.InstanceLive.Features`, its `<h1>`
  Features): the instance's features, turned on and off by its admins. Then the
  edition's sections (`ApiaryWeb.Edition.instance_sections/1`), then the core's
  Applications (below), those of the features the instance has, and the
  core's Mail (`/instance/mail`, `ApiaryWeb.InstanceLive.Mail`), the mail server, after a
  recent sign-in, and Configuration (`/instance/configuration`,
  `ApiaryWeb.InstanceLive.Configuration`, its `<h1>` Configuration): the instance's
  settings. Retention, Environment images, Deletion and Invitations are each a form with its Save: a
  field for each setting the environment does not set, with its unit, days or GB, where it
  has one, and the hint "Empty: …", saved after a recent sign-in with a toast; a setting
  the environment sets shows read only, with the variable that sets it. Environment
  images shows only with the feature `registry`, and has Largest environment image, in
  GB, which no variable sets: empty, there is no limit. Its hint reads "How large an
  environment image a run may build. A build whose image is larger fails." Its note reads
  "A change applies to builds that start after it.", and a save "Largest environment
  image saved." Then the edition's parts
  (`c:ApiaryWeb.Edition.configuration_parts/1`). Features and Run pruning are read only.
  Anyone else is answered not found. The sidebar stays the one
  the person came from, and the sections are the second column (`#instance-tabs`,
  `instance-tab-<key>`).
- **Instance settings › Applications** (`/instance/applications`,
  `ApiaryWeb.InstanceLive.Applications`, after the edition's sections) lists the
  applications people sign in to with their account (`Apiary.ConnectedApplications`) for the
  instance's admins: Name, which opens the application, and Address; "No application yet"
  for none. **Add application** (`…/new`) and an application's page (`…/:application_id`)
  are the same form: Name, Address, Return address after sign-in, and Public key, a JWK;
  then Add or Save beside Cancel. A field's refusal is under it: "Correct the address: write
  it as https://, a host, an optional port and an optional path.", "Choose another address:
  https://reports.example.com exists.", "Paste a P-256 public key as a JWK." or, for a key
  with its private half, which leaves the form, "This is the private key. Paste the public
  key." The danger zone has Remove application…, confirmed in place (`…/remove`): "Remove
  Reports?". A change needs a recent sign-in, and leads back to the list with a toast;
  anyone else gets a page not found.
- **Instance settings › Machine types** (`/instance/machine-types`,
  `ApiaryWeb.InstanceLive.MachineTypes`, with the feature `factory`, after Nodes) lists
  the instance's machine types (`Apiary.MachineTypes`) for its admins: Name, with the key
  and the badge Default on the default under it; Spec, "2 vCPUs, 4 GiB" over "30 GiB
  disk, amd64" (", virtualization" after a type that has it); Used by
  ("3 workflows", the workflow entries that run on it, in each workspace's current and
  trial process and in each workspace type's newest one, as a deletion counts them; an
  entry set to `default` runs on the default), and Pools, the pools that serve it, "None"
  for none. A pool with offers in its latest claim serves the types that one of them
  fits; a pool without serves the default, and takes the runs of the default type and
  the runs queued on the type that was the default then. The row menu has Edit, Make
  default (not on the default) and Delete…, confirmed in the row: "Delete Large?" and
  "Workflows can no longer pick this type. You cannot undo this." **Add machine type**
  (`…/new`) and Edit (`…/:key/edit`, "Edit Browser tests" in the breadcrumb) open the
  form: Name, Key, vCPUs and Memory (GiB), Disk (GiB) and Architecture,
  Needs virtualization and Default, each with its hint, then the line on how a pool picks
  a machine, and Add or Save beside Cancel. A field's refusal is under it, such as
  "Choose another key: default means the default type.", "Write a name of 1 to 100
  characters on one line, with no tabs.", "Choose another name: Browser tests exists."
  or, while a pool has offers, "No pool offers a machine that fits this type." under
  vCPUs. On Edit, a changed key makes Save show a warning in place of the buttons
  (`#machine-type-key-warning`): "Changing the key breaks every file that uses browser.",
  the counts Qory Apiary updates, the `process.yaml` files to fix, and **Change key** and
  **Cancel**. The counts, such as "Qory Apiary updates 3 workspaces, 2 workspace types, 1
  waiting run.", leave out a workspace type whose newest process is a copy of the Qory
  harness's: the key change keeps that copy, and its runs start on the default type until
  the harness changes the key. The files are those the current and trial processes that
  use the key were read from, where the version read from the file uses the key too, and
  the Qory harness's where a workspace type's copy of it uses the key. Under "Fix these
  files yourself:", each file of the Qory harness has a line with its repository, its path
  (its module for a commit whose files are not kept) and its commit. Under "Organisations
  fix the files in their harnesses:", each organisation has one line with the number of
  its files, such as "2 files in Acme's harness". No workspace name, workflow name or
  repository address of an organisation is on the warning. After **Change key**, the list
  shows the name, the key and the files to fix in the same lines, in a message at the
  bottom right (`#machine-type-key-saved`) until **Dismiss**. Where a
  workspace type is saved at the same moment, the key change saves nothing, and the form
  stays with the toast "Change the key again. A workspace type was saved at the same
  moment, so the key change was not saved." A deletion that fails leaves a line under the
  table: the default, or how many workflows in how many organisations use the type, how
  many workspaces in how many organisations have it as their default machine type, and
  the names of the instance's workspace types that use it, such as "Large cannot be
  deleted: 4 workflows in 2 organisations use it, 1 workspace in 1 organisation has it as
  its default machine type, and the workspace type Software factory uses it." A change
  needs a recent
  sign-in, and the page leads to the log-in page otherwise; anyone else gets a page not
  found.
- **Organisation settings › Model provider keys** (`/:org/settings/model-providers`,
  `ApiaryWeb.ProviderLive.Index`, with the features `factory` and `secrets`) lists the
  organisation's model provider keys, one row per key, in the order they were added:
  Key, the key's name as a link to Edit key: the name a person gave it ("Night runs"),
  with the key's identity line under it in muted text ("Claude subscription token ·
  …2222"), or, for a key without a name, the identity line alone
  (`Apiary.ModelKeys.Identity.display_name/2`); Provider, the provider's title ("Claude
  subscription token"), Workspaces, "Every workspace", one name ("Checkout"), up to three
  names ("Checkout, Storefront, Billing") or the first two and how many more
  ("Checkout, Storefront and 3 more"), and State, then **Edit** and **Remove**. Below a
  table width of 600 px a row stacks: the key and its state, then "<Provider> ·
  <Workspaces>" (for a key with a name, the workspaces alone, as the identity line under
  the name has the provider), then Edit and Remove. State is the key's state line
  (`ApiaryWeb.ModelKeyComponents.state_line/1`), in the reader's time zone: "Available",
  then, each after a middle dot, one segment for each limit window with a use or a reset
  still to come, "Available · 5-hour 89%, resets 14:00 · 7-day 40%, resets Mon 09:00"; or,
  while the key is in cooldown (`Apiary.ModelKeys.cooldown/4`), "In cooldown until Fri
  14:00", the latest end of its cooldown, and after a middle dot where that time comes
  from: "from the provider's response", "from this key's schedule", "no reset time given;
  paused for 1 hour", or "5-hour at 90%, this key's Use up to", while a limit window's use
  is at or above the key's Use up to, until that window resets. A key the provider
  rejected reads "Needs a new key" and a sign-in that needs renewing "Needs a new
  sign-in", in place of the state. A time is the time of day alone on the reader's day,
  the weekday and the time on one of the six days after it, else the date and the time
  (`ApiaryWeb.Format.week_time/2`). The windows read 5-hour, 7-day, 7-day Opus, 7-day
  Sonnet, Extra usage, Requests per minute, Tokens per minute, Input tokens per minute,
  Output tokens per minute, Spend limit and Limit; a window of another code shows its
  code. The page shows no key and no token. Every member reads it (`connection.read`);
  owners and admins (`provider.write`) have **New model provider key** in the section's
  actions, a link to Edit key on each key, and Edit and Remove on each row; anyone else
  has none of them, and a line under the table: "Only owners and admins add model
  provider keys." (the edition's sentence where it has one), or, for a person who reads
  the organisation without a membership, "You can read this organisation, and change
  nothing here." With no key the page shows "No model
  provider key yet" and "Add a model provider key, so agents can run." The paths of the
  provider's page and of its Add key, which are gone (`…/model-providers/:provider_id`
  and `…/:provider_id/keys/new`), open the list.
- **New model provider key** (`…/model-providers/new`) is a page (A form is a page, below)
  with Provider, Name (optional), with the hint "Tell keys apart by name, for example Team
  subscription or Night runs.", Address for LiteLLM, Key, a password field that is empty
  after every save, with "Qory Apiary stores the key encrypted, and nobody can view it
  again." (for a provider whose keys are logins, the button Sign in with ChatGPT in its
  place), then Workspaces, where the edition shows it
  (`c:Apiary.Edition.scope_setting?/1`), also with one workspace: "Every workspace in
  Northwind", or "Only these workspaces" with a checkbox per workspace, the current
  workspace ticked; with none ticked the save shows "Choose at least one workspace." A
  person who does not reach every workspace has only the checkboxes, of the workspaces they
  reach (`ApiaryWeb.ModelKeyComponents.workspaces_field/1`).
  Without Workspaces the key serves the current workspace. Then Resets, Pause for and, for
  a provider whose catalogue entry lists limit windows, Use up to
  (`ApiaryWeb.ModelKeyComponents.settings_fields/1`). Resets is a group of Day, Time and
  Time zone, whose zone is the reader's, with the hint "The weekly time when this key's
  allowance resets. Set it if the provider sends no reset time." Pause for is a number and
  a unit, minutes, hours or days, with the hint "How long runs skip this key after the
  provider returns a limit error, when no reset time is known. Empty: 1 hour." for a
  subscription's key, and "Empty: 1 minute." at its end for an API key. Use up to is a
  number with "%" after it, empty by default, with the hint "Runs skip this key once its
  5-hour or 7-day use reaches this percentage of the allowance, until that window resets,
  so the rest stays for your sessions outside Qory Apiary. Empty: runs use the key up to
  its limit." A group's error takes its hint's place: "Set the day, the time and the time
  zone, or leave all three empty.", "Enter a time from 1 minute to 7 days." and "Enter a
  percentage from 1 to 99."; the errors of Name and of Key or of the sign-in show with
  them. A name loses the spaces at its ends, and a name of only spaces is no name; it has
  at most 60 characters ("should be at most 60 character(s)") and no control or format
  character ("must not contain control characters"). Two keys may have the same name.
  About model provider keys is beside the form. The person chooses no provider. A key
  group is the organisation's providers of one kind, chain and stored settings, such as
  the address. `Apiary.Connections.add_key/2` adds the key to the provider of its key
  group that has the same workspaces, while that provider has fewer than 32 keys, else to
  a new one. A new provider's keys are a secret of the workspace for a key of one
  workspace, and of the organisation otherwise. The key's value id is `key-<n>`, the
  number after the highest among the organisation's current keys of that kind and their
  secrets' key counters: no current key of that kind has that number. No page shows the
  value id. A save goes back to the list with "Team subscription is added.", the key's
  name. The spaces, tabs and newlines around Key are removed before the save, and the
  spaces inside are kept; a Key of only spaces, tabs or newlines shows "can't be blank",
  as an empty Key does. The set-up's Model step adds its key in the same way, has the same
  Name (optional) after Kind of provider, and trims Key in the same way.
- **Remove** on a row turns the row into its confirmation: "Remove Night runs? Runs in
  Checkout stop using it." ("Runs in every workspace stop using it." for a key of every
  workspace), with **Remove key** and **Cancel**. Removing the default key of a provider
  makes the key added first of the others the default. Removing the last key of a provider
  moves each model choice and fallback that uses the provider to another provider of its
  key group that has at least one key and serves the choice's workspace (for the
  organisation's default, a provider whose keys are a secret of the organisation and that
  serves every workspace the removed provider served), then deletes the provider. A
  fallback that is then the choice's provider, or another fallback of it, is removed. Each
  moved choice has an entry in the audit trail, as a save of it has. Removing a provider's
  last key is refused when the group has no other key for a workspace a choice uses, or,
  for the organisation's default, no other provider whose keys are a secret of the
  organisation and that serves those workspaces: "Add another key, or choose another
  provider in Workspace settings › Model, then remove Night runs. It is the last Claude
  subscription token key for Checkout."; for the organisation's default, "Add another key
  for every workspace in Northwind, then remove Night runs. The organisation's default
  model uses Claude subscription token."; and while a run uses the provider: "Wait until
  the runs that use Night runs end, then remove it." Each sentence names the key by its
  name, else by its identity line.
- **Edit key** (`…/model-providers/:provider_id/keys/:key_id/edit`, the row id of the
  key's value; a value ID is not found), `ApiaryWeb.ProviderLive.Key`, is a page with the
  breadcrumb ending "Edit key" and titled with the key's name ("Night runs"), with the
  key's identity line under it in smaller muted text, or, for a key without a name, titled
  with the identity line (`Apiary.ModelKeys.Identity`). Under them, "Added 4 Dec 2026",
  the day the key was added, which a move keeps (`ApiaryWeb.Format.date/1`). The identity
  line is the provider's name and, after a middle dot, for an API key of at least 12
  characters the last 4 characters of the key (none when one of them is a control
  character, a format character such as U+202E, or a line or paragraph separator),
  "Northwind Claude · …9c2e", for a sign-in the email of the account, or, where the
  sign-in has none, "account …" and the last 4 characters of the account ID, and the
  provider's name alone for any other key. The form has Name (optional), as on New model
  provider key, filled with the key's name; an empty Name removes the name. Then New
  value, an optional password field that is empty after every save, with "Leave it empty
  to keep the value." (for a provider whose keys are logins, Sign in with ChatGPT), then
  Workspaces, then Resets, Pause for and Use up to as on New model provider key.
  Workspaces is the field of New model provider key with the key's workspaces chosen, also
  with one workspace, where the edition shows it; without Workspaces a save keeps the
  key's workspaces. For a key of every workspace, a person who does not reach every
  workspace reads "Every workspace in Northwind" with no control, and a save keeps it. Save with other workspaces moves the key, with its name, value,
  settings, state and the day it was added, to the provider of those workspaces that New
  model provider key would add it to, or to a new one; where the keys of that provider
  already use the key's value id, the key gets the next free value id, which no page
  shows. A save with the key's workspaces, or with those less the ones marked for
  deletion, moves nothing. A workspace that the person does not reach stays; when the key
  moves, one marked for deletion goes. A move that Remove's rules for a provider's last
  key stop saves nothing and shows above the form: for a workspace's choice, "Add another
  key, or choose another provider in Workspace settings › Model, then change the
  workspaces of Night runs. It is the last Claude subscription token key for Checkout.";
  for the organisation's default, "Add another key for every workspace in Northwind, then
  change the workspaces of Night runs. The organisation's default model uses Claude
  subscription token."; and while a run uses the provider, "Wait until the runs that use
  Night runs end, then change its workspaces.". A move of a key of a provider whose
  settings were changed outside Qory Apiary shows "Ask the administrator of this Qory
  Apiary to check Northwind Claude: its settings were changed outside Qory Apiary, so its
  keys cannot move.". A move that the settings of the provider it goes to refuse saves
  nothing. A setting that the provider's form checks, such as the address, shows its
  refusal under New value, such as "Start the address with https://, such as
  https://models.example.com."; other refusals show above the form. Only these workspaces
  with none ticked shows "Choose at least one workspace.", and a save that asks for only some
  workspaces for a key of every workspace, from a person who does not reach every
  workspace, which the form does not send, shows "Only owners and admins change the integrations of the organisation.". Save goes back to the
  list with "Night runs is saved.", the key's name, else its identity line, read from the
  provider the key moved to. Edit key removes the spaces, tabs and newlines around New
  value before the save; a New value that is empty after that keeps the key's value and
  its cooldown; any other replaces the value, even one that differs from it only in those
  spaces, and ends the key's cooldown. A New value that fails the checks of Key saves
  nothing and shows the error under New value, such as "must not contain a NUL byte".
  Workspace settings › Secrets and variables has the same Resets, Pause for and Use up to
  on Change value of a model provider's key, which removes the spaces, tabs and newlines
  around the key's value as Edit key does; such a secret has no Add value and no Rename
  value. Change value with New value empty, or of only spaces, tabs or newlines, saves the
  settings and keeps the key's value. Another secret's value is saved as typed, its last
  newline included.
- **Organisation settings › Secrets and variables › Secrets**
  (`/:org/settings/secrets`, Pro) has the column **Lock**: "Locked" with a lock icon for a
  secret the organisation locks, and nothing seen otherwise (a hidden "Not locked"); a
  model provider's keys show none. A secret's menu has **Lock…** or **Unlock…**, each a
  page with an inline confirmation in the words of the organisation's variables, the same
  component as on Organisation settings › Secrets and variables › Variables: how many
  workspace or target overrides a lock sets aside, or how many values an unlock puts back
  in force. The Filter menu has the section **Lock**, Locked and Not locked
  (`?lock=yes`, `?lock=no`).
- **Workspace settings › Secrets and variables › Secrets**
  (`ApiaryWeb.SecretLive.Index`) at the workspace's level has the column **Lock**, as the
  Variables view does: "Locked" with a lock icon for a secret the workspace locks, "Set
  aside: locked above the workspace" for one a lock above the workspace sets aside, and
  nothing seen otherwise (a hidden "Not locked"); a model provider's keys show none. A
  secret's menu has **Lock** or **Unlock**, each acting at once, and the Filter menu has the
  section **Lock**, Locked and Not locked (`?lock=yes`, `?lock=no`). A target's level has
  neither. On the workspace's level, a target's Secrets tab and **Organisation settings ›
  Secrets and variables**, with the features `factory` and `secrets`, **New secret** and
  **Edit name and note** have **Hosts** ("One host per line, such as api.example.com. At
  most 16."), optional (`ApiaryWeb.SecretHosts`). Once Hosts has text, the part shows
  **Paths**, optional, **Sign-in**, with Bearer token, User name and password, and Header;
  then **User name** for User name and password, and **Header name** ("Such as
  X-Api-Key.") for Header; and **Reads only**. The browser shows and hides these fields
  with no event, and the page reads them only when Hosts has a line. A refused save shows
  its message under the field and keeps what was typed: "Write a host name, such as
  api.example.com, with no https:// or path.", "Reads only needs at least one path.",
  "Write each path from /, such as /v1/*.", "Write the user name.", "Write the header
  name." and, under Hosts, for a secret with several values, "A secret with hosts takes
  one value. Remove the others.". The software wording (`en@software`) gives the examples
  as npm.example.com and /npm/*. With the same features the list marks
  the secret "Hosts · One value"; its menu has no Add value with or without them. Edit name
  and note with Hosts empty removes the hosts and keeps the secret.
- **Workspace settings › Model** (`/settings/model`, `ApiaryWeb.ModelChoiceLive`) has
  Provider, one entry for each key group of the model providers that serve the workspace
  (the providers of one kind and one address), whose keys runs take: labelled by its
  kind's title, with its address for a kind whose address is a setting ("LiteLLM at
  https://litellm.example.com"). A save stores the group's first provider, and a choice
  on another provider of the group shows as the group's entry. The set-up's Model step
  lists the key groups the same way, in one list with no heading; the workspaces of each
  key are on Organisation settings › Model provider keys. **Model** lists the models by
  family, the family of the provider's default model first: "Claude Opus (latest)", the
  newest model of the family at each run's start, then each version by its title, such as
  "Claude Opus 5.6" or "Claude Haiku 4.5 (2025-10-01)". A family has "(latest)"
  once its newest model is clear. A model that models.dev no longer lists shows only on a
  tier that has it (`Apiary.ModelChoices.suggestions/3`). A provider that works
  with no runtime shows under Provider "<Provider> works with no runtime in this version
  of Qory. Pick another provider.", Provider has a red border, and Save writes nothing
  while the line shows. The part Fallbacks (`#model-fallbacks`) is under Provider, the
  tiers and Runtime: the line "When every key of this provider is in cooldown, runs use
  these, in order, from the next run.", then one row for each fallback, in order, from
  the second on with a rule above it. A row is a group named by its place, "Fallback 2",
  with Provider, Model and effort per tier (`ApiaryWeb.ModelTiers.tiers/1`, as the
  default models have it) and Runtime (`ApiaryWeb.ModelTiers.runtime_part/1`, the
  runtimes the row's provider works with), then Move up, Move down and Remove, each
  labelled with the place ("Move fallback 2 up"). A row's Provider lists every key group
  that applies to the workspace, also one that works with no runtime, but the chosen
  provider's group and those of the other rows. A row whose provider works with no
  runtime shows "<Provider> works with no runtime in this version of Qory. Pick another
  provider." under its Provider, which has a red border, and Save is disabled while the
  line shows.
  Add fallback adds a row of the first provider left that works with a runtime, else of
  the first provider left. A new row, and a row whose provider changes, has no models and
  starts on the chosen runtime where its provider works with it, else on the first runtime
  that does; a change of a row's Runtime keeps its models, and an effort that runtime does
  not accept goes back to "Not set". With no provider left, the part shows "Add a key of
  another provider in Organisation settings › Model provider keys, then add that provider
  here as a fallback.", the place a link. Save is enabled once every tier of the default
  models and of each row has a model and each row's provider works with a runtime. Save
  writes the rows with the choice, and an error shows under its row's field, such as
  "Choose another provider: Northwind Claude is chosen already."; a row of another
  provider of a key group that is chosen already has "Choose another provider: Storefront
  proxy uses the keys of Northwind proxy, which is chosen already." The page shows no
  stored row of the chosen provider's key group, and only the first stored row of each
  other key group. A save that sends no rows, as the set-up's Model step saves, keeps the
  stored rows that the page shows and drops the others. Where the set-up's save is refused
  for a kept row, the step shows one line under its form
  (`#set-up-model-fallback-refused`), "Change a fallback in Workspace settings › Model.
  Choose another provider: Northwind Claude is not used in this workspace.", the place a
  link to this page. On the set-up's Model step, a provider that works with no runtime has
  the same line under Provider (`#set-up-model-no-runtime`), and the Provider group
  (`#set-up-model-source`) has a red ring, `aria-invalid` and the line as its description.
  A save that changes the chosen provider to the provider of a row drops that row. A
  provider whose saved settings no longer fit the catalogue entry of its kind in the
  running release serves nothing, and the page shows "Add a new key for Northwind Claude
  in Organisation settings › Model provider keys: its settings no longer fit this version
  of Qory Apiary." A provider whose settings check ran out of time or crashed serves
  nothing on that read, with no line, and the next read checks it again.

A workspace's and an organisation's settings keep the scope's sidebar, its Workspace
settings or Organisation settings the current entry, marked as the parent, and are one
section a page (`ApiaryWeb.SettingsComponents.layout/1`, or
`ApiaryWeb.PageComponents.settings_page/1`): the section's title is the page's one `<h1>`
(20 px, `#settings-section-title`; `heading`, the level's h1 before, is ignored), one
sentence of what it is for, then its content; the frame names the level, in the second
column's heading, the breadcrumb and the browser title. Content is a 720 px column for
forms and 960 px for a list (People, a workspace's and an organisation's).
The list of the kind's sections is not in the page but the frame's second column (Two
levels, under The shell; `#settings-tabs`, `settings-tab-<key>`): the page reads them when
it mounts (`sections/2`) and passes them to `Layouts.app/1` as `sections`, the page's key as
`section`. It is labels without icons, muted, the current one in the text colour on a
light fill, with a count where it helps (an organisation's People, from the navigation's
`counts`); below 1024 px it is the disclosure under the top bar (Two levels,
under The shell). A section is flat, no card: its fields straight under its heading
(`SettingsComponents.part/1`, an `<h2>` where it has more than one part, such as Owners;
the danger zone's lines are `<h3>`s), the fields as wide as the column, and at the foot of
a form its one button, primary where it is the section's main action, beside one muted
line (`SettingsComponents.save/1`). A section the reader may not open is not in the list,
and its path sends them to General with the section's sentence of why.
The breadcrumb names the level and ends with the section, both written by the frame
(`Acme / Main / Workspace settings / Runs`, `Acme / Organisation settings / People`);
a person's page starts with Your settings and an Instance page with Instance
settings, then the section (The top bar, under The shell). The browser title is the most
specific first, the page's words, the level, then the workspace's name and the organisation's
(`SettingsComponents.page_title/3`), then the product's name on the instance
(`Apiary.ProductName.name/0`, the root layout's): `Runs · Workspace settings · Main ·
Acme · Qory Apiary`, `People · Organisation settings · Acme · Qory Apiary`, `Account ·
Your settings · Qory Apiary`, `General · Instance settings · Qory Apiary`; with the name
Acme Agents set, `General · Instance settings · Acme Agents`.

**A form is a page.** Creating or changing one thing is a page of its section at a separate
path, never a dialog over the list: the second column stays beside it, its section the
current one, marked as the
parent (`aria-current="true"`); the breadcrumb ends with the section and the page, each
segment before the page a link back, the page adding only the segments after the
section; the section's `<h1>` is the page's title, the act and what it acts on, with one
sentence under it of what the page does; the form fills the 720 px column, its first field
takes the focus, and its foot is the primary button with Cancel beside it, a link back to
the list (`SettingsComponents.save/1`, `cancel`). A save goes back to the list with a
flash; a refused one stays on the page, the error under its field. The breadcrumb's last
segment is the act alone, and the browser's title the page's.

**The danger zone** ends its scope's General page, and Account, GitHub's way
(`SettingsComponents.danger_zone/1`): after a rule, the heading Danger zone, the page's
only red words, then a line for each act that cannot be undone (`danger_action/1`), its
title, one muted sentence of what it does and what cannot be undone, and at the right a
default button in the error colour, Delete organisation…, Delete workspace… or Delete
account…. No box, and never an entry of a list. **Its confirmation is inline, never a
dialog**: the button is a patch to the act's path, `/:org/settings/danger`,
`/:org/:workspace/settings/danger`, `/users/settings/delete` and a machine's
`/machines/:node_id/settings/delete` (the older `/…/settings/delete` paths open the same),
and there the line expands in place under its sentence
(`SettingsComponents.deletion_confirm/1`), set apart by a rule in the error colour at its
left: what is lost, the field asked to confirm where there is one (the slug, or for the
account its email), then the question, Delete Acme?, with its red button, Yes, delete,
disabled until the field matches, and Cancel beside it (`<.inline_confirm>`). The field
takes the focus, or Cancel where there is none to type (a machine's); the line's button
then folds it (`aria-expanded`), and Cancel and Escape, a patch back to the page, give
that button the focus back. Where the act is not there, the line says why in place of the
button: the instance's organisation, the organisation's only workspace; where
something stops it for now, the button is disabled and the page says what under the line
(the organisations a person is the only owner of). A reader who may not delete the scope
sees no danger zone, and the act's path sends them to General and says why.

Deleting any workspace from Workspaces is confirmed the same way in its row
(`/:org/settings/workspaces/:workspace_id/delete`): the row shows the confirmation in
place of its cells, its slug typed to enable Yes, delete, and Cancel gives the row back.
Every other act on a row of a list (revoke, remove, suspend, a deletion) is
confirmed on its row too, each at a separate path (No modals, above).
The old paths, `/:org/members/…` and `/:org/:workspace/settings/retention`, send on to
the new ones
(`ApiaryWeb.MovedController`).

An organisation's path, `/:org`, is its overview (`ApiaryWeb.OrganisationLive`): the
workspaces the person reaches, what each is doing, and the organisation's people and
details, its address the path `/<org>` as Organisation settings shows it; once the
organisation has a workspace, its header's actions are the edition's (the
`:organisation_heading` slot), such as a way to add a workspace. The breadcrumb's organisation leads there; `/` still sends a person to the workspace they
opened last.

## Lists

A page that lists things reads top down, and every level of it has a distinct look: a
summary, the largest numbers on the page, only where the page has one; then blocks or
tables, each one box; then rows. Two levels that look alike are one level too many, and
nothing is boxed inside a row.

- **A row is one line.** Its title, the thing's name, is the only strong text: 14 px,
  medium, in the text colour. Every other cell is 12.5 px and muted; what is tertiary is
  faint; the one fact that needs someone is lifted to the text colour (`q-hot`). `<.table>`
  does this by default: a column says `kind="title"`, `"hot"`, `"faint"` or `"num"`, and a
  secondary word beside the title (an id, a slug, "you") takes `q-side`. A row out of use
  (revoked, suspended) is `row-off`, its title muted.
- **A state is said only when it is not the usual one.** An active key, a member in use,
  a run that completed say nothing (a screen reader hears the word); a suspended
  member, a revoked key say so in words (`<.state_word>`), with a dot and the
  text colour when the state needs someone. A pill is for a state of at most two words
  that needs someone, and never on every row.
- **A row's acts.** The one act its state asks for is a text action (`<.button
  variant="link">`); the rest are in its ⋯ menu
  (`<.row_menu>` with `<.menu_item>`s, a heading and dividers between groups), which
  floats in the top layer so the table's scroll region never clips it. A choice of one,
  such as a person's level, is a set of `menuitemradio` items with what each means. A
  destructive item asks on its row, at a separate path (No modals, above); red is for
  that confirmation's button only. No bordered button on every row. Network access is
  the exception: Allow and Deny are icons and the row has no ⋯ menu (Lists, A
  destination).
- **Columns grow with the table**, not the screen: `from="sm" | "md" | "lg"` shows a
  column from 600, 1000 or 1300 px of the table's width (a container query), so a
  table in a narrow pane reflows as it would on a narrow screen.
- **A target** is its path in mono, with its system in faint type before it only where the
  same path is on more than one system (`<.target_name>`, `Apiary.Runs.shared_paths/2`).
- **One way to narrow a list**: views as tabs with their counts (`<.views>`), one search
  (`<.list_search>`), one Filter menu whose sections write the filters
  (`<.filter_menu>`), Sort (`<.sort_menu>`, its button naming the order in force:
  Newest, Denied first), the query field in mono, and the filters in force as removable tokens
  under the bar (`<.filter_tokens>`). Every choice is in the URL. No row of facet buttons;
  a rail never repeats a menu.

### The runs list and Network access

A long record is narrowed by filters written in the URL, never folded into groups the
reader has to open. The runs list (`ApiaryWeb.RunLive.Index`) and the workspace's Network
access (`ApiaryWeb.ConnectionLive.Index`, `/:org/:workspace/network`: every destination
the runs reached, what decided it, and the way to allow or deny it) are one flat list
each, and `Apiary.Runs.Filters` reads and writes every control of them. The page was
Connections: `/:org/:workspace/connections` and a run's `/runs/:run_id/connections` send
on to the new paths with their query, moved permanently (`ApiaryWeb.MovedController`). A
connection as a thing keeps its word: a row is a destination and the connections made to
it. The Policy page's hosts and paths are its Network access section, which links to the
page ("See what the runs reached"); the page's rule links lead to the rule there.
Network access also lists the harness fetches in a separate locked table
(`ApiaryWeb.HostComponents`), outside its counts, views, facets and rule options.

A target is filtered by the id Qory Apiary gives it, never by its system or its path:
`?target=tg_…`, several ids joined by commas for the runs of any of them, and
`?target=none` for the runs with no target. The ids are read with the address, in one
query scoped to the workspace (`ApiaryWeb.Narrowing`): an id that names no target of the
workspace is dropped, like any value the page does not know, and the page says the link's
target filter could not be read. An address of an older release, which named a target by
`system=` and a path in `target=`, is dropped the same way. A typed `repo:`,
`repository:` or `target:` takes a target's name, or its id. A name that names no target is search text, never an address: it
stays in the query (`?q=target:acme/nowhere`), the list matches nothing (no run on Runs, no
destination on Network access), and the line names it as typed ("Showing the runs of
acme/nowhere only.", "Showing acme/nowhere only."). A target chosen in its place, in the
Filter menu or the rail, takes the name out of the query and keeps the rest of the text.

The policy's lists of rules (`PolicyComponents.rule_list/1`, on the workspace's Rules tab
and on a target's Policy tab) are on the same pattern, their query read and written by
`ApiaryWeb.PolicyLive.RuleList`, pure over the rows the page holds: views All, Allowed,
Denied and Locked, each counted under the search and the other filters, the Rules tab's
count the All view's with nothing narrowed; "Find a host" with the qualifiers `seen:`, `paths:`, `by:` and
`source:` as tokens, sent as the reader types and read whole on Enter; one Filter menu
whose sections come from the rows' sources and people (an edition that adds rules of
another holder gives them a source, and the menu, the qualifier and the order take it);
Sort (the default order, Host, Most used, Recently added); pages of 50; and `?rule=`,
which Network access links with, landing on the page that holds the rule and marking it.
The list is the Network access section of its page: its header holds the heading, how
many rules, "See what the runs reached" and **Add rule**, the section's one primary
button, with a line under it of what the rules are; the search's bar keeps Find, Filter
and Sort. A reader who may not change the policy sees no Add rule and no row menus.

**A rule is added and changed on a page** (No modals, above), never in a line
over the list: New rule (`…/policy/rules/new`, a target's `…/tg_…/policy/rules/new`) from
Add rule, the empty list's Add a host rule and the top bar's New (Network access rule);
Edit rule (`…/policy/rules/:id/edit`) from a row's ⋯ Edit, for an allow and a deny alike
(`PolicyComponents.rule_form/1`). The form asks the goal first: "What should runs do?",
Allow and Deny as two radio cards that each say what they do; then Host, labelled with
its help under it; then "What this rule does", the rule read back in plain words as it
is typed (`PolicyLive.Reading`), a polite live region. An error is said under its field,
with its repair as a link (Use api.example, Show it); a refusal, a lock's or the
domain's, takes the read back's place above the foot. Add rule is never off: pressed
with an error, it moves the focus to the first field at fault. A pasted list of hosts
fills Host with the first and counts the rest beside its label; each is added in turn,
the page staying until the last.
A save goes back to the list as it was left, on the page that holds the rule, its row
marked and New in its version, the focus on its ⋯, with the flash that names the version;
Cancel goes back to the list as it was left. On Edit rule the host is shown, not a field:
another host is a new rule.
A target's Policy tab shows each rule's Source; the target rules come first and have the ⋯
menu's acts, the workspace's are read there and lead to the workspace's page. A rule of
the level above the workspace has that level's tile in its Source, which says whose it is;
the faint lock is a locked rule of the workspace's alone, what the Locked view counts.
The mode is a card above the tabs, the same on the workspace's Policy page, on each of
its tabs, the Document tab included, and on a target's Policy tab, above each of its
views (`PolicyComponents.mode_card/1`); a version opened from the History (the one in
force too) and the export, which state their mode, have none. It states the mode in
force: a honey tile with the mode's icon (a lock where a level above requires enforce),
"Mode: Enforce" as its heading, whose it is as a badge (Workspace default; Follows the
workspace, by its name, or Overridden; Required by the level), one sentence of what the mode
does and who follows it, and on the workspace's the record of the last 14 days with its
link. A member sees the card with no Change mode and the line that says who may.
The Document tab (`…/policy/document`, a target's `…/tg_…/policy/document`) is the document
in force under the card and the tabs: its version's number, In force and the version's
views, which stay on the tab. The document's bar is the tab's one place to take it away,
the code-block header's pattern: two small icon buttons on its right, Copy (the document
as served; its hint reads Copied while the copy is confirmed, which is said politely
too) and Download (the document as served, the bytes Copy copies, saved as
run-configuration.json; the export page's policy file stays on the export page), each
named by its hint, which opens under it, flush with its right edge. The tab has no Export;
the export page opens from the header's Export on the other tabs and from a version's
page. In the list of versions, on the tab and on each
version's page, the version in force leads to the Document tab and an older one to its
page. A change that makes a new version, Enforce or
Observe among them, shows the new version, its number and its mode there in place. A
target served the workspace's policy shows the workspace's version: in its list the
version in force leads to the target's Document view and the older ones to the
workspace's version pages, and Download saves the workspace's document.

Over the rules, the workspace's Rules tab lists the running runs that still follow an older
policy than the one in force (`#policy-behind`, `ApiaryWeb.PolicyLive.Behind`), while there
are any: "Behind the policy in force" with how many, and a row for each with the run, its
target, "On v2; v3 in force", since when, and What changed, which compares the two
versions. A run is listed once the policy has been in force for more than two of its
heartbeat intervals, and not while its heartbeats have stopped. The list is read with the
page and after a change to the policy, not as the runs change. One who may not read the
runs does not see it.

The policy pages confirm in place, never over the page:

- **A mode** is chosen, then confirmed, never switched at once. Change mode opens the
  choices in the card (`?confirm=enforce` lands with them open and Enforce picked): one
  option card per mode (Follow the workspace first on a target), each a native radio with
  what it does, the mode now marked Current. A pick only selects. A pick that is not the
  mode now asks under the options: the question, what it does and in whose runs (or that
  nothing changes today, and what changes from now on), for enforce what the last 14 days let
  through with no rule, each with its Allow; then one primary button that names the pick
  and Cancel. Escape, with the focus in the choices, cancels (the `PolicyPage` hook);
  saving or cancelling gives the focus back to Change mode, and the save is said in the
  page's status region. The choices stay open on another tab.
- **A rule's row** asks for its acts where they cost something: a Lock that would put
  a target rule out of force, and the Remove of a locked rule or of one a target
  overrides. The row becomes its `inline_confirm/1` (`rule_list/1`'s `confirming`): the
  question, what follows, Yes, lock or Yes, remove, and Cancel, which gives the focus back
  to the row's ⋯. A plain Remove, a Lock that holds nothing back and Unlock act at once
  and say so.
- **The keys**: `?` shows and hides the list of the page's keys, a panel at the top of
  the page (`#policy-keys`), not an overlay; Escape and its Close hide it.

**The export** (`…/policy/versions/:n/export`, and a target's
`…/tg_…/policy/versions/:n/export`) is a page, not a dialog: the top bar's breadcrumb ends
with Version n and Export and is the one way back, with no separate trail on the page; the
title "Export for a machine without a server" and what is exported (an h2 under a target's
title), the policy file with Download and Copy, the command for the
machine and the Forager file's egress section, each with Copy, the notes, and Done back to the
Document tab (a target's Document view), the version in force under the card. Only the
version in force is exported; another version's path sends on to it.

- **Views** are the runs list's All, Alive, Ended badly and With denials, and Network
  access's decisions, each counted under every other filter; All is current when no other
  is. Ended badly counts the runs that failed or were lost, except a run that stopped on
  a fault in Qory. The Filter menu's State section lists the seven states, Queued and
  Cancelling under their five families, each heading a checkbox for the whole family:
  Alive (Queued, Pending, Running, Cancelling), Ended well (Completed), Cancelled
  (Cancelled), Stopped (Stopped) and Ended badly (Failed, Lost). Stopped finds the paused
  runs and the runs stored `failed` that stopped on a fault in Qory, which read Stopped
  (`Apiary.Stages.StopCause.paused_condition/0`); Failed does not find those. The address
  writes Stopped `state=paused`. Cancelling is a run whose row reads "Cancelling"
  (`Apiary.Runs.Cancel.cancelling?/1`): a member cancelled it and it has not ended, a lost
  run until it is lost for good. It is found under Cancelling and counted there, and not
  under Running or Lost; Alive and the sidebar's count of runs
  alive count it and Ended badly does not, and the address writes it `state=cancelling`.
  The section's box (Find a state) keeps the states whose word contains what the reader
  types, in any case, under their families, and a chosen state stays. Queued is a pending
  run that waits in the queue for a machine (`Apiary.Runs.Run.queued?/1`): it has its run
  record and its number from the moment it is queued (`Apiary.Dispatches.Queued`), with no
  node and no registration; Pending is any other pending run. Newest first, the queued
  runs come first, newest queued first, then the rest. A queued run's row has the badge
  Queued with a hollow dot, its work item, its workflow and who started it, Started its
  queue time and Duration n/a. While the run waits on its model keys, the badge has when
  it starts after Queued and a "·", in the word's font, in plain text with no link
  (`Apiary.Runs.Waiting.starts_all/3`): "Queued · Starts at 14:00", or "Starts when Team
  sign-ins is valid." or "Starts after Night runs has a new value."; a long
  sentence wraps, so the State column stays narrow. The row reads only these waits, not
  the harness, the pools or the machine type, so the run's page may give another reason.
  Alive and the sidebar's count of runs alive count the queued runs, and the list follows
  a run queued, claimed or ended while it waits, without a reload. A cancelled or stopped
  run counts neither as ended well nor as ended badly. A filter of whole families shows
  their words ("ended badly", "stopped"), and an empty list of one family shows that ("No
  runs cancelled.", "No runs stopped.", "No runs stopped in the last 7 days."). A run
  stored under a state's older name counts and lists as its new state. A view's filter is
  not repeated as a token. The number that matches is a line over the list, only when the
  list is narrowed ("87 runs match"), in the list's status region (`role="status"`,
  `.q-status`), which is always rendered, empty and taking no place otherwise, so a screen
  reader hears what a view, a filter or a search left; while the list is empty, the region
  contains the empty state's title.
- **The search is a query** (`<.list_search live={false}>`, sent on Enter): qualifiers
  (`repo:` or `repository:`, the software domain's words, or `target:`, which every domain
  reads, `state:`, `runtime:`, `host:`, `machine:` (or `node:`), `machine-type:large`
  (the runs queued on that machine type), `workflow:analyze-ticket` (the runs of that
  workflow, by its id), `item:3` (a work item's number, `item:#3` too), `started:>2026-09-01`, `denied:yes`;
  `decision:`, `tools:`, `seen:` on Network access) become the URL's parameters and show
  as tokens, and the other words are the free text, `q`, matched as text without regard to
  case (a run's id, title or target; a destination's host or path). A run's id is the start
  of its `rn_` id, four characters after `rn_` at least, or of the run id on the machine, four
  hexadecimal characters at least; a run page's address finds that run. `state:` takes a
  state or a family (`state:completed`, `state:queued`, `state:ended_badly`). A word it cannot read is said in a notice, never dropped in silence. On Network
  access the field suggests the hosts in the list as one types (a combobox, at most 8,
  from the host filter's query, narrowed as the list is); choosing one adds `host:`.
- **The Filter menu has sections** (`<.filter_menu>` with `section`s): too many values for
  a menu, each section searches its values on the server over every value there is,
  fifty shown and more on asking, each counted under the other filters
  (`RunComponents.filter_options/1`). The runs list's Workflow section lists the workflows
  that the runs ran, by their names in the harness, else their ids, and sets `workflow:`; a
  run of several workflows counts in each. Its Work item section lists the work
  items of the runs ("#3 Say hello") and sets `item:`.
- **The rail** (`<.target_rail>`, from 1280 px) holds the targets with their counts under
  every filter but the target, in the list's unit: runs on the runs list ("Most runs"),
  hosts on Network access ("Most hosts"), as its views and its Filter
  menu's Target section count them. A search on the server, every target, the pinned ones
  first under Pinned (`counts.pins`), then the busiest twenty and "n more", the rail's
  headings under an `<h2>` for a screen reader so the outline never skips a level.
  Choosing one sets the target; below 1280 px the Filter menu's Target section does it,
  never both. The runs list shows its rail only where a run under the other filters has
  a target, or where a target is chosen; where every run is unassigned there is no rail.
- **A run is one line** (`<.runs_table>` with `Apiary.Runs.list_facts/2`), in the
  columns Run, State, Workflow, Work item, Started by, Runtime, Started, Duration and
  Denied. The state is a dot and its word for every state, Completed included; Cancelled
  shows its word muted and a grey dot. Run is the run's number ("29"), the link to its
  page, which covers the row; a screen reader hears "Run 29". Workflow is the name of the
  workflow the run ran ("Analyze request", "hello"): its newest session's, so in a shared
  run, a member's too, the session running or last run, else the workflow the claim handed
  to the machine, the run's harness walk's workflow; for a test work item's run always the built-in
  harness's, "hello"; only while that walk is resolved from the target's
  harness file, a setting or the built-in harness; empty for any other run (a walk pending
  or failed, a
  walk that resolved to no workflow, a run queued before walks were kept, a run of the
  step `prebuild` from before, a direct `qory run`). With the workflow model, the stage
  that placed the run is a muted line under it, "Build", a middle dot and "round 2" inside
  a loop, the stage alone outside one, only where the stage's name is not the workflow's
  id or its first word (Triage with triage-an-issue has none). Work item is "#3 Say
  hello", a link to the work item for a reader who may read work items; a work item that
  moved to another workspace shows its title alone, with no number, no link and no target;
  a run with none shows the title the run gave, with what it is about (its kind, a
  workflow's name where the kind is the workflow's id, and up to two subjects, as text)
  muted under it, else "No work item".
  Started by says how the run started: "Taken in by dana", "Taken in again by dana",
  "Attempt 2 of 3, after answers from dana", "Explore again by dana", "Test run by
  dana" ("Explore" there is the name of the run's stage; the two take in texts only for
  the run a take in queued, at the start of the first stage),
  "The workspace's process" (any other run the stage runner placed), "With sam" in its
  place for a run that a member has or had in a program on their computer, or "With you"
  for that member, "Queued again after a missing image", "qory run on a machine" (a run of no
  queue), each person by the short form of their address, "Former member" for one no
  longer there, else "n/a". Target (Repository in a software workspace) shows only where
  a run of the page has a target, from its start's labels, else from its work item in this
  workspace. There
  is no Host column; the Host filter stays, and the Machine or pool column (from 1300 px)
  names the instance's Qory Pool. Where the table is narrow the columns give way in
  this order: Runtime below 1100 px, Target below 1000, Started by below 900, which then
  shows muted under the work item. Below 640 px a run is a card: its number and its
  workflow (the number, a middle dot and the workflow's name; nothing after the number for
  "n/a") and its state; its work item; when it started and how long it ran; its denials
  when it has any. Another list of
  runs, such as a machine's recent runs, keeps the line it had: the title, else the id,
  the target after it, what the run is about under it, and Runtime and Host from 1150
  px.
- **A host is one line** (`<.connections_table>`, `RunComponents.connection_row/1`): its
  ports and paths are one row, its host in mono the only strong text; the requests to the
  run API are one row, named as the product is, last, with a reason only while a path's
  last attempt was denied. One that was asked to wait (`429`) is an attempt, not denied.
  Its runs and attempts are muted numbers; allowed and denied a thin split with its two
  numbers, the denied one red only when there is one, and the words for a screen reader; the reason of
  the last attempt one muted line, the rule in mono and nothing bold, whole on hover, a
  line under the host below 600 px of table. No tint and no decision mark. The host is
  never cut. Columns join as the table widens, so nothing is cut at the right: the reason
  and the attempts from 600 px, the last seen from 780, the runs from 840. A run's Network
  access tab draws the same row without the runs, its times the offsets inside the run;
  only the timeline's inline connections keep a glyph. A row's acts are two icons,
  Allow (a check in a circle) and Deny (the deny mark), each with a hint and the host in
  its name, in two fixed slots so they line up: only the one that would change something
  shows, both where no rule decides the host. They show on hover, on focus inside the row
  and while the row's panel is open, always on a touch screen, and at every width. There
  is no ⋯ menu. The host has a copy icon beside it (it copies the host), shown on row
  hover, on the icon's focus and while it says Copied, always on a touch screen. Where the
  rule in force is the one the reason names, its name links to it; where the level above
  decides the row, its "Main · denied" (or allowed) links to that rule; a row a rule was
  just added for ends its after line with Show the rule. A locked rule, the wall, a host
  no rule can name, a deny of the level above, and an allow only the level above can grant
  for a reader who may not change it there, and on Network access and a run's Network
  access tab a runtime's, an integration's or a model provider's host ("Allowed for every
  run") are a faint lock
  whose hint says why (who locked it and when, where known; the wall's reason); a locked
  rule's lock opens its
  refusal in place, with the way to the rule. Where only the level above the workspace
  allows a host, the row's reason says so in words, and Allow opens a panel that says an
  allow here would not be in force and leads to that level's New rule page with the
  host, where the edition gives one, for a reader who may change it there, and with the
  way back to this page (`back`, `c:ApiaryWeb.Edition.above_policy_link/1`); never a
  navigation on the click alone. A
  host opened by its chevron lists its paths under it, each id in a path replaced by
  `{name}` (`Apiary.Runs.PathPattern`), each pattern with its attempts, no heading, no box.
  A host row's Allow and Deny are for the host on every path. Each pattern has a row's
  Allow and Deny (`#<row>-p-<token>-allow`), named by the path its rule writes: the
  pattern up to its first id, then `*` (`/v1/runs/{run}/artifacts` writes `/v1/runs/*`),
  or the whole path where it has no id. Allow shows where that path is not allowed now,
  Deny where it is one of the paths the host is held to; a pattern of a row that has a
  lock has none. Its panel opens under it, names that path, and offers the targets that
  reached a path of the pattern; closing the host closes it.
  The default order, Denied first, puts the hosts whose last attempt was denied
  first, the most denied attempts first and then the most recently seen, as To
  review weighs them; the rest by when they were first seen, so they hold still.
- **A row's rule is asked for in place** (`RunComponents.rule_panel/1`), never in a
  popover, a dialog or a sheet: Allow, Deny and a locked rule's lock open
  a row of the table right under the row (`#<row>-panel`), in the page's flow, the
  row and its panel in the chosen row's tint. It holds the rule's form, its title ("Deny
  registry.example"), the paths a path rule would change, For (this target, or one target
  of those that reached the host, and the whole workspace, each with what it changes),
  when it takes effect, then its button, which says what it does ("Allow for the
  workspace"), and Cancel; or a locked rule's refusal with Show the locked rule and Close;
  or the way to the level above's policy with Cancel. The trigger says it is open
  (`aria-expanded`, `aria-controls`), never that it opens a dialog. The focus goes into it
  as it opens, on the option chosen (else the first), Close, or the way to the level
  above, and back to the icon that opened it as it goes, or, where it is gone, to the
  row's rule link, its after line's Show the rule, or its copy icon (the `RulePanel`
  hook); Enter sends the form once its button can,
  Escape cancels it wherever the focus is. One panel is open at a time.
- **Pages** of 25, 50 or 100 (`<.pager>`), "1–50 of 3,137", the page before and after named
  by the order (Newer, Older), and Jump to date on the orders by time.
- **The preview** is for 1920 px and more: a pane beside the list, a rule at its left and no
  card, of the run chosen (`?run=`, its number; its `rn_` id is patched to the number, and
  another value is dropped with a notice;
  the first row until the reader chooses one), with the
  last lines of its log as plain text for a reader who may read the log (`run.read_log`;
  without it, no line is read and the preview has no terminal). The preview of a run that a
  member has or had has the facts of its page: "With sam", or "With you" for that member,
  the runtime, Started, Duration, Process and Run id, with no terminal. The `RunList` hook tells
  the page the width, turns a row's click into a choice there, and moves it with ↑ and ↓;
  Enter or a second click opens the run. Below 1920 px a row is a link to its page.
- **Nothing to show** is an empty state with no table and no pages, in words and without
  a tile (`<.empty_state icon={nil}>`): what the filters hide, the last filter to remove
  ("Remove host:gpu-01") and Clear filters.

### Counts and their windows

A number the reader can compare across pages says its window, and the same number comes
from the same query wherever it is shown; where two pages count different things, their
words say so. The workspace's window is **fourteen days**:

- **Network access** reads `seen:14d` unless the reader sets a range, and says it as a
  token like any other (`Apiary.Runs.Filters`); taking it away leaves the widest window,
  `seen:90d`, which is said too and cannot be taken away, since the aggregate is bounded.
  The default window is no filter: the Filter menu does not count it. Its views count
  hosts, and a host with attempts of both kinds counts in each, which a line under the
  views says when it happens.
- **The overview's graphs** count today and the thirteen days before it, in the reader's
  time zone, and a day's column of Cost or Runs leads to the runs of that day.
- **The Policy page's** fact on the mode card and the enforce preview read fourteen days,
  so "See them" lands on the same numbers; a rule's use is its last fourteen days.
- **The targets index** counts runs, the share that ended well of those that ended well or
  badly (a cancelled run is in neither, nor is a run that stopped on a fault in Qory), and
  denied attempts over the same fourteen days, each column saying so; a **target's page**
  counts its denied hosts as Network access does, so its card and its Network access tab
  agree: a row is a host, the run API's requests one row named Qory Apiary.

Elsewhere a window is said where it is used: the runs list has none unless set, a key
is idle after thirty days.

## The overviews

The workspace overview (`ApiaryWeb.WorkspaceLive.Overview`, `OverviewComponents`) shows
what waits on the reader and how the workspace's work goes. `Apiary.Overview` reads it. The
names of the stages, the workflows and the results come from the workspace's process; the
page has none of its words.

- **The lists.** Left, **Waiting on you** and **In progress**; right, **Stopped** and
  **Done**. On a narrow screen the order is Waiting on you, Stopped, In progress, Done. Every
  open work item stands in one list, the test ones with the mark "Test", as on Work items.
  A test work item whose latest run passed stands in none, and Work items counts it as
  waiting for no one; its view of open ones still lists it. A row's title leads to the work
  item:

  | List | A row | How many |
  |---|---|---|
  | Waiting on you | the one act, a link: "Approve Plan", "Answer 2 questions", "Decide on Make", "Add what Make needs"; how long it waits | the oldest five, then "Show all 12" |
  | In progress | the stage; the workflow that runs, "Queued" or "with sam"; at a gate that waits for another system, the link to what it waits for, "Change request #31"; for one that waits for another person, the stage alone; since when | the newest five, then "Show all 9" |
  | Stopped | "Paused: a problem in Qory", "No machine can start Make", a machine with "1 work item waits" and "Last seen 1 h ago", a model provider that "Needs a new sign-in" or "Needs a new key" | all; no block while nothing stopped |
  | Done | the link to the result, by the name the process gives it; when | the newest five, up to eight beside longer lists, then "Show all" |

  Two columns end on one line: the rows on the left grow, up to 60 px each. The number
  beside Work items in the sidebar is the count of Waiting on you.
- **Last 14 days**: four graphs, a column a day, on the same days. Test work items and their
  runs are in none, nor in Where the work was. **Cost** has the
  average a day and the cost per work item done, and names the programs that report no
  cost: "At API prices, without 18 Codex runs." Where none is reported the figure is "–";
  a reported zero is "$0".
  **Runs** has the failed ones at the foot of each column. **Done** counts the work items
  finished. **Time to done** is their average, the agents' time and the waiting; the
  parts as shown add up to the figure as shown. The highest column carries its value.
- **Where the work was**: a bar for each stage in the process's order, then for each
  process that starts by itself, then for each stage that was taken out, marked "removed".
  One that only a trial version has, and that ran, comes after the others of its kind.
  Its segments are its workflows, the longest first. **Time**, **Runs** and **Cost** choose
  what the length means. By runs, a stage's figure counts each run once, and its workflows
  can add up to more. A workflow's name and figure stand in its segment where they fit,
  else behind the bar, as many as fit; the tooltip has the rest. With no work there is no
  block.
- **Colours**: `--q-agents`, amber, is the agents' work; `--q-waiting`, blue, is waiting;
  `--q-failed`, red, is failed. Names and figures are in the text's colours.
- **What a mark opens**: a day of Cost or Runs, the runs of that day; a day of Done or Time
  to done, the closed work items; a segment, the runs of its workflow in these days. The Runs
  list has the runs of test work items too, which the graphs leave out.
- **The tooltip** shows for the mouse and for focus. On a touch screen the first tap shows
  it and the second follows the link. A graph is one stop for Tab, and the arrow keys, Home
  and End move between its days. The mark's `aria-label` has the same words.
- **As a table** shows the figures of all the graphs as two tables, and **As graphs** goes
  back. The browser keeps the choice.
- **Live.** The page hears the workspace's runs and work items and reads again at most once
  a second, and once a minute for what only time changes. The lists, the days and the work
  are three reads: one that fails says so in its place.
- **With no work item and no run yet**, test work items that passed or ended and their runs
  aside, the page has "No work items yet" and **Open the Backlog**. A workspace in set-up
  shows its steps instead (Set-up, below).
- A reader who is not shown work items (the `factory` feature off, or no right to read
  them) has Cost and Runs alone, with no lists.
- Without the `factory` feature, a workspace no run has reached is one box: the steps from
  a machine to the first run, and a panel beside them. At step 1 an owner or admin has New
  machine, and New pool for one who may set a pool's limit too (`node.set_limit`). Step 2
  is "Connect it" ("Run one command on the machine, or generate a key for a CI or another
  system."). While it is current, it names the newest machine or pool with no active key,
  its name linking to that one's Access key tab. At step 1 the panel explains "Two ways to
  connect a machine", Generate a key in the browser's line ending "… this page shows the
  key's secret once, and you copy it into that system."; at step 2 it asks an owner or
  admin "How do you want to connect build-01?", with the two ways as rows, Connect with a
  command and Generate a key in the browser, a pool's Generate a key in the browser first,
  the buttons Get the command and Generate a key. Get the command there makes the command
  in place, as on the tab: the panel shows the real command with Copy, "It works once,
  until 14:32. This is the only time it is shown." and "Waiting for build-01 to run it.",
  with the notice when the server's address is a loopback one. For a machine or pool whose
  choice leads to a gateway, the tab's notice "Runs of build-01 go through the gateway
  edge-01, at https://edge.example.com." (with "edge-01 has no active access key, so it
  isn't connected." while it holds none) shows above the command, which carries `--via`
  and the gateway's URL, and the line on a private certificate authority under it, as on
  the command's page. Generate a key opens the machine's Generate a key page. A member
  reads who connects it, and Go to Machines. At step 3 the panel reads "Listening for the
  first run. build-01 verified 2 min ago." alone. No placeholder command shows anywhere.

An organisation's overview lists its workspaces one line each, six at most and a link to
all, with its people and details as lines beside them; Details has no link to the
settings, which the sidebar's foot, Organisation settings, leads to on the same page. A
workspace's line shows how many of its runs are in progress, pending or running ("No run
in progress", "2 runs in progress"), the runs per day as small bars, named "Runs per day
in the last 14 days", the count of runs, the denied network connections, and when its
last run started; the band's hint, "Runs and denied network connections in the last 14
days", covers the run and denied counts. Each figure shows once: a workspace that never
had a run shows "No run yet" alone, and one whose runs all started before the 14 days
shows "0 runs" and its last run, with no bars.

## Targets

A workspace's targets have an index and a page each, GitHub's organisation repositories
and repository page in the target's words (`ApiaryWeb.TargetLive.Index`, `…Show`; the
reads are `Apiary.Targets`'s, the looks `ApiaryWeb.TargetComponents`'s).

- **The notation.** A target is its path in mono (`<.target_name>`); its system goes
  before it, faint, only where the same path is in another system of the workspace
  (`Apiary.Runs.shared_paths/2`), and always on the target's header and crumb. A run's state
  is a dot and its word (`<.state_mark>`), the dot alone for a run that completed, never a
  pill.
- **The index** (`/:org/:workspace/targets`, width `list`) is narrowed the way every list
  is (Lists, above): views with the workspace's counts (All, Active this week, Never ran),
  one search, one Filter menu (System, Activity, Policy, Pinned) and Sort (Last run, Name,
  Most runs in 14 days, Most denials in 14 days), with the filters in force as tokens under the
  bar. A filter is a qualifier of the search (`forge:` in the software domain, `mode:`,
  `activity:`, `is:pinned`; `ApiaryWeb.TargetLive.Query`): the menu writes it, and one
  the reader types becomes a token on Enter, never half typed. All of it is the URL; a
  value the page does not know is left out. A row is one line on the row spec: the
  reader's ★, the path the title, the last run as a dot and a time (its word unless it
  completed), a 14-day sparkline of runs with their number, the share that ended well of
  those that ended well or badly (lifted to the text colour below 80 %; red is for denials
  only), the denied
  attempts of the same fourteen days in red when there are any, and the policy mode only where the target overrides it. Pages of 50.
  Below 600 px of table the last run is a line under the path. It reads in one query
  bounded by the fourteen days, and re-reads at most once a second as runs land, changing
  the rows it holds in place.
- **A target's page** is `/:org/:workspace/targets/:target_id`, by the target's public id,
  `tg_…`, never its system or its path (`target_path/3`): Overview at the bare address;
  with `security`, `…/policy` with the policy's paths after it (`/history`,
  `/document`, `/versions/:n`, `/export`, `/rules/new`, `/rules/:id/edit`); and with
  `secrets`, `…/variables`. An id the
  workspace does not have, and a tab the reader may not read, are not found. The header
  shows the target in its notation (its path, its system before it only where two
  targets share the path) with the reader's pin, one muted line (its runs since it was first
  seen, its last run, and its mode only where it overrides the workspace's) and Open on the
  system when the system is a host name; the breadcrumb ends with the section, a link to the
  index, and the target, then on a version of its policy `Version 3` and on its export
  `Export`, as on the workspace's Policy.
  - **Overview**: two cards, each one list, the few with a link to the many (its last
    runs; the destinations it was denied in 14 days, each with a faint barred circle,
    never red), beside a plain About column (the
    system and path, when it was first seen and by which run, the same path elsewhere,
    its runs a day, its machines and runtimes). A run that lands is counted, never
    inserted, and comes in when asked.
  - **Environment**, a card of Overview in a workspace whose domain has environment
    images, for a reader who may read the workspace's work items
    (`Apiary.Environments.section/2`): one line per CPU architecture of the instance's
    machine types, headed "amd64 machines" or "arm64 machines", with what a run of the
    target on that architecture starts in, whichever pool takes it. With one
    architecture, the card shows one line, and on an instance with no machine type, one
    line with no heading. That is the image, "built" and when, and "from"
    and its commit; "The pool's default image."; "Runs wait until this target's
    environment image is built." while no image serves the target, as its next run builds
    it; or "Runs use the pool's default image: this target no longer has an environment
    set." A line adds "A build is running." while a run of the target that builds
    the image for that architecture is claimed or handed over, until its build is over
    (once its report is recorded, at its first session's start when no report has
    arrived, or at its end when its report has arrived), and the last build's failure, such
    as "The last build failed.". With no pool the card reads "No
    pool serves the workspace of this target."; with no environment set, "This target has
    no environment set, so runs use each pool's default image."; on an instance without a
    registry, "Set `QORY_REGISTRY` on the server to build this target's environment image.
    Until then, runs start in the pool's default image." to an instance admin and "Runs
    of this target start in the pool's default image." to anyone else. The card has no
    button: a target's image builds again when its `environment_ref` changes, when the
    registry has lost it, when the pool's prebuild image changes, and at the first run
    after it is 7 days old. The line keeps the image and its date while that run builds,
    and after a build that failed.
  - Its runs and its Network access are the workspace's lists narrowed to it
    (`/runs?target=tg_…`, `/network?target=tg_…`).
  - **Policy**: the target's view of the policy (`ApiaryWeb.PolicyLive.Target`): its
    mode card (Follow the workspace, by its name, Observe or Enforce, and whose the mode
    is), the rules in force for it on the list pattern with their Source, and
    its history and document as views under the page's tabs. Its old paths, `/policy/targets/:target_id/…`, send on here
    (`ApiaryWeb.TargetMovedController`).
  - **Secrets and variables**, with `secrets` (`…/secrets` and `…/variables`, each form
    and confirmation at a path after its view's): Workspace settings › Secrets and
    variables at the target's level (`ApiaryWeb.SecretLive.Index`), its two tabs, Secrets
    and Variables, under the target's tabs. It lists the target's secrets and variables
    alone, with New secret, its changes and New variable and Change value as pages and
    each deletion on its row. It has no lock, Targets column or model
    provider keys, and its Variables view no Filter menu. The tab
    opens on Variables. A run's line that asks for variables links here.

  A tab is a separate mount; a tab another page's module answers is handed the page's
  parameters, events and messages while it is open.
- **Pins** are per person (`target_pins`): the ★ of a row and of the header, and the
  sidebar's Pinned group.

## Machines

A workspace's machines and pools are where its runs run (`ApiaryWeb.NodeLive.Index`,
`…Show`; the reads and changes are `Apiary.Nodes`'s). A **machine** is one computer that stays registered, such
as `build-01`; a **pool** is one or more machines that use the pool's access key, which
run up to its machine limit, or any number without one. A
**gateway**, the third kind, is a machine that runs go through: an address the runs of its
machines and pools may go through, as each chooses
(`Apiary.Gateways`); its key enrols the gateway and registers no run. The kind is chosen when one is made and never changes. Each is
named in a path by its public id, `nd_…` for a machine, `np_…` for a pool and `ng_…` for a
gateway. Machines is an entry of the workspace's sidebar, in Record after
Targets (`#nav-nodes`, for a reader of `node.read`); the list, the page of a machine, pool
or gateway and the New forms pass `nav={:nodes}`, so it is the current entry on all of
them. The old addresses under `/:org/:workspace/nodes` redirect, `301`, to the same
address under `/machines`, with what followed `/nodes` and the query.

- **The state** of a machine, pool or gateway is never Online or Offline (`ApiaryWeb.NodeComponents.node_state/1`).
  A machine is **running** while it has a run alive by the lost-run check's rule
  (`Apiary.Runs.Liveness.alive/2`): running means "not yet lost". A machine shows
  "Running"; a pool says "3 of 10 running", or "3 running" without a limit; one that runs
  nothing says "Last seen" and a time that ticks, or "Never seen" until a machine of it
  reports. Once a pool's machines are pruned, a day after they were last seen, "Last
  seen" is when one of its keys, revoked ones too, was last used; "Never seen" is for one
  with no machine and no key ever used.
- **The list** (`/:org/:workspace/machines`, width `list`) is on the list pattern (Lists,
  above): machines and pools first, then the heading Gateways with the workspace's
  gateways, the organisation's gateways and the Qory Gateway; one line each, its name the title with its public id beside it in `q-side`,
  and the state word Default beside the workspace's default gateway, its kind in words
  only for a pool ("Pool") and a gateway ("Gateway"; a machine, the usual kind, shows
  nothing), its state, and from `md` the Forager version it last reported. Under a pool's line, its
  running machines as indented lines (name, id in `q-side`, "Running since", its run),
  ten at most, then "and 12 more", which leads to the pool's page; a pool's machine shows only
  while it runs, and a machine added alone has no such lines, its line being the machine. The views are
  All, Running and Not running (`?view=running`, `?view=idle`), counted under the search
  and the kind; one search, `?q=`, words of a name or an id ("Find a machine, pool or gateway by its name
  or id"), and the Filter menu's Kind, Machine, Pool and Gateway (`?kind=node`,
  `?kind=pool`, `?kind=gateway`), each a token under the bar; Sort by Name
  or Last seen (`?sort=seen`: running first, never seen last). Owners and admins have
  **New machine**, **New pool** and **New gateway**, side by side and alike, in the
  header; with none of any kind yet, the empty state, "No machines yet", offers the first
  two, and tells a member that an owner or admin adds machines. New pool, in the header
  and the empty state, is only for one who may set a pool's limit too (`node.set_limit`),
  as making a pool needs it; one who may not reads "Add a machine for one computer that
  stays registered." in the empty state, in place of the sentence that offers a pool.
- **New machine and New pool** are pages of the Machines section at separate paths,
  `/machines/new` and `/machines/new-pool`, on the pattern of a form page (Settings, A form is a
  page, above) in the `read` width: the workspace's sidebar, the breadcrumb ending
  `Machines / New machine` (Machines a link back to the list), the page's heading
  (`QoryUI.Page.page_form/1`, no Back link) and one sentence of what the kind is, with
  "You can't change the kind later"; then the form, a name (it takes the focus), and for a
  pool its machine limit (a whole number up to 10,000, or empty for none), and its foot,
  Add machine or Add pool with Cancel back to the list (`page_form_foot/1`). One who may
  not set a pool's limit (`node.set_limit`) and opens `/machines/new-pool`, or whose Add
  pool is refused, is sent to the list with "Ask an owner or admin to add the pool.
  Adding a pool needs the right to set its machine limit.", or, where the edition has a
  sentence on who sets the limit (`c:ApiaryWeb.Edition.who_may_sentence/2`), that
  sentence and then "Adding a pool needs the right to set its machine limit." Once the
  workspace has a gateway, a machine's and a pool's form ask its **Gateway** too, a select
  (`NodeComponents.gateway_field/1`): Default gateway, offered only while a default
  resolves for the workspace, and then the one the form starts on; Direct, which it
  starts on otherwise; and each gateway by name; under it, which gateway the default is.
  **New gateway** (`/machines/new-gateway`) is the same page with a name and a URL, its
  hint saying where the URL points (the machine that runs qory gateway), what a URL may
  be, and that the gateway's Settings change it later (`NodeComponents.url_hint(:new)`;
  the Settings field's hint, `url_hint(:settings)`, leaves that last sentence out), and
  Add gateway. A refused save stays on the page, the
  error under its field, in core's words (a URL's, or a gateway's, such as "has no
  default gateway"); adding one opens its page on Access key with a
  flash, where its machine gets its key.
- **The page of a machine or pool** (`/machines/:node_id`) has a header (its name and public id, then
  one muted line: its kind, its state and who made it when) and its tabs, the operational
  side first and Settings last, set apart at the bar's right end
  (`NodeComponents.node_tabs/1`, on `PageComponents.page_tabs/1`). Overview and Settings
  are patches of the one LiveView; Access key, between them, is a separate LiveView
  (`/machines/:node_id/access-key`, `ApiaryWeb.NodeLive.AccessKey`). **Overview**: a machine
  as Forager reports it (running since when,
  its run and Forager version, or when it was last seen) or a pool's running machines on the
  list pattern with "3 of 10 running", the runs that did not start at the machine limit, the
  pool's line to contact support once machines past the bound of 256 new ones a day went
  unrecorded, the sentence that each machine there is what
  Forager, run with the key, reports itself as, and its recent runs (`runs.node_id`,
  for a reader of the record) with the way to all of them on the runs list (`?node=`),
  each saying so while nothing has reported, then About (kind, id, machine limit, who
  made it), which leads to Settings; and **Settings** (`/machines/:node_id/settings`), its few
  sections listed in the page, never as a second column (Settings, A machine's): General,
  whose pool's limit is disabled, with "You can't change the machine limit." under it,
  for one who changes the machine or pool but may not set its limit (`node.set_limit`), and
  whose danger zone's Delete machine… (Delete pool… for a pool) expands its
  confirmation in place (Settings, The danger zone) at `/machines/:node_id/settings/delete`:
  what is lost, then Delete build-01? with Yes, delete and Cancel, no field to type, Cancel
  taking the focus.
  Deleting a machine or pool takes it out of the list, frees its name and keeps its runs in
  the record. One the workspace does not have, or a deleted one, is not found. A machine's
  and a pool's About has a Gateway row: Direct; Default gateway, then the gateway it is now
  (a link to its page, with its URL); or the gateway it is set to. Its Settings' General
  chooses it, as the forms do, once the workspace has a gateway or the machine or pool
  is not direct.
- **A gateway's page** has the same header, with a Default badge beside the public id of
  the workspace's default, and the same tabs. Its Overview leads with Gateway: its URL
  with Copy, and Default, "This workspace's default gateway." or "Not the default.", with
  Make default (`Apiary.Nodes.make_default_gateway/2`, `node.edit`) for one that is not,
  which moves the mark at once with a flash; then its recent runs and About, without
  running machines or a machine limit. Its Settings' General changes its name and its URL.
  Delete gateway… is confirmed in place as a machine's is, with a gateway's sentence;
  a gateway that machines or pools still point to, or that runs still go through
  (`{:gateway_in_use, …}`), is not deleted: the confirmation folds, and under the line an
  error notice says why (`NodeComponents.in_use_words/2`): "Machines and pools use this
  gateway: build-01, spot-runners. Point them to another gateway or to direct, then delete it.",
  and for runs going through it, where the refusal names any, "Runs are going through
  this gateway: run #15 in Main, run #16 in Main. Delete it once they end.", or both in
  one notice. Each run's number links to its page where the reader may read runs there.
  It names the first five of this workspace, then "and 3 more", which counts those of
  other workspaces too, never named.
- **An organisation's gateways** (`ApiaryWeb.NodeLive.Gateways`, `/:org/gateways`) are
  offered only where an organisation may have more than one workspace
  (`NodeComponents.organisation_gateways?/0`, from `c:Apiary.Edition.limits/0`); with one,
  the Gateways entry of the organisation's sidebar (`#nav-gateways`, after Audit log, for
  a reader of `node.read`) and New gateway in the New menu are not there, and the paths
  are not found. The list, on the list pattern, says under its heading whose machines and
  pools can use them (`c:ApiaryWeb.Edition.gateway_reach_sentence/2`, `:intro`), then a row a gateway:
  its name and public id, its URL from `sm`, Default beside the organisation's default,
  and Connected, Yes or No by whether it holds an active key. Owners and admins have **New
  gateway** (`/gateways/new`), a form page as a workspace's New gateway is, which opens the
  gateway's Access key tab. A gateway's page is a workspace gateway's page under
  `/:org/gateways/:node_id`, with its Access key and Settings tabs, the breadcrumb and the
  sidebar's current entry Gateways (`nav={:gateways}`). Its Overview adds who can use it
  (`:who_can_use`) and who uses it now, "Machines and pools in Acme › Main, Acme › Build use it
  now." or "No machine or pool uses it now." (`NodeComponents.using_words/2`), naming only the workspaces
  the reader reaches, then "and 2 more workspaces"; the organisation's default reads
  `:default_row`. Its deletion is confirmed in place, naming the organisation, and a refusal names
  the machines, pools and runs of the workspaces the reader reaches and counts the rest
  (`NodeComponents.in_use_words/3`).
- **A workspace's Machines and an organisation's gateways.** Machines lists the
  organisation's gateways under the heading Gateways, after the workspace's, each with
  "Set for Acme" (`#node-<id>-level`), linked to its page, and Default beside the gateway
  the workspace's default resolves to. A machine's or pool's Gateway select groups the
  gateways by level where there is more than one, "This workspace" first, then its
  organisation, then the instance, in the order their defaults resolve
  (`Apiary.Gateways.levels/1`), and its hint shows whose default it is: "this workspace's
  default", the organisation's name, or Qory Apiary for the instance's. Who manages the
  machines is the core's sentence unless the edition gives one
  (`c:ApiaryWeb.Edition.nodes_managed_by_sentence/1`); the machine limit's refusal and
  hint ask `c:ApiaryWeb.Edition.who_may_sentence/2` for `node.set_limit`, "You can't
  change the machine limit." when it gives none.
- **Access key**, a tab of a machine, pool or gateway. A machine or a pool whose choice
  leads to a gateway (`Apiary.Gateways.chosen/1`) reads, at the top of the tab, on the
  command's page, Key for a machine and a key's Forager file, an info notice: "Runs of build-01 go through the
  gateway edge-01, at https://edge.example.com.", and, while the gateway holds no active
  key, "edge-01 has no active access key, so it isn't connected."; one on Default gateway
  while no gateway is the default reads "No gateway is the default now."; a direct one
  reads none (`NodeComponents.through_gateway/1`). The command and the Forager file point
  at Qory Apiary, through that gateway: the command carries `--via` and the gateway's URL,
  and the Forager file a `via` line (`Apiary.AccessKeys.via_lines/1`); a direct machine or pool, a
  gateway, and one on Default gateway while no gateway is the default see neither. A gateway's Access key tab has the same
  layout, worded for a gateway: its key enrols the gateway and registers no run. While it has no active key, owners and admins read
  "How do you want to connect build-01?", "build-01 connects to Qory Apiary with a key.
  Choose one of two ways to give it one." (a pool's: "spot-runners connects to Qory Apiary
  with a key; its machines share one. Choose one of two ways to give it one."), and
  two options of equal weight, side by side from `md`, stacked below it, of one height
  (`items-stretch`), each its icon and title, "Choose it when …" in the body colour, what
  happens in two muted sentences, then the same four facts in the same rows (a `dl` of two
  columns, the labels faint: Key made, Secret, By hand, Needs), a waiting command where
  it is the command's, and one button at the foot (`mt-auto`), so the buttons line up.
  No steps, no code, no variable and no Copy. **Connect with a command**: "Choose it when
  you can open a terminal on build-01: a laptop, or your server.", "You get one
  command to run on build-01. It carries a one-time code, not a key, which works once
  within 15 minutes. qory makes the key on build-01, sends Qory Apiary only its public
  half, and saves everything else there itself.", Key made "On build-01, by qory", Secret
  "Stays on build-01; it is never shown", By hand "Nothing", Needs "A terminal on
  build-01", then Get the command. **Generate a key in the browser**: "Choose it when
  build-01 runs in a CI job, or on a machine you can't open a terminal on.", "This browser
  makes the key, and Qory Apiary receives only its public half. The next page shows the
  secret once, with everything else the machine needs, for you to set where build-01
  runs.", Key made "In this browser", Secret "Shown to you once, for the machine's or the
  CI's secret store", By hand "The key's ID, its secret, Qory Apiary's public key and
  address", Needs "This page open over HTTPS", then Generate a key. A machine lists the
  command first, its button primary; a pool lists Generate a key in the browser first. A
  member reads, under "Connect build-01", "build-01 has no key yet, so it isn't connected
  to Qory Apiary. An owner or admin connects it." A command not yet run shows
  in the command's option, above its button, or its row under Add a key: "A command is waiting to be run
  on build-01.", "D got it at 14:17. It works once, until 14:32. It was
  shown once: if it's lost, cancel it and get a new one." and Cancel the command…,
  confirmed in place ("Cancel the command from 14:17?", Yes, cancel it and Keep it); its
  button becomes Get a new command. There is no list of codes. With keys, the tab lists
  them under Keys, with a count, one card each, headed by its label and Active or Revoked:
  Key ID, `ak_…` with Copy, since the ID can always be seen again, Added ("Connected with
  a command by D, …" or "Generated in a browser by …", D being the person's letter),
  Secret (where the key's secret is), Last used ("Not yet" while unused) and Fingerprint,
  and an active key's **Forager file**, for everyone who reads the machine or pool, and Revoke…,
  confirmed in place. A workspace's key unused for 30 days or more says so beside Active,
  "Never used in 34 days" or "Not seen for 45 days", to one who may revoke it. A key
  whose record doesn't match its integrity code says so on its card: "… It can't be used." Under the keys, Add a key says how to move to a new key, add
  it either way and then revoke the old one, and offers the two ways as compact rows, in
  the same order, each its title and its "Choose it when …" line, with its button. At two keys, the most a machine or a pool has, it has no
  buttons, only "build-01 has two keys, the most a machine can have. Revoke the one it no
  longer uses to add another." A member sees the keys and none of the actions. At the foot, once
  it has an active key, **Configure a machine** (`#node-configure`), for everyone,
  at the limit too, at most 46rem wide: "A machine connected with the command needs
  nothing more: qory saved all of this on it. Don't set these again there; qory refuses a
  key ID or a public key set twice." and "With a generated key, set these where the
  machine runs qory.", then four numbered steps (`q-steps`): 1 "Point the machine at Qory Apiary." ("In the Forager
  file. It is required: without it, qory ignores the three variables below.",
  `forager.yaml` with Copy lines; a pool's "Point the pool at Qory Apiary.", a
  gateway's "Point the gateway at Qory Apiary."; behind a gateway "Point the machine at Qory
  Apiary, through edge-01.", the text adding "via sends every request to Qory Apiary through edge-01.",
  and a pool's "A starter that reaches Qory Apiary directly can leave via out.", the
  lines ending `via:` / `url: https://edge.example.com`), 2 "Set Qory Apiary's public
  key." ("QORY_APIARY_PUBLIC_KEY.
  The same for every machine connected to this Qory Apiary.", the value with Copy), 3
  "Set the key's ID." (with one active key, "QORY_ACCESS_KEY_ID." and its ID with Copy;
  with two, "QORY_ACCESS_KEY_ID: the ID of the key the machine uses, on its card
  above."), 4 "Keep the key's secret in a secret
  store." ("QORY_ACCESS_KEY_SECRET. It was shown once, when the key was generated, and is
  never shown here. If it is lost, generate a new key and revoke the old one.", text
  alone, never a value or a Copy).
- **Connect build-01 with a command** (`/machines/:node_id/access-key/new-code`, owners and
  admins; its crumb is Command) is where Get the command leads. The click makes the
  enrolment code at once, with defaults: no label hint, so
  qory names the key after the machine's host name; there is no form. The page shows the
  whole command, `qory access-key enrol https://apiary.example.com` and the code, wrapped,
  with one Copy command. For a machine or pool whose choice leads to a gateway, the command
  carries `--via` and the gateway's URL before the server's address (`qory access-key
  enrol --via https://edge.example.com https://apiary.example.com` and the code), the
  description reads "The command connects build-01 by itself, through the gateway
  edge-01: it makes the machine's access key there, saves it, and writes Qory Apiary's
  address and public key and the gateway's address into the Forager file. The secret
  never leaves the machine.", and a line under the command reads "If edge-01's
  certificate is signed
  by a private certificate authority, add --via-ca-file and that authority's PEM file."
  (`NodeComponents.via_ca_line/1`). An address in the command with a character a shell
  acts on is single-quoted (`NodeComponents.shell_word/1`). For a machine or pool that has or had a key, the command carries
  `--replace` (`qory access-key enrol --replace https://apiary.example.com` and the code,
  `--replace` before `--via` when both),
  shown and copied alike, with the line "It moves build-01 to a new key. The old key keeps
  working until you revoke it on the Access key tab." under it while a key is active, or
  "It moves build-01 to a new key." alone once every key is revoked; a code waiting
  unused does not count. Then "It works once, until 14:32, 15 minutes from when you got
  it. This is the only time it is shown." and "Waiting for build-01 to run it. This page
  shows when it is connected." The code is never shown by itself, and the page never
  names it. When the machine runs the command, the page turns, live, to "build-01 is
  connected. Its key arrived at 14:20 and is active.", with the Key and its Fingerprint,
  and "qory printed a fingerprint on build-01 when it ran the command. If it isn't this
  one, revoke the key on the Access key tab." When the server's address
  (`ApiaryWeb.Endpoint.url/0`, from `PUBLIC_URL`) is a loopback one, such as
  `http://localhost:4100`, a notice says "Machines can't reach this address. … Set
  PUBLIC_URL to the address machines use, and the command will carry it."
- **Generate a key for build-01** (`/machines/:node_id/access-key/generate`, owners and
  admins; at the key limit it goes back to the tab with "build-01 holds two keys already.
  Revoke one before you add another.") is a form page: "This browser makes a key for
  build-01. You see its secret once, to copy into your CI's secret store, or the settings
  of the system that runs it; Qory Apiary receives only the public half. The key's ID stays on
  the Access key tab." (a pool's ends its first part "… or the settings of whatever runs
  the machines"), then one field, Name of the key, filled in with its name (then
  `-2` when a key has that name), its hint "Shown on the Access key tab, so you can tell
  its keys apart.", and Generate key ("Generating") with Cancel.
  The browser makes the Ed25519
  key (the `GenerateKey` hook) and sends Qory Apiary the name and the public key alone;
  the form has no other field. Where the browser can't make one it says why and Generate
  key stays off: "This browser makes keys only on a page served over HTTPS. Open Qory
  Apiary over HTTPS, or connect the machine with a command." or "This browser can't make
  an Ed25519 key. Use a current Chrome, Edge, Firefox or Safari, or connect the machine
  with a command."; a key lost on its way says "The connection to Qory Apiary dropped
  before the key was confirmed, and its secret is gone. If a new key shows on the Access
  key tab, revoke it, then generate another." Anything sent beyond the name and the public
  key, a name holding a secret, or a public key that does not decode as one, goes back to
  the tab with "The key wasn't added. Try again.", and nothing is added.
- **Key for build-01** (`/machines/:node_id/access-key/keys/:key_id/generated`) is what
  Generate key leads to, with no flash: "Do these where build-01 runs. Only the secret
  can't be seen again.", the notice "**The secret is shown once.** …", then four numbered
  steps, each value with Copy. 1 "Store the secret." ("In the secret store of the system
  that runs build-01, such as your CI's.", `QORY_ACCESS_KEY_SECRET`, tagged "secret ·
  shown once"), 2 "Set the key's ID." ("It stays on the Access key tab.",
  `QORY_ACCESS_KEY_ID`), 3 "Set Qory Apiary's public key." ("The same for every machine
  connected to this Qory Apiary. It stays on the Access key tab.",
  `QORY_APIARY_PUBLIC_KEY`, the pin as JSON), 4 "Point the machine at Qory Apiary."
  ("In the Forager file. It is required: without it, qory ignores the three variables.", the
  three lines `gateway:`, `server:` and `url: https://apiary.example.com` with Copy
  lines; behind a gateway as Configure a machine's first step says). The server's address and public key are the instance's, the same for every
  organisation, workspace and machine; the key comes from `APIARY_SIGNING_SECRET`. Then Done
  back to the tab ("Once you leave this page, the secret is not shown again."). The secret
  is the browser's alone: the server renders its place empty, and the page that made the
  key fills it. Opened again, the page has no notice, no Copy for the secret and no line
  beside Done; where the secret was, "Not shown: only the page that made the key held its
  secret, and this one was opened again. If you didn't copy it, revoke build-01 and
  generate another key." The browser decides which (the `GenerateKey` hook): the server
  renders both hidden, alike for every visit, and never the secret; the page shows the
  notice, the secret's Copy and the line beside Done while its slot shows the secret, the
  "Not shown" line while the browser holds nothing for the key, never both. A page joined
  again after a dropped connection keeps the secret and its Copy. It is the page of an
  active key the reader made in a browser while they
  may add keys; another key's address goes to its Forager file, a revoked one's back to the
  tab.
- **Forager file for build-01** (`/machines/:node_id/access-key/keys/:key_id/forager-file`, an
  active key's alone; a revoked one goes back to the tab with "build-01 is revoked.") is a
  page, not a dialog, which an active key's card opens with **Forager file**: "The Forager
  file's lines for this key. Nothing here is secret." (a generated key's: "What build-01 needs,
  besides the secret. Nothing here is secret.") What follows depends on how the key came. A
  key connected with a command: the `forager.yaml` lines the command wrote (the `server`
  section, each line marked: `url` `# Qory Apiary`, `access_key_id` `# this key`,
  `apiary_public_key` `# Qory Apiary's public key`, the pin in YAML's flow form), "Only
  the key ID is this key's. The address and the public key are Qory Apiary's, the same for
  every machine connected to it.", and "The key's secret is on build-01, in
  ~/.config/qory/access-key-secret, where the command saved it. It has never been on a
  screen." A generated key: four numbered steps. 1 "Keep the secret in a secret store."
  ("It was shown once, when the key was generated, and belongs in QORY_ACCESS_KEY_SECRET
  in the secret store of the system that runs qory. If it is lost, generate a new key and
  revoke this one."), 2 "Set the key's ID."
  (`QORY_ACCESS_KEY_ID=…` with Copy variable), 3 "Set Qory Apiary's public key."
  (`QORY_APIARY_PUBLIC_KEY=…` with Copy variable, then "The same for every machine
  connected to this Qory Apiary."), 4 "Point the machine at Qory Apiary." (`gateway:` /
  `server:` / `url:` with Copy lines; behind a gateway "Point the machine at Qory Apiary,
  through edge-01.", "via sends every request to Qory Apiary through edge-01." and a
  pool's sentence above it, the lines ending `via:` / `url:`). A command key's lines
  behind a gateway end with `via:` and its `url`, marked `# the gateway edge-01`. Done
  goes back to the
  tab, the focus on the link.
- **Clear machine** (owners and admins, `node.clear_instance`) is a text action on a
  running machine and an item of each row's ⋯ menu on a pool's; at
  `/machines/:node_id/instances/:instance/clear` (the id of the machine's row in
  `node_instances`), or, for a machine with no row, at
  `/machines/:node_id/runs/:run_id/clear-instance` (an open run's `rn_` id: the page links
  its newest open run, and the address accepts any open run of that machine), never
  the machine id Forager reports, that line, or that row in
  place of its cells, is the confirmation, no dialog (`<.inline_confirm>`): "Clear
  build-01? Clear this machine if it stopped without reporting that it stopped. Another machine can then
  start at once." with Yes, clear and Cancel; a machine that does not run now confirms at
  the top of the running machines. Its open runs are marked lost, which is not final: a heartbeat
  that counts within three intervals of its arrival brings a run back.
- **Live**: the list and the page read again on `{:nodes_touched, workspace_id}`
  (`Apiary.Nodes.topic/1`) and on a `{:run_changed, run}` of a run on a machine or pool, at most
  every 250 ms, and every 15 seconds, since a machine stops running without an event.
- **Where a run ran**: the run page's details show Machine or pool (linked, or "(deleted)")
  and Machine id (its name and id) beside Key, and so does the runs list's preview, each only
  when the run has one; the runs list takes `machine:`, and `node:` as before (a public id,
  or the name of a machine or pool in use), and has a Machine or pool column from 1300 px
  (`q-rl-c5`) where the workspace has machines or pools.
- **Members** read the list and every tab, without New machine, New pool, Clear
  machine or the danger zone; Settings shows its fields disabled under one line that
  says only owners and admins change them, and the deletion's or the clearing's path
  sends them back with why.

## Widths

Every page starts at the same left edge, 32 px from the sidebar, or from the second column
where it stands beside the page (24 px below 1024 px, 16 below 768); nothing is centred in
the space beside it. `width` is one of three:

- `list` (the default): fluid, up to 1680 px, for the lists and the overviews. A list
  page with a rail or a preview pane beside its list takes `work` and caps itself at
  1680 px (`.q-lp`); from 1920 px an open preview is the one thing that takes more.
- `work`: fluid, with no cap, for a work surface such as a run.
- `read`: a 720 px column, for forms and settings; prose inside anything keeps 72ch.

A thing's tab bar (`.q-tabs`) sticks under the top bar and bleeds to the page's gutter
(`--q-gutter`). The frame is set in the content's sizes, never smaller: a sidebar item and
a tab 14 px and regular, the current one medium (and a tab's underline honey, the current
step); a count 12 px in the sans face, a tab's in a filled pill and a tab's denials red
words without one; a pinned target 12.5 px mono; an entry of the second column 14 px, in the column and in
its disclosure alike.
The classes of the shell are in `ui/priv/css/frame.css`, in `ui/priv/css/sidebar.css` and in `app.css`'s shell block, and they are
`@layer qory`: a Tailwind display utility on the same element loses to them, so the shell
hides its parts on phones in that block.

## The set-up

The set-up is the pages a person goes through before the console: the set-up link
(`/setup/<code>`), the sign-up, an invitation, Connect Qory Apiary
(`/instance/set-up?step=<adapter id>|mail`) and the workspace set-up: the kind cards, on
the empty organisation overview `/<org>`, and the template cards on New workspace
`/<org>/workspaces/new`, each a link to its template's page
`/<org>/workspaces/new/<key>`, whose Create workspace
creates the workspace, then each step a page of the workspace,
`/<org>/<workspace>/set-up/<step>`. Each step has its URL,
so a reload or a link opens that step. The signed-in pages show the top bar and no
sidebar, but for the kind cards, the template cards and the template's page, which show the organisation's sidebar, and the steps of
a workspace that exists, which show the workspace's sidebar; the pages read signed out use `Layouts.set_up/1`, a header with the product's
mark and the theme menu.

- **The kind cards** (`SetUpComponents.kind_cards/1`) come before the workspace set-up:
  on the organisation's overview (`/<org>`) while it has no workspace, under "What will
  your first workspace do?", and, without the feature `factory`, on New workspace
  (`/<org>/workspaces/new`), under "What will this workspace do?". There is a card for the
  default type of workspace, and one for each other type whose template the Qory harness has
  (`SetUpComponents.card_domains/0`), "Software factory" the one, each with the type's name,
  its summary and an arrow, as the type's newest
  version shows them (`Apiary.Processes.type_texts/1`). The whole card is one link to the
  type's page, named after the type. Each card is 20rem wide, or the column's width where
  the column is narrower, and a further card wraps to the next line. A person who may not
  create the first workspace sees "An owner of Acme creates the first workspace." in place
  of the cards. The cards show no indicator: the count starts at the step Name, in the
  sidebar's group Set up.
- **The template cards** (`SetUpComponents.template_cards/1`) are New workspace
  (`/<org>/workspaces/new`) with the feature `factory`, under "What will this workspace
  do?": the same card for each template, in groups under a heading each. "Qory harness"
  has the Software factory card. "Shared harness" has the templates of the harness repository
  the organisation shares, "Assigned harnesses" those of the sources an instance admin
  assigned to it, and "Connected repositories" those of its connected repositories, for a
  person `harness.save` allows (`Apiary.Stacks.Sources.listed/1`). A card of the last two
  groups shows the label of its repository under the summary. A group with no card and
  no line is not shown. The page reads each repository once the page is connected, at most
  4 at a time, and each group shows "Reading harnesses…" until its repositories are read.
  A module that is not a template, modules past the first 20 and a repository that cannot
  be read have a line in their group. Where the person has used their 10 reads of a
  minute, the page keeps the cards it has, shows "The list continues in 12 seconds. Qory
  Apiary reads at most 10 harnesses a minute for one person.", and reads the rest when the
  minute ends. A shared harness that runs hide shows no address: it is "the shared
  harness". Where the organisation has as many workspaces as the edition allows, New
  workspace is headed "New workspace", with no question, and shows the edition's line in
  an information notice in place of the cards, and nothing is read: "This instance
  allows one workspace per organisation, and Acme has it."
- **The template's page** (`WorkspaceTypeLive`, `/<org>/workspaces/new/<key>`), for the
  people New workspace is for; its breadcrumb is the organisation, New workspace, then the
  template's name. The Qory template's key is `qory.software`. With `workflow_model`, the
  stages a new workspace starts with fill the window on the view-only canvas (The stages
  canvas), and a 24rem side panel beside it has the template's name as the page's
  heading, its summary, "How it works" with its description, "Stages" with "The workspace
  starts with the stages shown. After you create it, owners and admins can change them in
  Workspace settings › Workflows.", the harness line "Harness: Qory harness, stack software"
  (with the feature `factory`), and **Create workspace** under the text. Without
  `workflow_model` there is no canvas: "How it works" takes the main area, and the side
  panel has the name, the summary, the harness line and Create workspace. **Create workspace** creates the workspace, named after the
  template ("Software factory", then "Software factory 2"), and opens its step Name.
  Workspace settings › Workflows > Details then shows its harness with its stack and the
  commit its process came from: "Harness: Qory harness, stack software, commit 4960195",
  or "Harness: Qory harness, stack core" for a workspace made with no template. Workspace
  settings › Harness shows the same harness in the rows Source and Stack.
  The page shows nothing of the workspace limit; at the limit, Create workspace shows the
  edition's line as information.
  A template of a harness repository has the key `<prefix>.<module>`, split at the first
  dot. The page reads the repository, shows "Reading harnesses…", then the canvas or "How
  it works" from the template's process, its name, summary and description, and the harness
  line "Harness: acme/harness, stack support" (for a shared harness that runs hide,
  "Harness: shared harness, stack support") where the Qory page has it. Once the read has
  succeeded, **Create workspace** shows. It creates the workspace from the template the
  page read, named after the template, makes no second read, and opens its step Name. At the
  limit it shows the edition's line as information. Where the source is no longer offered,
  New workspace opens with "Nothing was changed. Try again."; a template whose process,
  artifact types or name is refused shows the module, the repository and what to change.
  A read that fails shows its reason and a link to New workspace; a module that gave no
  template opens New workspace. A key of no template
  place, and any key but `qory.software` without the feature `factory`, is a page that
  does not exist.
- **The frame** (`SetUpComponents.frame/1`) has three parts: the steps indicator, the
  form, and an `<aside>` with what the step does, headed "About" and the page's topic,
  such as **About harnesses**, styled as a settings page's column (`.q-context`): the
  muted colour, no box.
  From 1280 px they stand side by side, 220 · 480 · 320 px with 48 px gaps, from the
  page's left edge. From 1024 px the indicator is a bar on top, and
  the form and the aside stand side by side, 480 · 320 px. Below 1024 px the aside goes
  under the form. In reading order the aside comes after the form. Steps done in another
  system, such as an adapter's set-up in a new tab, are a numbered list in the aside,
  headed by where they happen ("In the new tab", "On GitHub"); the form never repeats
  them.
- **The steps indicator** (`SetUpComponents.steps/1`) lists the steps that
  `SetUpComponents.steps_for/3` builds for the person and the instance, after the
  result of `c:Apiary.Edition.set_up_steps/2`: the instance's steps, under Connect Qory
  Apiary, and the steps an edition adds. Above it: "Step 2 of 3" and a progress bar,
  never a count of the steps left. Each step has its mark: a filled check when done, a
  ring in the primary colour and `aria-current="step"` when current, a dash and
  **Skipped** under a step passed over. Each step done or skipped is a link to that step
  where it has a page, before the current step or after it; Your account is not, and on
  the pages read signed out, only Invitation is. An edition's note about a step goes
  under its name. Below 1280 px the indicator is a bar, "Step 2 of 3: Mail", with **All
  steps**, a disclosure that opens the list; Escape closes it. A page with one step
  shows no indicator, and nor does a step of a workspace: its sidebar's group Set up
  lists the workspace's steps.
- **The group Set up** (`Layouts.app/1`) is at the top of the workspace's sidebar, under
  the link up to the organisation, until the test run passes
  (`SetUpComponents.workspace_set_up/1`): "Set up · 3 of 7", then each step of the
  flow, a link to its page, with a filled check when done and the page's step current.
  The rest of the sidebar stays. Steps open in any order.
- **Back** (`SetUpComponents.back/1`) is the first button at the form's foot, left of the
  primary one, and opens the step before the current one; its `aria-label` names that
  step ("Back to Mail"). A step with no page before it, such as the one after Your
  account, has no Back. It is the one Back at a form's foot in the console: a step has
  no Cancel, since there is nowhere to go back to but the step before. A step opened
  again shows what was saved there and can be changed. The step Name has the workspace's
  name in a field, with its address under it as text, which follows the name; once the
  name typed gives another address, a warning says which address stops working; under
  it, "Type: Software factory". **Save and next** renames the workspace. A person who may
  not rename it sees the name, read only, with **Continue**. The type can't change.
- **The chooser** (`IntegrationComponents.chooser/1`), with the `factory` feature, is a
  separate page of the workspace's set-up, the step current in the group Set up:
  `/<org>/<workspace>/set-up/<sources|destinations>/choose?grant=<id>`, opened
  by **Choose** on a card of Work sources or Destinations
  (`IntegrationComponents.grant_card/1`). Its title is “Choose repositories · GitHub ·
  acme”, in the adapter's word for its collections, with the count, such as “3
  selected”, beside it under **Only selected**. Its **Back** returns to the step without
  saving, and **Save**, the primary button, saves and returns to the step. Workspace
  settings › Work sources and › Destinations open the same chooser inside the settings,
  at `/<org>/<workspace>/settings/choose?step=<sources|destinations>&grant=<id>`, with
  the step's section current; there **Back** and **Save** return to the settings page.
- **A workspace in set-up** opens at its overview: with the `factory` feature, until its
  test run passes, every link to the workspace leads to the overview, which shows "Finish
  setting up Main", each step with its state, a line under its name, and a link to its
  page, and **Continue: Model**, to the first step that is not done
  (`SetUpComponents.workspace_set_up/1`). The line is a done step's value where one is at
  hand (Name the workspace's name, Work sources the integrations by name, Destinations
  the repositories by name or, from 3 on, "3 repositories", Model the model as its step
  shows it chosen, Harness "Qory harness" or the harness repository, Machines the
  pool), read for the person as the step's page reads it, "Starts one run to check the
  set-up" for Test run, else the step's page's heading ("Where does work for Main come
  from?"), also for a value the person's step page does not show them
  (`SetUpComponents.step_note/3`). A person who may not take the next step's action, as
  its page checks (`SetUpComponents.changes_step?/2`), reads "Main is being set up", "Owners and admins of
  Acme finish the set-up.", and the steps with their state, with no **Continue**. The
  organisation's overview shows "Set-up: 3 of 7 steps" under the workspace's name.
- **The link up** is the first line of the workspace's sidebar on every page of the
  workspace: the organisation's name, with an arrow up, a link to `/<org>`. The
  breadcrumb keeps its link to the organisation.

## Components

A page composes components; it never writes a custom button, input, table, modal or
badge. Those of the shared look are in `ui/` ([its README](../ui/README.md)): `QoryUI.Core` has the
mark, messages, buttons, tooltips, badges, the theme choice and icons, `QoryUI.Form` the fields
and a form's foot, `QoryUI.Lists` tables, menus, filters and a confirmation in place,
`QoryUI.Page` the main column, a page's header and a form's page, `QoryUI.Frame` the frame, the
top bar and its menus, and the side menu, and `QoryUI.RichText` a translated sentence with
markup in it. The console's general ones are in
`ApiaryWeb.CoreComponents` (`core_components.ex`); the
ones a group of pages shares are beside them: `RunComponents` for the runs list (its
Filter menu's sections, the rail, the pager, the runs table and the preview), the run page
and Network access, `RunPageComponents` for the run page,
`PolicyComponents` and `OverviewComponents` for theirs, `PageComponents` for the patterns
every page is built from inside the frame, and `SettingsComponents` for the settings'. A
look a second page needs becomes a component, or an attribute of one, not a copy.

- **`QoryUI.Page.page_header/1`**: a page's title (its one `<h1>`, `tabindex="-1"`), one line
  of what it is for and its actions. `page_form/1` with `page_form_foot/1` is a form as a
  separate page, its title, one line and the form, with no Back link in its header, since
  Cancel at its foot and the breadcrumb lead back (a link at a page's foot that names where
  it leads stays where a page has one). `context_column/1` is a form with an `<aside>` beside
  it, headed "About" and the page's topic, such as **About models**, and labelled by that
  heading, in the muted text with no box (A form is a page, under No modals).
- **`ApiaryWeb.PageComponents`**: `page_tabs/1`, a thing's
  tabs (a target's, a machine's, a run's), links, Settings, where the thing has it, last and
  set apart at the bar's right end, and a settings section's
  (`place="section"`, in the flow, wrapping); `settings_page/1`, a page of a level's
  settings, whose sections the frame lists (Two levels, under The shell); and
  `not_on_runs/1`, the one plain line a page over a workspace's secrets, variables or
  integrations says, in the page's sentence (`inner_block`, required): the component adds
  no words. With the feature `factory`, the Secrets tab and the organisation's Secrets
  page say "A run receives these secrets when it starts. A change reaches the next run.",
  and without it, nothing; the integration pages, "A run
  receives only its security policy."; the workspace's Variables tab, "A run receives these variables when
  it starts. A change reaches the next run."; the organisation's Variables page, "A run
  receives the variables that its workspace and target inherit from this organisation, as
  they are when it starts. A later change reaches the next run." and the line that Qory
  Apiary keeps the variables and works out what each workspace and target inherits.
  A software workspace reads "repository" for "target" in both sentences. Under the line,
  on every view of both Variables pages (`variables-agent`), a muted line says "The agent
  reads every variable."; New variable's name hint on both pages, and on a target's tab,
  says "Letters, digits and _, starting with a letter or _.". On the workspace's New
  variable, a name on Forager's deny list warns "PATH is on the list of names that no
  run receives.", and an `AGENT_` name whose name without the prefix is on it warns
  "GITHUB_TOKEN is on the list of names that no run receives, so no run receives
  AGENT_GITHUB_TOKEN."; the row of either says "No run receives it".
  The guides say it so: A run receives the secrets and the variables when it starts.
- **`<.button>`** has the variants `primary`, `default`, `ghost`, `danger`,
  `danger-ghost` and `link`, and renders a link styled as a button when given `navigate`,
  `patch` or `href`, unless it is `disabled`: a disabled one is a `<button disabled>`
  whatever its path, never a link that still focuses and patches to itself (the pager's
  Newer on its first page). `primary` marks the one main action of a screen. `loading_text` is
  the gerund ("Saving") the button shows, with a spinner and `aria-busy`, while its form
  submits; the button keeps its width.
- **`<.input>`** is every field but the sign-up page's new password; with `prefix` a text
  input shows, in mono before the value and as one field, what the value completes: the path of the
  organisation before a workspace's slug. A caller's `aria-describedby` is merged with the
  field's descriptions (its hint, its errors), never replaced by it.
- **`<.input type="choice">`** is a select whose options each have a title and a line
  under it (`%{value:, title:, subtitle:}`), where a native select would join the two in
  one line of text. It is a button, styled as a select, that shows the chosen option's
  title and subtitle, or the `prompt` in the faint colour. Options may come in groups,
  `{heading, [option]}`, such as Source's linked repositories, assigned sources and
  public address: each heading shows above its options, an empty group's too, and the
  radios stay one radio group, each described by its heading and its subtitle. An option
  with `disabled: true` shows faint and cannot be chosen, such as Reading… while a list
  loads; the keys pass over it and its radio is never sent. The button opens a panel in
  place, under it and in the flow, never a dialog (No modals, above): a native radio
  group named like the field, so the form sends the value as it sent the select's, and
  `form/3` in a test sets it as it sets a select. The chosen option has a check mark;
  the radios' circles are hidden, and the row shows the focus ring. The `Choice` hook
  (`ui/priv/js/hooks/choice.js`) has the menus' keys (below): a click opens the panel and
  leaves the focus on the button; Enter, Space and ArrowDown open it and focus the
  search box, else the chosen radio, else the first. The arrow keys move among the
  radios and check them, as radios do; Enter or Space, or a click on an option, chooses
  it, closes the panel and returns the focus to the button. Escape closes it and puts
  back the option chosen when it opened; with none chosen then, it keeps the one checked
  since, as a form with no value for the field would send no key for it. Tab and a click
  elsewhere close it and keep the choice. Without a search box a letter goes to the next
  option whose title starts with it. The button's `aria-expanded` and `aria-controls`
  point to the panel, its name is the label and the chosen title and subtitle, and each
  option is described by its subtitle; an error marks the button `aria-invalid` and
  describes it, so a failed submit focuses the button. Above eight options, or with
  `search`, the panel has a search box that narrows the options in the browser by title
  and subtitle, keeps the chosen option and any marked `keep` in view, hides a heading
  none of whose options show, and says the count across every group in a polite status,
  or that nothing matches. The box has no name and the hook stops its input events, so
  it never sends a change. The hook sets the panel's `hidden`, the button's
  `aria-expanded` and the hidden options, which a patch leaves alone
  (`JS.ignore_attributes`), and the box sits in a `phx-update="ignore"` block, so the
  patch that answers an arrow key's change leaves the panel open and narrowed.
- **`<.new_password_fields>`** is a new password and its confirmation, as the sign-up page
  asks for them without mail, and a password link's page. The server never writes a password back: each input is the
  browser's (`phx-update="ignore"`) and drawn without a value. Its errors are drawn under
  the input, outside it, and mark it (`aria-invalid`, `aria-describedby`) as they come and
  go.
- **Forms** are `novalidate`, every one, plain `<form>` and `<.form>` alike: the browser
  neither checks a field nor shows a validation bubble, and the server answers a field that is
  wrong with an error under it (`<.input>`'s, tied to it by `aria-describedby`), in the
  page's words. A field keeps what helps a person, `required`, `type="email"`, `inputmode`,
  `autocomplete`, for assistive technology and a phone's keyboard; so a check the browser
  made is the server's too. A whole number is a text field with `inputmode="numeric"`,
  not `type="number"`, whose value the browser empties when it is not a number.
  `test/apiary_web/novalidate_test.exs` fails for a form without the attribute.
- **`<.command_line>`** is a terminal command for the person to run:
  the command of a provider's `key_help`, such as `claude setup-token`, the enrol command on
  the set-up's Machines step, and `mix docs` on the page `/docs` shows where the docs are
  not built. It shows the command on a separate line in code font, with an icon button whose
  tooltip and name are Copy command, Copied once it has copied the command, its
  whitespace trimmed. The component adds no prompt sign.
- **`<.external_link>`** is every link out of the console: it opens in a new tab, with
  `rel="noopener noreferrer nofollow"`, an icon that shows it leaves and "(opens in a new
  tab)" for a screen reader. A url is a link only when it is absolute `http` or `https`
  with a host and no user name or password (`external_url?/1`); anything else, or none,
  is the same words as text, so a url from a record is never a `javascript:`, `data:` or
  relative link.
- **`<.inline_confirm>`** is a confirmation in place (No modals, above): the question,
  one muted sentence of what happens, the act's button and Cancel, on one line that
  wraps. The group is named by its question and described by its sentence (`<id>-sub`),
  so a screen reader reads what happens, "This cannot be undone." included. Cancel takes
  the focus as it shows and Escape cancels; both lead back by `cancel`, a patch or a JS
  command. A table shows one in place of the cells of the row
  named by `confirming` (`<.table>`'s `confirm` slot), tinted the error's soft colour
  when its button is red, neutral otherwise: one cell across the row, its content sticky
  and as wide as the table's box (`q-confirm-view`), so that in a table wider than its
  box the question and its buttons stay in view however far it is scrolled sideways, and
  Cancel takes the focus without scrolling the question away (`rule_list/1`'s row is the
  same). A danger zone's line wraps it with what is lost and the field to type
  (`SettingsComponents.deletion_confirm/1`), its button Yes, delete, Deleting while it
  acts, unless the act names other words (`confirm_label` and `busy_label`, which
  `danger_action/1` takes too). There is no modal component.
- **Menus** are daisyUI dropdowns under the `Menu` hook, whose trigger is the button with
  `aria-haspopup`, or, for a disclosure, the one with `aria-controls` and `aria-expanded`
  (the filter chips, Filter, Jump to date): a click opens and leaves focus on
  the trigger; Enter, Space and ArrowDown open and focus the first item, ArrowUp the last;
  the arrows wrap, Home and End go to the ends, Escape closes and returns focus. The items
  are not tab stops (`tabindex="-1"`, as `<.menu_item>` renders them): Tab closes the menu
  and moves on from its trigger. A field inside a Filter section keeps a field's keys, and
  ArrowDown from a section's search goes to its first option. With
  `data-float` the list is a popover in the top layer, placed under its trigger, so no
  scroll region clips it (a row's menu, a list's Filter and Sort). A menu that holds a
  form, such as the runs list's Jump to date, stays open while the page answers it, and
  the page closes it once the form did what it asked: `push_event("menu:close", %{id: id})`.
- **`<.table>`** is a scroll region, focusable and named by its `label`, which
  is required, so a wide table scrolls inside the page and never the page sideways; its
  rows follow the row spec (Lists, above). A column of icons has a header for a screen
  reader (`sr_label`). A settings section is not a named region, so its list
  is the one landmark with the section's name.
- **Tooltips** (`.tooltip` with `data-tip`) take no box while hidden, so a right-hand one
  never widens a phone's page; shown, they wrap at 36ch or the window. Escape hides the
  one under the pointer or focus until the pointer leaves or focus moves (`ui/priv/js/page.js`).
- **`<.avatar>`** draws a first letter on a circle. In a list of people it sits beside the
  person's address, decorative and hidden from screen readers. In a line of text it stands
  for the person (`email`): the first character of the address, upper case, as an `<abbr>`
  whose tooltip and accessible name are the address, with the address also in visually
  hidden text, so the line reads aloud as "Locked by priya@example.com on 3 Oct.". The
  `<abbr>` is a tab stop, except inside a link or a row that opens (`in_link`), where its
  tooltip opens when the link or the row has keyboard focus. The reader's letter has the
  account menu's colour and its tooltip "dana@example.com (you)"; a line that says "you"
  keeps the word. Two people of one letter look alike, and the tooltip tells them apart.
  A deleted account is the words Former member, with no letter. A tooltip or a label is
  plain text, so it names the person by the whole address.
- **`<.row_menu>`** is a row's ⋯ menu; `<.views>`, `<.list_search>` (or
  `<.host_search>`, a combobox that suggests hosts), `<.filter_menu>`, `<.sort_menu>` and `<.filter_tokens>` are a
  list's controls; `<.state_word>` says a
  row's state in words; `<.sparkline>` draws runs a day.
- **`<.empty_state>`** says what is missing and offers the one next step. Where it titles
  the page (`heading="h1"`), its title is the page's `<h1>` and takes the focus as a
  header's does (`tabindex="-1"`).
- **Icons** are Heroicons through `<.icon>`, in two styles. Nav and object icons are the
  24 px outline, `hero-<name>`: the sidebar's entries and pins, the top bar, menu items,
  tabs, toolbar buttons (Filter, Sort, Export), find fields, a Filter menu's sections,
  empty states, and an icon that stands for a thing (a target, a run, an access key, a
  workspace). They are drawn at 18 px in the sidebar, 14 px in a Filter menu's sections
  and 16 px elsewhere. Small glyphs are the solid micro, `hero-<name>-micro`, at 12 to 16
  px: check, x, chevrons, arrows, the deny mark, lock, warning, plus, and a row's mark, a
  badge's or a timeline node's. The current navigation item changes its background, weight
  and ring and its icon takes `accent`; the icon never turns solid. A name is written out
  whole in the source, so Tailwind generates its class. Where a domain names its icons
  for a change request's states (`c:Apiary.Lingo.Domain.change_icons/0`), `<.icon>` also
  draws the six Lucide git icons in `assets/vendor/lucide/icons/`, as `lucide-<name>`,
  at 16 px; `Apiary.Lingo.Domain.change_icon/2` gives a state's icon and colour, and
  every other domain gets the general Heroicons.

The styles of the shared look are in `ui/priv/css`, and those of this application alone in
`assets/css/app.css`, which imports them. Overrides of daisyUI are in `@layer utilities`,
wrapped in `:where()` so a Tailwind utility on the element still wins; the classes a group
of pages owns are in `@layer qory` and start with `q-`, clear of daisyUI's names.

An edition adds to a core page only in the places the page gives it: a slot
(`ApiaryWeb.Extension`), a section of the organisation's settings (`ApiaryWeb.SettingsComponents`)
or of the Instance, or an entry of the navigation, of New or of the account menu
(`ApiaryWeb.Edition`). What it renders there links to the edition's pages, which handle its
events; a page whose behaviour differs is the edition's page at the same path.

A component does not ask `Apiary.Features` what the instance serves or the reader is
shown: the page asks with its scope and passes the answer, as the connection row's `security` attribute does. What
Forager reported is untrusted: a component interpolates it and never passes it to `raw/1`.

Untrusted Markdown that a page shows formatted is the one named exception:
`SourceComponents.body/1` passes it to `raw/1` as HTML that is sanitised last, on the
server, with an allowlist of tags, attributes and URL schemes, after every other change.
Links are `https` only, and any other link is its words. An image is never shown: it
becomes a link to it, and raw HTML is not rendered. Task boxes and tables get words for a
screen reader. Show as written shows the text as written, with invisible characters
dropped and control characters shown as U+FFFD, except tabs and line breaks, which it
keeps, interpolated, and plain text is only ever interpolated.

### Storybook

In development the components have a storybook, at `/dev/storybook` of the dev server
(<http://localhost:4100/dev/storybook> under `mix phx.server`): `phoenix_storybook`, a
dependency in dev and test only, whose backend is `ApiaryWeb.Storybook`
(`storybook/storybook.ex`). The core's router mounts it where `:dev_routes` is set and the
library is there (`ApiaryWeb.Routes.storybook_routes/0`); a release, and an edition's
router, have none of it.

A story is drawn with the app's components and stylesheet:
`assets/css/storybook.css` imports `app.css` and adds `storybook/` as a source, so a class
only a story uses (an icon the app does not draw, a layout utility) is generated there and
never in the app's stylesheet. The `storybook` Tailwind profile builds it, and the dev
server watches it (`config/dev.exs`). The header's theme menu draws the stories in `qory`
or `qory-dark`, set as `data-theme` on each story's container. The storybook loads none of
`app.js`, so a hook (`Menu`, `CopyToClipboard`) does not run there: a menu draws its
trigger but does not open.

To add a story, write `storybook/<folder>/<name>.story.exs`, a module
`ApiaryWeb.Storybook.<Folder>.<Name>`:

- `use PhoenixStorybook.Story, :component`, with `function/0` (the component, such as
  `&ApiaryWeb.PolicyComponents.rule_mark/1`) and `variations/0`, `%Variation{}`s and
  `%VariationGroup{}`s; `template/0` wraps each in the markup it needs, a table's row
  in a table;
- or `use PhoenixStorybook.Story, :page` with `use Phoenix.Component` and `render/1`, for
  a composition such as Foundations / Icons.

It renders the real component with neutral sample data, `ApiaryWeb.Storybook.Sample`
(`acme/shop`, hosts under `example.com`), and an attribute a page computes is computed as
the page computes it (`RuleList.list/3`, `Common.list_path/2`). A story's words are plain
English, not Gettext: stories are compiled outside the extraction and ship in no release.
In test every story is compiled with the backend, and `test/apiary_web/storybook_test.exs`
renders every variation and every page in both themes, so a story that a change to a
component breaks fails the suite. The dev server compiles a story when it is opened, and
reloads the page when one changes.

## Colour and themes

`ui/priv/css/theme.css` defines two daisyUI themes, `qory` (light, the default) and `qory-dark`. The
script in the page's head (`QoryUI.Page.theme_script/1`) sets `data-theme` from the theme menu (Auto, Light or Dark,
kept in `localStorage`); Auto follows the system, and without JavaScript the
`prefers-color-scheme` block does the same. The dark theme is designed separately, not
inverted.

- **Colours are tokens.** Beside daisyUI's theme colours, the `--q-*` custom properties
  are exposed to Tailwind as `line`, `line-strong` and `line-field` for borders, `muted`
  and `faint` for secondary and tertiary text, `ring`, `code`, `overlay`, the soft fills
  (`primary-soft`, `success-soft`, `error-soft`, `info-soft`, each with `-content`),
  `accepted`, the purple of an accepted change request beside `success`, `warning` and
  `error`, `caution`, an amber that reads as an icon on the light page, where `warning` is
  too light, the lanes, the terminal and the chart series; and as the shadows `xs`, `pop`
  and `modal`.
  A template names a token, never a literal colour. A new token is defined
  in all three places: `[data-theme="qory"]`, `[data-theme="qory-dark"]`, and the
  `prefers-color-scheme: dark` block for a page without the script. With tokens a
  `dark:` variant is rarely needed. Faint text reaches 4.5:1 on the page and the
  sidebar, not on a fill: the current view's pill, a rail's current target, the current
  version and a row marked by `?rule=` redefine `--q-faint` as `--q-muted`, so every faint
  word on them is drawn muted.
- **Honey is for one thing.** `primary` marks the main action of a screen, a checked box,
  the current step and the mark. It is too light to be text on the light theme: links and
  the active navigation icon use `accent`. A radio's and a checkbox's outline is the
  field's border colour (`--q-border-field`, 3:1 on the page, where `primary` is 2:1);
  `primary` is their checked fill, the outline then a darker `primary`.
- **Colour marks a state, never a mood,** and is never the only carrier: a badge has its
  word, an error its icon and sentence, a connection in the timeline its glyph and word,
  a destination's denied number the words of its split.
- **A running run's dot and its words agree.** A running run's dot pulses blue while the
  run is alive, and is amber and still once it is quiet: no heartbeat for longer than its
  interval (`ApiaryWeb.RunComponents.quiet_for/2`). On a work item's page, the status
  words under the title and a block's words that link to a running run (`head_ref/2`,
  `place_ref/2` of `ApiaryWeb.WorkItemComponents`) are blue, and amber with the dot; the
  same words for any other run are `accent`. On the Work items list, each row whose mark
  is running has the same dot, for a run of the workspace the list shows
  (`ApiaryWeb.WorkItemLive.Workflow.row_liveness/2`). The list listens on no run: while a
  row's mark is running, it reads the runs' heartbeats again every 5 seconds, in one
  query, so a run that starts running after the list loaded gets its dot. On a work
  item's page, the dot under the title follows the run of any stage, as on the list.
  A row whose mark is running, of a work item that a member has in a program on their
  computer, names them after its status: "Running · with sam", "Running · with you" for
  that member. In any other state the row reads as without them.
- **Borders on the page, shadows in the air.** What rests on the page has a 1 px border
  and at most `shadow-xs`; only what floats (menus, toasts, tooltips, the palette, the
  drawer) has a real shadow.

## First paint and live pages

**The first paint is never blocked.** A mount reads only what the shell and the top of
the page need; every other region is read with `assign_async`, `start_async` or
`stream_async` and shows a skeleton until it lands. These are the ones of
`ApiaryWeb.Async`, which `use ApiaryWeb, :live_view` imports in place of LiveView's, so
the read logs under the page's organisation and workspace. A later read keeps what is on
screen until the new data arrives, and a read that fails says so in a sentence.

**Rows are patched in place, and nothing moves under the reader.** A live page follows
its context's topic and applies what arrives at most every 250 ms. Every row has a
stable DOM id taken from the record (`run-#{id}`), never an index, so a change to a row
on the page updates that row and nothing else. A row that did not exist when the reader
arrived is never inserted above what they are reading: the page says it in words instead
("1 new run", or the new-items pill, `<.new_items>`), and the reader asks for it. The run
timeline is a stream: the `LiveEnd` hook tells the LiveView whether the reader is within
240 px of the end; there new items append, anywhere else the pill counts them, and the DOM
never holds more than 600 items.

**Times tick in the browser.** A relative time, a clock or a running duration is a
`<time>` with the instant in `datetime` (ISO 8601, UTC), a `data-tick` kind (`relative`,
`clock`, `duration`, `seconds`) and the server's now in `data-now`; `<.relative_time>`
and `<.duration>` render them. The `Ticker` hook re-renders every one from a single
interval, once a second, paused while the tab is hidden, and counts on the server's clock
rather than the browser's. It writes in the words and locale the server put on `<body>`,
and in the time zone the element names (`data-time-zone`, the one the server rendered it
in), else the body's, so the server never re-renders for a clock. The full time with its zone is the
`title`. Everything else a person reads as a date, time or number goes through
`ApiaryWeb.Format`.

**Scripts.** A hook lives under `assets/js/hooks/`, or, for the shared look, under
`ui/priv/js/hooks/` (`Choice`, `CopyToClipboard`, `Menu`, `NavDrawer`, `Switcher`, `Toast`), and is registered in `assets/js/hooks.js`, the collection `app.js` and an edition's bundle import. It holds no words (see
[lingo.md](lingo.md)), and keeps in `localStorage` only a reading preference, such as
the theme, the sidebar's fold or the keyboard shortcuts; filters, the order, the page and
a chosen row are query parameters.

**The content security policy.** Every page, the storybook's and the development tools'
included, carries a strict `Content-Security-Policy` (`ApiaryWeb.ContentSecurityPolicy`):
`script-src 'self'` and the request's nonce, so only the console's bundles and the
scripts that carry the nonce run, and a script a bug lets into a page does not. A page
keeps to it:

- A `<script>` written into a template carries the nonce, `nonce={@csp_nonce}`, as the root
  layout's theme script does. Anything else a page runs is a hook in the bundle.
- No `on…=` attribute (`onclick`, `onload`, …) and no `javascript:` address. A
  `phx-*` binding and a `Phoenix.LiveView.JS` command are not inline script and need
  nothing.
- Scripts, stylesheets, images, fonts and form targets are the console's origin (an
  image may also be a `data:` address), and no page is framed, except the development
  tools' pages under `/dev`. Inline styles are allowed (`style-src 'self'
  'unsafe-inline'`): `<style>` elements and `style` attributes, which the run page's
  terminal writes as it runs.

`ApiaryWeb.ContentSecurityPolicyTest` (`test/apiary_web/content_security_policy_test.exs`)
requests every GET route, signed in and out, and checks each page's markup, its dead
render and a LiveView's connected one, without a browser: it fails on the header missing
or changed, and on anything in the markup the policy would refuse. What runs in a browser
(a script or a style a bundle creates) it does not see. A route with a parameter it does
not fill fails until it is filled there.

## The run page

A run is a work surface (`ApiaryWeb.RunLive.Show`, width `work`): the column takes the
width, and from 1280 px the **Details rail** (280 px, sticky under the top bar, scrolling
separately) sits beside it on every tab, Terminal too; below 1280 px Details is a button
under the header. The Steps tab's content, the Run list included, stops at 72rem,
left aligned, so a row's time stays near it; the Details rail, the header and the tabs
stay where they are, and Network access and Terminal keep the column's whole width. The
terminal takes the whole window through Focus (The terminal, below). The top bar's
breadcrumb ends with Runs, a link to the list, and `Run 14`, a link to the Steps tab on
the other tabs; the run's target is on its meta line, not in the breadcrumb, and the page
draws no other breadcrumb.

A run's address, `/:org/:workspace/runs/:run_id`, has the run's number, one count
for each workspace, from 1 (`Apiary.Runs.Run`, `number`). A work item that moves into a
workspace whose count is lower raises that count to the work item's highest number, so the
workspace's numbers jump. An address with the run's `rn_` id,
the id the API gives, is sent on to the number's address when the run is in the
workspace; a number or `rn_` id of no run of the workspace, the run id on the machine and
any other value are not found, the same page for each. The header, the breadcrumb, the
lists and the titles show a run as "Run 14"; Details' Record shows "Run id", the run's `rn_`
id, with Copy, because support and diagnostics find a run by it on the whole server
(`GET /v1/runs`, signed with a diagnostics key, lists the instance's runs with this id);
the run id on the machine on the next row, "Run id on the machine", and the search finds
a run by its `rn_` id or the run id on the machine. Other than on Details and the runs list's
preview, the run page, the lists and the titles show no `rn_` id. Details and the runs list's
preview show the instance id Forager claimed for the run, when it claimed one, under "Machine
id"; the preview shows the run's `rn_` id under "Run id" on the next row.

- **The header** is "Run" and the run's number, `Run 14`, alone; then the title the run
  gave in its `about`, when it gave one, on the next line; then, when the run names a kind or
  subjects, one line of what it is about: the kind, which for a run with a workflow is the
  workflow that runs now, or ran last, as the runs list has it, and changes on the open page
  when the next one starts; then at most three subjects, each its type and ref
  as given and a link out (`<.external_link>`) with its title as the tooltip, then "+N
  more" (all of them are in the rail's About); then one muted meta line that starts with
  the state as a dot and its word (`ApiaryWeb.TargetComponents.state_mark/1`), then, each
  after a faint middle dot, why it ended in words (Cancelled · time limit reached,
  Completed · all checks passed), the runtime's exit for a session's run that failed with
  no words ("exit 1", "SIGKILL"), how alive the run is while it runs, the target (its
  page), the runtime, the host, when it
  started, how long it took (left out for a run that did not start, which never ran) and
  its denials, in red, which lead to its denied connections. At the right: the ⋯ menu
  (Copy run id, Raw log, Download log, a file with the `rn_` id as its name,
  `rn_0123456789abcdef.log`). Beside the state of a running run, or of a lost run that
  may still attach again, a member who may cancel it (`run.cancel`) has **Cancel run**,
  which opens an inline confirm: "Cancel run 12? The agent stops at its next report to
  Qory Apiary, and the run changes nothing more. What it already sent stays, marked as
  from a cancelled run." For a run whose end pushes its changes, the confirm adds "Its
  changes are not pushed, unless the run had already started pushing them." Its buttons
  are **Cancel run** and **Don't cancel**. The run's line on its work item's page has the
  same button and confirm in the stage's words: **Cancel Build**, "Cancel Build? The agent
  stops at its next report to Qory Apiary, and Build changes nothing more. What it already
  sent stays, marked as cancelled."; once the run ends, the stage's escalation reads
  "Dana cancelled Build." A person who may not cancel the run has no cancel button on
  either page. After the press, the run's state reads "Cancelling" until the run ends
  (`ApiaryWeb.RunCancelComponents.cancelling?/1`); a lost run that may still attach again
  reads "Cancelling" too. Every place that shows the run's state uses the word: the run
  page's header, Details and the heading of its list of steps, the runs list's row and
  preview, a
  machine's runs, a target's last runs, the last run on Repositories, Search or jump to,
  and on its work item's page the run's line, its row in the take in's
  runs and its row in the Runs list over the tabs. The dot keeps the colour of the stored
  state, and the runs list's State filter finds the run under Cancelling, not under
  Running or Lost. While the machine sends no heartbeat, the run page adds under the meta
  line "No report from the machine since 10:00:30. The run ends at its next report, or is
  marked lost once its heartbeats stop." Once the run ends, the line there reads
  "Cancelled by <person> at 10:00:30", with "(you)" after the reader's name
  and "Former member" for a deleted account. In a software workspace, for a run whose
  push step had started, the line reads "Cancelled by <person> at 10:00:30, while the run
  was pushing its changes.", and one line follows for each of the run's repositories:
  "<repository> was pushed." or "<repository> may have been pushed.", or, with none, "No
  push to this run's repositories was recorded." (`docs/contract-assumptions.md`, What a
  run wrote to its targets). A paused run reads "Cancelled by <person> at 10:00:30, after
  the run stopped." A run that ended another way before it stopped reads "Cancelled by
  <person> at 10:00:30. The run ended <exit> before it stopped; nothing it sent counts."
  Each version a cancelled run pushed has "cancelled, not counted" after its run, in the
  run page's list of what the run pushed and wherever the work item's page shows who made
  a version: "Run 12 · round 2 · cancelled, not counted". A version by a run whose push
  failed counts for nothing too and has "not pushed, not counted" there instead. The seven
  cells of v1 are the rail's. A run that ended badly (Failed or Lost) shows how under the
  meta line, after "How it ended". A paused run reads Stopped, with why it ended beside
  it, "usage limit" (`model_key_limit`) or "key not valid" (`model_key_switch`): "Stopped
  · usage limit".
  A run whose every model key the provider refused (`failed` with
  `model_key_unauthorized`) reads "Stopped · key not valid" too, and no run continues it.
  A run whose agent ended it with the verdict `escalate` reads Failed, whether or not it
  delivered output first, and why it ended is the first point of its newest verdict, as
  the agent wrote it: "Failed · The change did not finish, so the run pushed no change."
  The rail's State and the timeline's last item say the same; its Exit stays as recorded,
  "0". A run that returned its work item to an earlier stage or, for a run of another
  process, to the stage it is at, has "Sent back to Build." under the meta line once it ended, then each finding it raised, repeated or reopened, whatever
  its state is now, and the points of its verdict where none of them is blocking
  (`Apiary.Stages.run_sent_back/1`). A run whose work item a member moved back has no such
  line. A run that ends waiting on the answer to a question it asked or reopened, still
  open, reads Completed. The state is stored at the run's exit
  (`Apiary.Runs.Fold.settle/1`), so the runs list, its filters and counts, and every
  other place that shows the run's state read Failed too. Workspace set-up's test still
  passes on such a test run: it ended by its exit (`Apiary.WorkspaceSetup.test_passed?/1`).
  Where a run continues it, its "How it ended" line reads "Continues in run 15", the
  number a link to that run's page, with no "Jump to it" (`ApiaryWeb.PauseWords`). The
  line stays when that run was cancelled. A paused run that no run continues has no such
  line. On the work item's page, the run's row on Explore and the stage's round read the
  three as items of the line in place of the run's state, "Attempt 2 · Stopped · usage
  limit · Continues in run 15", the number a link where the reader may read the workspace
  of the run that continues it. While a queued run waits on its model keys, the same rows
  read when it starts after Queued, "Attempt 3 · Queued · Starts at 14:00", or "… · queued
  · Starts at 14:00" in the record's fold, or another sentence of item 4 of the Queue run
  step in The Run list, the key's name a link. The stage's label on its card and in the
  page's head reads the same in plain text, "Queued · Starts at 14:00" ("Build · Queued ·
  Starts at 14:00" in the head). The Work items list keeps "Queued". These rows read only
  the waits on model keys (`Apiary.Runs.Waiting.starts_all/3`), not the harness, the pools
  or the machine type, so a row and the run's page may give different reasons. For a run
  that a failed step of its preparation stopped, the "How it ended" line states what
  happened at that step, with no advice, such as "Start the wall failed with exit code
  125.", on every pool. Else the line is the last result of its events that was no
  success, else its last failed turn or tool, in one cut line whole on hover, with "Jump
  to it", the Steps tab at that item. A run with a failed push or copy step looks only at
  the newest of its results and failed turns, and shows that item if it is a failure. Else
  a run whose push failed shows what happened at the push, with no advice, such as "Push
  work to git.example.com/acme/web-shop failed with exit code 1." A run of the step
  `prebuild` from before whose image was not saved shows the first sentence of the cause
  line of Save the outputs, in plain text, before its timeline's results. Such a run that
  completed shows that line too: it is the one Completed run with "How it ended". Such a
  run lost or cancelled before its image arrived shows that line only when the header has
  no other line on how the run ended: no starter's outcome in place of the state, no end
  reason beside it, such as "machine stopped responding", and, for a lost run, no line
  from a failed step, item or push. A run of the queue that ended before its handover
  because of a fault shows the cause and the fix of its work item's page
  (`Apiary.Runs.Preparation.not_started/2`), such as "The stage did not start, because the
  chosen model provider has no key." and who adds one, to a reader who may read the work
  item. A step's line wraps whole and has no "Jump to it".
  While a run that continues a paused run (`dispatch_runs.continues_id`) waits on a limit
  or a sign-in, the header shows when it starts, whole, with no "Why it waits" label
  (`#run-waits`): "Starts at 14:00", or another sentence of item 4 of the Queue run step
  in The Run list. After that line, such a run reads "This run started again without its
  earlier conversation." when its last `dev.qory.session.resume` has the state
  `not_restored` or `not_asked` (`Apiary.Runs.Record.without_conversation?/2`). The last
  one is read, because the session that tried the restore is the last session with one. A
  run with `restored` there, with no such event (it ended before its agent started) or
  that continues no run has no line. The line never shows the event's `fix` or `cause`,
  and an open page reads the event again when a session's agent starts or a session exits.
- **The tabs**, Steps (Timeline on a page with no Run list), Terminal and Network access,
  stick under the top bar; each is a
  live action of the one LiveView, so a tab is a patch. Terminal is the log's
  (`run.read_log`): for a reader who may not read it, as where an edition hides the run's
  Terminal, there is no tab, no Raw log or Download log, no Terminal on Details, and the
  notes on session events leave the terminal out. An old link to a run's Details tab
  (`/runs/:run_id/details`) lands on the Steps tab with Details open, and the address
  becomes that tab's.
- **The run of a member** (`Apiary.Runs.Run.member?/1`), one that a member has or had in a
  program on their computer, shows nothing of a machine, as it has none. The meta line has
  "With sam", or "With you" for sam, in place of the target and the host, and there is no
  ⋯ menu. While the run is
  live, **Free work item**, or **Hand back** for sam, stands in place of Cancel run, with
  its dialog (A work item that a member has). The header has the workflow of the last of
  its Steps, though the run reports no kind. Details has
  State, With, Started, Duration, Runtime, Process and Run id. Steps is the only tab, and
  the addresses of the other two are not found. It lists the run's workflows by name, each
  with when it started and how long it took, and under each what the run sent in that time:
  "Pushed spec/main version 1"; in a workspace that works on code, "Committed 3f9c2ab Write
  the booking list as CSV" for each commit of a push, at the commit's time and in git's
  order; and last "Result success" (or failed, or cancelled) once its program ended it
  (`ApiaryWeb.PreparationComponents.member_steps/1`). The tab counts the workflows. A
  deleted account is "Former member". A run that ended as its member left the work item
  reads "Cancelled · handed back", "Cancelled · freed by dana" where dana freed it
  (`Apiary.Runs.Run.freed?/1`), or "Cancelled" alone where sam's account was deleted.
- **Details is one element** (`#run-details`), after the header and before the tabs at
  every width, so the two places never disagree and no id is drawn twice; its reading and
  keyboard order is the header, Details, the tabs, then the tab's content. From 1280 px it
  is the right column, level with the header, beside every tab. Below 1280 px it is a
  **Details button** under the header (`#run-details-toggle`, a disclosure with
  `aria-expanded` and `aria-controls`, as the settings' section button): closed when the
  page opens, it opens the same element in place above the tabs, its sections as cards,
  pushing the tabs down; not sticky, not a modal. It stays as the reader left it across
  the tabs; Escape on it closes it and keeps the focus on it. The Record's Session is read
  again when the session starts, whatever the tab.
- **The Details rail** is key and value lines under small headings (About, Run, Labels,
  Command, Record, Policy in force), no chip, and no card in the right column; the run's labels are its
  identifiers, in mono, and the target's label links to the target's page. Run has Peak
  memory and CPU time after Duration, each only once a session reported it: the peak,
  "9.8 GiB", or "9.8 of 16 GiB" with the memory of the run's machine type, both in GiB to
  a tenth; the CPU time as a duration, "12 s", "41 m 10 s", "5 h 00 m". When sessions of
  one run overlap, Peak memory shows the highest single peak. Both cover everything behind
  the session's wall. Run has Host, Workflow (where the run has one), Wall, Key, Machine
  type, then Image. With `workflow_model`, Process follows Workflow: the version of the
  workspace's process that the run ran under, "Version 4". Machine type is the type the claim answer had, by the name of the
  type that has its key, then the key in mono, the key alone where no type has it,
  absent for an answer without one; for a queued run, the type it is queued on. Image is
  shown for a run behind a wall: the image Qory Apiary gave the run, with "Built for
  this target" under it where the image is at the place a build for the run's target
  pushes its image, and with no line under it elsewhere, as a machine type's image was;
  else the image the run reported, with "The pool's default image." under it when the
  run started in its pool's default image. A queued run shows no Image row. Where the
  reader is not shown the factory feature, Image is the image the run reported, with no
  line under it. Run's Policy row and the Policy in force section show only for a run
  whose policy event arrived.
- **About** is the rail's first section, shown when the run names a kind, a subject or
  details: Kind, the header's; Subjects, each its type and ref, a link out when its url may be one, with
  its title muted under it, cut to a line and whole on hover; then the details in mono, by
  key, a row per member, a member that is a non-empty object a row per member of that object,
  keyed `outer.inner`, a string as given and anything else as compact JSON, each value
  wrapped and never cut. The title is the page's `<h1>` and is not repeated there.
- **A subject's words** (its type, ref and title) are each isolated in a `<bdi>` wherever
  they show, in the runs list, the header and the rail, so a bidirectional character in
  one reorders nothing around it; a subject's link has as its tooltip its title and the
  host its url parses to ("Login redirects to a blank page · tracker.example.com"), or
  the host alone.
- **A run's title and kind** are each isolated in a `<bdi>` wherever they show as markup
  (the run page's `<h1>` and About, the runs list's row and preview, a target's runs,
  Network access's hits and ⌘K's results), in a sentence too (`{:bdi, title}` of
  `QoryUI.RichText`); a tooltip, the page's `<title>`, an `aria-label` and an
  announcement hold them as plain text.
- **The events are an overview of the run** (`Apiary.Runs.Record.Overview`). They are
  the run's and the sessions' events, one row per agent, the agents' texts, the artifact
  versions the run pushed, failures and denials, and each tool call that was the only
  open call at a connection. A routine tool call, one that finished or still runs with
  no connection and no denied connection inside, is in the Terminal only. A call that
  failed or was denied, that has a connection or a denied connection inside, or that has
  no end after its session or the run ended, is listed. A Codex call whose end is not
  reported, as a refused call or a failed `apply_patch`, stays open until the turn ends.
  A call to the subagent tool
  (`Task` or `Agent`) follows the same rule, as its subagent has a row. Thinking has no
  row.
- **The events' rows are one line each.** A tool row is the tool and the first line
  of its `summary`, the part of its input Forager selects, never words Qory Apiary makes
  from a tool's name; a denied tool reads "Not run: denied"; a call with connections
  inside reads "only open call at a connection" under it. A text of the session is a
  **Text** row: its first line, without Markdown marks (a heading's `#`, a quote's `>`, a
  bullet or number, emphasis, code and a link's address). In each agent session, a **Main
  session** row follows the main agent's first prompt, with the prompt's time and link: how
  many tool calls the main agent made in that session, routine ones included, and the
  first line of its last text. Its Took is the sum of the durations of the main agent's
  results in that session, and is empty while the run is live and the session has no
  result. The first Main session row has the id `main-session`, a later one
  `main-session-2` and so on. Each subagent is one row, its start, which opens to the
  subagent's rows. The agent's id is in the run's diagnostics, as `agent_id` of its
  events, such as `dev.qory.runtime.subagent_started`. A **Pushed** row is a version the run pushed
  (`Pushed proposal/main version 2`: the artifact's type and name, and the version's
  number), placed by the time it was pushed among the rows, before the first or after Run
  ended too, with its time and no link; a version pushed while the page is open shows with no
  reload. **Turn finished** and **Result** show no text: the Text row before them has it;
  Result keeps its outcome, turns and cost (`success · 6 turns · $0.09`).
- **Terminal ›** ends each row that has a line in the Terminal tab's Transcript, for a
  reader who may read the log: a prompt, a text, a tool call, a result, a subagent's
  start, and Turn finished in a run recorded before Forager sent texts. A Main session
  row links to its last text. A `?seq=` of a routine call's event goes to that call's line
  in the Terminal for a reader who may read the log, and to the nearest row before it
  for any other reader. A `?seq=` of any other event with no row, such as thinking or an
  allowed connection while Connections inline is off, shows the first row after it, or
  the last row when none follows.
- **The tab's name and count.** The tab is **Steps** on a page with the Run list, and
  **Timeline** on a page with none. Its count is how many event rows it lists with every
  subagent open, Main session and Pushed rows included, and the same on every tab: "Steps
  6" on a failed run with eight step rows. An allowed connection outside a call counts
  only while Connections inline is on. The Run list's step rows do not count.
- **For a reader who may not read the log** the Steps tab lists the same rows, with the
  same count, by their labels: no Terminal ›, and no text of the session, such as a
  prompt, a text, a call's summary, input or output, a subagent's message, the Main
  session's last text or a notification's message.
- **Connections inline.** The switch above the list of steps (`?cx=1`) lists the allowed
  connections outside a call as rows, and shows those inside a call under it; it is off
  when the page opens. A denied connection shows whether the switch is on or off, next to
  its tool call when it was the only open call, so a denial is always beside its cause.
  Network access shows every connection.
- **Only what ended the run is marked as failed.** On a run that failed or was lost, the
  call or turn "How it ended" jumps to is open, with a red cross, its error in red and, on a
  call, the word "Failed" or "Interrupted". Every other failed call or turn looks as a
  finished one, with its error inside in the ordinary colour, and is closed unless it has a
  denied connection inside; an interrupted call keeps "Interrupted" in the tone of "No end
  recorded". The Transcript, also in the runs list's preview, marks the same item. A
  connection's answer ("Connected 404", "Answered 429") and "Dial failed" have no failure
  colour; what the policy denied or refused is red.
- **The timeline's open items are flat**: a rule in the item's state's colour under the
  chevron, the content indented beside it, code with a faint label and no border, a
  connection line with a plain glyph and no row tint, the prompt as quoted text with a
  rule.
- **The time columns.** From 768 px the tab has two fixed, right-aligned columns in
  tabular numbers, so the Run list's rows, the event rows and the connection rows line
  up: Time, the time of day to the second, "22:14:29", and Took, how long the row took.
  Every duration of an event row is in Took, never beside its label. An event row's time
  is its link (`?seq=`, which `c` copies), with the date and time to the millisecond in
  its title; the row shows no event number, which the run's record keeps. A row with no
  Took keeps the column's width, so every time lines up. From 1280 px one small faint
  legend labels the columns, at the right above the Run list's rows ("Time", "Took"); a
  page with no Run list has it above its events; and a faint band covers the row under
  the pointer, so the eye can follow it to the time. Below 768 px a row sets out its
  times without columns or a legend; a connection keeps its time after its outcome, on
  the line of its host. The time of the row a `?seq=` link points at is in the accent,
  for a connection too. Network access keeps each connection's time since the run's
  start.
- **The Run list** is the Steps tab's one list (`ApiaryWeb.PreparationComponents`, from
  `Apiary.Runs.Preparation`): the run's steps, with the run's events under the step they
  happened in, and no second list of events below it, whether the run failed before a
  session started, waits or runs. It is there for a run a node pool claimed, a run with a
  step that has a row, a push, or an artifact version it pushed, and for a run on a
  permanent machine once it ended; any other run has its events alone, under the tab
  Timeline. The list is not drawn when it has no
  row. The whole list shows even when the loaded events start later in the run, such as
  for a `?seq=` link to a late event. Every reader sees the same list, on every pool: the
  workspace's pool and the Qory Pool.

  The heading is "Run on" and the pool's name, then the run's state in the word of the
  run's badge: "Run on Qory Pool · Completed", or Pending, Running, Failed, Cancelled,
  Stopped or Lost. A run no pool claimed is headed "Run", with its state: "Run ·
  Completed", or "Run · Queued" for a queued run.

  A queued run's list is Queue run, running with its time counting from when the run was
  queued, then Request machine, Start machine, Prepare machine, Start run,
  Start session: <workflow> for its first session, Stop the run and Stop machine as grey
  rings with no time. A muted line under Queue run shows why the run waits, the first
  reason that applies (`Apiary.Runs.Waiting`), and is read again when the queue changes,
  a slot frees, a build ends or a machine's access key changes:
  1. "Waiting until Qory Apiary reads the harness." while its harness walk is not done.
  2. "Waiting: no pool can take the run" while no pool that serves the workspace is ready.
  3. "Waiting for a machine: no pool offers a machine that fits UI tests, large
     (`ui-tests-large`: 8 vCPUs, 32 GiB, 100 GiB disk)." while no such pool takes its
     type, in the text's colour inside Queue run's fold, under its events, then, for
     an instance admin, "An instance admin makes the type fit an offer in Instance
     settings › Machine types, or the admin of build-pool adds an offer that fits." with
     the first such pool, "Qory Pool" for the instance's pool. Anyone else reads, in
     plain text, "Contact support with run #128, or ask the admin of build-pool to add
     an offer that fits." where the first such pool is a pool of the workspace, and
     "Contact support with run #128." where it is the
     instance's pool, whose admins are the instance admins. The header has the cause
     too, after "Why it waits". "Waiting: no pool can start machine type large", under
     the fold, where the run has no spec.
  4. When the run starts, while it waits on its model keys
     (`ApiaryWeb.PreparationComponents.starts_words/2`):
     - "Starts at 14:00" while it waits on a limit. That is a run that continues a run
       whose provider refused its key (`model_key_switch`), until
       `dispatch_runs.report_wait_until`, while that time is still to come
       (`{:report_wait, until}`); else a run for which every key of each of its model
       providers, its model choice's provider and its fallbacks, is in cooldown or needs
       a new value, at least one in cooldown, until the first key leaves its cooldown
       (`Apiary.ModelKeys.first_to_leave/2`). The run's queueing stores those providers
       (`dispatch_runs.model_provider_ids`), each claim that leaves the run waiting
       stores again the providers it checked, and a change of a model choice or of a
       model provider stores them again from the choice in effect. The time is as a
       key's row on Model provider keys shows it (`ApiaryWeb.Format.week_time/2`):
       "14:00" on the reader's day, "Fri 14:00" on one of the next six days, else "26
       Sept, 14:00".
     - "Starts when Team sign-ins is valid." while it waits for a key's
       sign-in: a new sign-in, also after the provider rejected the sign-in's token, a
       refresh of the sign-in, or that refresh once the server starts again.
     - "Starts after Night runs has a new value." while it waits for a key's new value.

     The key's name, its label or else its identity line, is a link to the key's edit
     page; for a key deleted since, the line has the provider's name and no link. The
     header of a run that continues a paused run shows the line too. Nothing runs when
     the cooldown ends: the first claim after that time takes the run.
     - "Add SITE_URL to example/site's variables." while it continues a run whose
       verdict asked for variables its agent does not receive
       (`{:variables, target, names}`), the names still missing in code font, the
       target's name a link to its Secrets and variables tab. The run it continues reads
       the same line as its end reason.
  5. "Waiting for checks to pass on the base of acme/shop." for a run that an event
     started, while the checks of the base of its work item's change request fail
     (`Apiary.Facts.Base`); the collection's title is in code font.
  6. "Waiting for run #14 to end." while the run writes a place that another run, of
     this work item or another, claimed or running holds: one run at a time writes a
     place. "#14" is that run's number, a link to its page, which names its work item;
     "Waiting for another run to end." before that run's claim registered it.
  7. "Waiting for the environment image: run #128 is building it." while it is held on
     a run that builds its target's environment image for the CPU architecture of its
     machine, on any pool, and is claimed or handed over, until
     that run's build is over (once its report is recorded, at its first session's
     start when no report has arrived, or at its end when its report has arrived),
     "#128" that run's number, a link to its page; or "Waiting for the environment image
     of northwind/storefront." with no such run, or before that run's claim registered it.
  8. "Waiting for a machine: build-pool runs 3 of its 3 machines." while every pool runs
     as many machines as its limit allows; "Waiting for a machine: Qory Pool runs all of
     its machines." on the Qory Pool, whose count covers other organisations' runs.
  9. "Waiting for a machine: 2 runs were queued before this one." A run that waits for a
     base (5) or another run of its work item (6) is not counted.
  10. "Waiting for build-pool to run it." otherwise.

  The page of a queued run has no duration in its header. Details has a Workflow row,
  for a queued run alone, Arguments and Run id on the machine read n/a, and the Steps
  tab has its list of steps, with Queue run running, and nothing under it. Run id on the
  machine stays n/a for a run
  that ended while it waited. At the claim the page becomes the page of
  the run the pool registered, without a reload. A run that ends while it waits keeps
  its number: Cancelled when its work item was closed or undone, or left the run's stage,
  or when the event that started it cleared or its change request ended, and for a run of
  the step `prebuild` from before that was superseded or whose pool was deleted; Failed
  with its cause otherwise.

  The list has one row per step of the run, each named as an action, as in GitHub
  Actions: Queue run, Request machine, Start machine, Prepare machine, Start run, Start
  session: <workflow> for each agent session, with (2) for a workflow that ran before,
  Stop the run and Stop machine. A step that is made of steps opens to them, and a step
  with events opens to them, each with its time: Queued, Machine requested, Machine
  started, Started, Finished, Outputs saved and Machine removed. Each top-level row has
  its state, its time under Time and its duration under Took; the rows inside a step have
  no times, and no duration sits beside a name.

  Each event row of the run is under one step (`PreparationComponents.place/2`): Run
  started, and the first Policy applied, under Start run; Run ended under Stop the run;
  an event from the first agent session's start on under its session's Run the agent;
  any other event under the last step with a row that started before it, as a connection
  refused while Pull the images ran, or under Start run when no step started before it.
  So an event between two steps is under the step before it, and a policy applied again
  is under the step or the session it happened in. An event's place depends only on what
  happened before it, so an event that arrives later never moves one on the page.
  1. **Queue run**, for a run a pool claimed: from the queueing this claim came from to
     the claim. That is the queue (`dispatch_runs.queued_at`), or, for a run of the queue
     lapsed or released and claimed again, the moment the dispatch that put it back in
     the queue lapsed (`dispatches.stale_at`) or ended (`dispatches.ended_at`). It opens to
     Queued and its time.
  2. **Request machine**: from the claim to the starter's `dispatched`, empty without
     one. It opens to Machine requested and its time, the pool, and the machine type with
     its spec, "Large `large` (4 vCPUs, 16 GiB, 60 GiB disk)", or "pool default" while
     the claim answer has none.
  3. **Start machine**: from `dispatched` to the redemption of the run's code. It opens
     to Machine started and its time, once the machine started. A step of kind `machine`
     (the parts of the machine's start that `qory run` sends, such as `start Docker  3.2
     s`) is no row: its lines are Start machine's, after a first line, `create machine
     14.8 s`, at the time of `dispatched`, with the seconds from `dispatched` to that step's
     start, written only when the step started no later than the redemption. Start
     machine is failed once that step failed, and has the events made while that step
     ran; a second step of kind `machine` has no row either, and its events are under
     Start machine. It also has, for an instance admin, the machine type the pool
     started, "Started as (instance admins)" and the type its starter
     reported, absent while it reported none, then the machine log, numbered with no
     times; anyone else sees neither. With no machine log recorded, an instance admin reads
     "No machine log has arrived." until a day has passed since the claim (the least the
     machine logs' retention can be set to, under which a prune can have deleted the log),
     and then "Machine logs are kept for 30 days. This machine has none.", with the
     retention's days in force.
  4. **Prepare machine**: the run's steps that started before the first agent
     session, in order, for a run a pool claimed or not, except the joins and walls, which
     are in the Prepare the session of their Start session. Each step opens to its
     output, then the events made while it ran, such as the connections a policy refused,
     then its cause line when it failed. It runs from its first step's
     start to the end of its last step; on a live run it is running until a step of an
     agent session, or the Build the image of a run of the step `prebuild` from before,
     begins or the preparation stops, and
     between two steps it has the word Running and no clock. A step of kind `fetch` is
     Clone the repository (Fetch the target outside the software domain), `image` Pull the
     images, `build` Build the image, `setup` Set up the dev container, `join` Start the agent,
     `machine` Start machine (a run no pool claimed has this step here),
     `build_join` Build the environment image, `commit` Record the changes, `merge`
     Update from the base (Commit the changes and Merge the base in a software workspace),
     `after` Run the checks, the session's After, and `app` Start the app, the start of the
     app container between sessions, of which a failed one is no failed preparation;
     a step of kind `compose`, such as Compose the harness and install Claude Code, or
     Compose the harness where qory installs no runtime, of kind `wall`, such as Start the
     wall or Remove the setup container, of kind `host`, such as qory's stop before a session, or of any other kind has the name that
     qory or Forager sent, its first letter in upper case, or "Step"
     and its number when only its exit is recorded. A `commit`, a `merge` and a `push`
     are never in Prepare machine (Start session, below).

     **Build the environment image** is the build of the run's environment image, which
     Forager writes as one step of kind `build_join` before the run's first agent
     session, at most one in a run; it is no session, so the agent's session is the
     first Start session. It comes in the order the steps ran, after the `compose` step
     and before Pull the images, and opens to the build's log, as any step's output, then
     the events made while it ran. A run with no such step has no such row. A failed build
     fails Prepare machine with the step's cause line, such as "Build the environment
     image failed with exit code 1.", and the first Start session is Skipped. A run that
     ended failed with a code of its build, such as `build_commands_failed` or
     `prebuilt_image_too_large`, while nothing ran after the build, no step failed and
     no agent session started, has the same, its build row failed with no exit code:
     "Build the environment image failed."; the header gives the code's words. The
     diagnostics document keeps the build's step as stored.
  5. **Start run**: the run's start, one moment, so it has a time and no duration. It is
     green once the run started, as on a run whose preparation failed after the start,
     and opens to Run started and Policy applied. It is open when it appears. A run
     Qory Apiary refused (`Apiary.Runs.Run.refused?/1`) has Start run failed, with Run
     refused under it, so the rows after it are Skipped.
  6. **Start session: Build**, **Start session: Review** and on, one for each agent
     session, named by its workflow as on the Executions page
     (`Apiary.Stages.workflow_name/2`). A workflow that ran before in the run has its
     count: **Start session: Build (2)**. A session with no workflow, as in a run no
     queue started, is **Start session 1**, **Start session 2** by its place. An agent
     session is every session except a bare one and one whose wall failed. A bare session
     is a helper session that `qory run` starts with no runtime, whose
     `dev.qory.session.started` has `bare: true`. A session whose wall failed never ran
     its agent; its steps stay in the Start session of its join. Each opens to the same
     three steps:
     - **Prepare the session**: the session's join, Start the agent, and its wall, Start
       the wall, with any other step that ran after the session's start and before the
       next session's start, in the order they ran. A join belongs to the first agent
       session that starts after it, or, when none does, to a Start session that has not
       started. A wall belongs to the session of the last join before it when no agent
       session started between the two, as for a wall that fails before its session
       starts; else to the last session that started before it. Any other step that runs
       after the first session's start belongs to the last session that started before
       it; a step with only its exit recorded, to the last session that started before
       its exit. The session's After is under its Save the outputs, or among the host's
       steps that follow it. Prepare the session is running on a live run until its session starts.
     - **Run the agent**: from the session's `dev.qory.session.started` to its last
       `dev.qory.session.exited`, with the exit's state: Stopped, with the ring of a paused
       run, for an exit `paused`, or `cancelled` with the reason `model_key_limit` from a
       gateway of the earlier contract. The session's Start session is Stopped too, unless
       one of its steps failed, runs or was cancelled. On a run that ended Completed after
       it pushed its questions or a proposal, such an exit is Succeeded, with the check of
       a session that succeeded. It opens to Started; Finished,
       the time of the session's last `dev.qory.runtime.result`, or of its exit for a
       session with no result; Result, "exit 0 · success · 14 turns · 3 m 49 s · $0.84"
       (an exit code of -1 is no exit status and is left out); and Model, from the
       session's last `dev.qory.runtime.started`. A session whose runtime, the `runtime`
       of its `dev.qory.session.started`, is no runtime of the catalogue
       (`Apiary.Kinds.Runtimes`: Claude Code and Codex) then has a note, which lists the
       runtimes of the catalogue, all of which send session events:
       "Only Claude Code and Codex send session events. This session ran qory: its output is
       under Terminal, and its connections under Network access." For a reader without
       the Terminal, the note ends "its connections are under Network access." A session of
       a runtime with hooks, Claude Code or Codex, whose hooks sent no event has the note
       about the wall instead, "This run's session events could not be recorded:
       the wall it ran behind runs inside a virtual machine.", or, on a run with no wall,
       "No session events arrived." Each session of the run on a runtime with hooks has that
       note, as the wall is the run's and the hook events are counted for those sessions
       together, never for a session of a runtime without hooks. A Codex session's start and
       turn ends count as hook events. In a run with no session event at all, only a session
       that succeeded has the note about the wall or the hooks. In a run of two sessions on
       different runtimes, each session has the note about its runtime. No note is above the Run list. A run with
       no agent session's events, as one whose sessions ran no agent, has the notes after the
       list, and a run with no Run list has them above its events. Then come that session's
       events, with that session's Main session row: `timeline` for the first agent session,
       `timeline-2` for the second, and so on. An event whose `session` is an agent
       session's number belongs to the last session with that number that started before
       it, as the session's end events do; an event with no `session`, or a bare
       session's, belongs to the last agent session that started before it. An event
       whose `session` is the number of a session that never ran its agent, because its
       wall failed after the session started, is under the last step that started
       before it, as an event before the first session is. So sessions that overlap in
       time keep their events apart, and each Main session row counts the calls and
       results of its session. Each place has its list of events: `timeline-run-start`
       under Start run, `timeline-step-3` under the step numbered 3, `timeline` and
       `timeline-2` under the sessions, and `timeline-run-stop` under Stop the run. Load
       earlier is in the list of the first loaded row, Load newer in the list of the
       last, and the page keeps 600 rows across all lists; when the loaded rows start
       later in the run, Start run is open with no event in it, as an earlier session is.
       The keys j, k, x, g e and the others move across every list of the page in page
       order, and open a closed step when focus moves into it; g e goes to the run's
       latest loaded row. A session with no exit on a run that ended shows
       Cancelled. A run with no session's start at all, from an older record, has one
       Start session whose Run the agent has Finished, Result and Model alone, and its
       events under the last step that started before them.
     - **Save the outputs**: the artifact versions the session's agent saved, by their run
       of the queue (`runs.dispatch_run_id`), such as "proposal Version 3", after Outputs
       saved and the time of the first; the session's `after` step; and the `push` steps,
       the host work a run does after its last agent session, in the last session. The
       steps are in the order they ran. A version belongs to the
       last session that started by its time. It starts at the first step's start and
       ends at the end of the last step; with no step, it runs from the first version to
       the last. A session that saved nothing and has none of these steps has no Save the
       outputs. A failed step fails it. A failed push or After is no
       failed preparation: it adds no cause line, no reason in the meta line and no note
       above the timeline.
     - In a run with a `commit` or a `merge` step, the host's steps after the session
       follow Save the outputs, in the order they ran: **Record the changes** (`commit`),
       **Update from the base** (`merge`), **Run the checks** (`after`), the steps of kind
       `host`, such as a hook at the session's end, and the push. Save the outputs then has
       the versions alone. A merge that stopped on a conflict ended with exit code 0, so
       it is green, and its output names the files. A failed commit or merge has its line
       under its output, such as "Record the changes failed with exit code 1.", with no name
       in parentheses, as qory names a commit as its push; a failed push or After has none,
       as in Save the outputs. No merge or push step follows a failed commit. The host's
       steps before the first agent session, qory's merge of the base, the tests of its merge
       commit and the push of it, are the step **Bring the work item up to date**, between
       Start run and the first Start session; a run with no agent session has them there too. Once the run has
       ended with Run ended, those after the last agent session are the step **Before the run
       ends**, after the last Start session, unless a session that has not started has a
       step; while the run is alive they stay in that session, as another may follow, and
       so they do in a run with no Run ended, as one marked lost, where one that was
       running when the run was lost is cancelled, as that session's Run the agent is.
       Both are open, and failed when one of their steps failed. A run with neither kind
       of step has none of this. "How it ended" in the header states what happened at the
       push when no failed result or turn comes first (The header). When the copy of the
       run's work back from the wall fails, "How it ended" reads "The run's work did not
       come back from the machine.", under the same rule; the copy step has no row.

       Under the version list, each version of a delivered type (an entry of the run's
       harness record with `deliver`) that the run stored has its output block, headed
       "<Type> v<number>" ("Pull request v2") with the badge **Approved** where a gate
       decision approved it. The block has one row for each member of the type's schema that
       the version has, in the order of the schema's `required` list and then by name,
       labelled with the member's `title` and drawn by its primitive: a title or a plain
       value as text; a text as formatted Markdown; a reference as its address path, else
       its collection, a link where that is an `https` address, else a link to its page where
       the integration of the run's target has a link template for its system, but text where
       it is the collection itself, as the target of a change is; an amount in the currency
       format of the reader's language ("€0.85") or as the number and its unit; a boolean
       as Yes or No; a list of objects as a table with one headed column for each member, an
       amount column right-aligned. A member named `draft` has no row. The members that qory
       fills after a push (the commits, the head, the base and the commits left out) and the
       steps make one row, the commits: a fold with the count ("140 commits"), the first
       line "Builds on: the head of attempt 4", "40 earlier commits" where some are left
       out, one line for each commit shown with its step, and the badge **Latest** on the
       head. A commit is a reference, and links to its page in the same way.

       Where the version has a delivery, the row **Delivered** follows with its state alone:
       the action of the adapter's reply, "Created" or "Updated" (the change request's link
       and reference are in Details), or one sentence: "Sent, waiting for the destination",
       "Not delivered: the destination refused it" (also while Qory Apiary sends it again,
       for 24 hours) or "Not delivered: it is too long for the destination", each with the
       destination's reason on a second line where the adapter gave one, "Not delivered
       yet" while Qory Apiary sends again a delivery the destination did not answer (for 24
       hours), then "Not delivered. Check that <integration> can reach the destination,
       then run <stage> again. The destination did not answer.", "Not delivered: <target>
       no longer exists at the destination.", "Not delivered yet. Give <integration> write
       access to <target>." while Qory Apiary sends again a delivery the destination did
       not permit (for 24 hours), then "Not delivered: the integration may not write there.
       Give <integration> write access to <target>, then run <stage> again.", "Not
       delivered: the destination was removed.", and for a version that Qory Apiary will not
       send "Not delivered: <member> does not meet the delivery rules. If it fails again, ask
       whoever manages the workspace's harness to fix the output type."
       (on the Qory harness: "If it fails again, contact support."), where <member> is the
       title of the member that fails, "the ticket's title" where the version has no title
       member, or "the version" where no titled member fails. Where the adapter's reply
       lists what it applied, the table **Applied** follows: one row for each thing, with
       the columns the adapter's title for the type (`applied_titles`, else "Item"),
       "Before" and "Now". A version whose delivery failed has no Applied table. A version
       with no delivery whose run's newest verdict did not pass has the sentence "Not sent,
       because the review of this version did not pass." under its rows.

       On the work item's page, the same rows are the frame of each delivered type on the
       tab of the stage that outputs it, in place of the frames of the type, headed with
       the type's words: the versions of every target of the type, newest first. A run
       that stored several versions for one target has one row there, the last one's
       (`Apiary.OutputVersions.list/4` has the two exceptions). The newest row of each
       target is open. Each older row is a closed native `<details>` whose line is the first
       line of the row, with the badge **Approved**, and with the target after "Attempt <n>"
       where the rows have more than one target; it opens on the rest, its commits open. The
       link to the run is laid over the line, outside the `<summary>`. A gate
       card has one line for the newest version of each delivered type, "<Type>: <target>"
       ("Pull request: northwind/storefront"), as text; for a version that Qory Apiary will
       not send it ends "· not sent: <member> has a value that the output type does not
       allow", with "the version" in place of <member> where no titled member fails. On
       Verify's gate (the stage with a `verification` output), a version with a title
       member shows its title in place of the target: a link to the address that the
       adapter's reply gave, opening in a new tab, else followed by where its delivery
       stands, as the gate row below says it: "· not delivered yet", or "· not delivered"
       once a failure is final. Verify's input frame of that type shows one such title for
       each target's version in place of the rows; for a version that does not count and
       was never sent, the title has no delivery words, and its mark stands under it. The
       version's page then has the title as its title and in its breadcrumb, the link or
       "Not delivered yet", and the text member as formatted Markdown, with no stored
       fields, no files, and no type or name in Details. The first line of a row on the tab
       is "Attempt <n>", the attempt that stored the version, a link to the run's page
       where the reader may read runs, or "An earlier attempt" where no run wrote the
       version. On Verify's gate row, a version of a delivered type reads "<type>
       v<number>" ("pull request v1"), then "· not delivered yet" while Qory Apiary sends
       it again after a failure (for 24 hours), or "· not delivered" for any other failure.
       Every other list reads "<type> v<number>" alone.

       On Verify's tab, the verification frame has one film and one list. The film is the
       file that the verification's proofs with a moment (`at`) name. The line under it is
       the caption of the moment, from the film's `.vtt`, without Markdown marks; in full
       screen the captions are over the film. The list has each acceptance criterion with
       its id, its text and its state: Not met first, then "Yours to judge", for a criterion
       that only a person can judge, then Met, each in the order of the verification. A met
       criterion that was shown only with a stand-in for an outside system reads "Met with a
       stand-in", and its row has the line "Not tested with the real payment service.", with
       several names joined by commas and "or".
       **Watch at 1:12** plays the film from that moment, brings it into view and highlights
       the row, until another film takes its place; a further moment of the criterion is a
       link with its time alone, "2:05". A film that starts pauses the tab's other films.
       The observed line shows, as formatted Markdown on the lines it was written with,
       where the criterion is not met or has no moment. A film or a picture that is not in
       the one film is a link, **Watch** or **Picture**, to the page of its version, there
       at the picture, and any other file a download. A page that shows a scenario's
       pictures one at a time opens at the first. Where the verification's run asked a
       question about a criterion that is still open, the row has a link to it, "Answer
       question 4.", in that repository's list. A verification with no moment, such as one
       stored before the one film, has the list alone. A work item in several repositories
       has a film and a list for each, under its name, with its version. A link with
       `?criterion=<id>`, such as those in a change request's comment, opens the frame,
       highlights the criterion's row, and plays the film from the criterion's first moment,
       or scrolls to the row where it has none. With several repositories the link has
       `&target=<id>`, and does it in that repository's list; a link with no target, in the
       first by name that has the criterion. A browser that does not let a film start leaves
       it at the moment. A criterion or a target that the frame does not have changes
       nothing. The films and pictures of the stage have no frame. Each other output's
       frame, such as Walkthrough, has a link to the newest version of each artifact. No
       output frame has the model families, the file count or the run: the list under the
       tab's attempts links the newest version of each artifact and its run; the version's
       page lists the earlier ones. At the gate, **Look at this before you merge** above the outputs has "Sensitive
       areas: dependencies, secrets", the names as the verification has them, then each
       point of the verification, as formatted Markdown (What a person reads before an
       approval, below). Once a member approves, the change request gets the same lines
       where the verification has criteria.

     A run of the step `prebuild` from before, a run of the queue that only built its
     target's environment image, built it in one session that `qory` started with no
     agent. That session is the step **Build the image**, between Start run and Stop the
     run, with no Start session,
     Prepare the session or Run the agent. Build the image opens to the session's join,
     **Start the build**, and its wall, then Started and Finished as Run the agent has
     them, the note of a program that is no runtime of the catalogue as Run the agent has it, and the
     session's events. The join of any other run is Start the agent. Such a run's
     `image` step, which Forager writes in the session's join after the session's start,
     is in Prepare machine. Its `dev.qory.run.built` is the step **Save the outputs**,
     with Outputs saved and the image it reports. A long
     value, such as the image's reference, wraps inside its column. The
     session is read as an agent session whether or not its `dev.qory.session.started`
     has `bare: true`, so its join and wall keep their rows. A failed join or wall fails
     Build the image, with the step's cause line, such as "Start the build failed with
     exit code 1."; a failed session fails it with "Build the image failed with exit
     code 1." for the session's exit code. Save the outputs is then Skipped.

     Save the outputs is failed, with a cause line, when the image was not saved. The
     line shows what happened, with the values that differ in code font, then what the
     reader does, where there is a step to take:

     - The report failed the check that stores the image (`Apiary.Dispatches.Built`).
       Its image is not at the registry address the claim sent the run: "The image was
       not saved: the run reported it at `registry.example.com/northwind/other`, but this
       run saves images only under `registry.example.com/northwind/storefront`." Its
       environment image differs from the one the run was sent, as an address or as the
       image the build started from. A member breaks its form, such as `commit` that "is
       not 40 or 64 lower-case hexadecimal characters", with "Contact support with run
       #128". The run's documents have no registry address, as for a run claimed before
       the claim sent one, with no step: the target's next run builds the image. The run
       is not recorded as a run that builds, handed over to a machine: "The environment
       image was not saved,
       because this run was not asked to build it. Later runs are not affected.", with
       "Contact support with run #128".
     - The run failed after its build session exited 0 and sent no report, as `qory` does
       when its check of the build's result fails: "The image was not saved: the build
       finished, but no image arrived." The cause is in the output of `qory`, so the line
       shows where to read it, by reader. An instance admin reads the machine log under
       **Start machine**. Anyone else reads the log of a pool of the workspace on its
       host, asks an admin of the organisation whose pool it is, or, on Qory Pool,
       contacts support with the run's id.
     - The run was lost or cancelled after its build session exited 0, before an image
       arrived: "The image was not saved: the build finished, but the run was lost
       before an image arrived.", or "cancelled" in place of "lost".

     Any other run that sent a `dev.qory.run.built`, a run that builds its target's
     environment image or one that was not asked to, has its report checked the same
     way. Its page has no Save the outputs step for it: where the image was not saved,
     "How it ended" in the header reads what happened, the first sentence of the line
     above, such as "The image was not saved: the run reported it at
     `registry.example.com/northwind/other`, but this run saves images only under
     `registry.example.com/northwind/storefront`." A run that builds and whose report
     was refused goes on to its agent session; its build is over at its report, so the
     target's other waiting runs wait for it no more, and the next run builds the image
     again.

     A Start session and its Run the agent are open when they appear on a live run, where
     the duration counts up, and closed on a run that ended. They open for a `?seq=` link
     to an event of the session, for j or k with focus on the row (j moves to the first
     event of its list, k to the last), and for the new-events pill. A `?seq=` link to an
     event under a step opens that step and the rows around it the same way. g e, the
     live end, opens the row of the list with the run's latest loaded row and moves to
     that row.
  7. **Stop the run**: the run's end, one moment, so it has a time and no duration. It is
     green once the run ended, whatever its end, and opens to Run ended, which has the
     exit and the run's duration. It is open when it appears. A run that ended with no
     Run ended, as one marked lost or ended by its starter's report, has Stop the run as
     a grey row with the word Skipped.
  8. **Stop machine**, last, shows what the pool's starter reported about the removal
     of the machine (`PreparationComponents.clean_up/3`). It starts at the end of the
     run's dispatch, or the run's end, and takes the time to the starter's `gone` report.
     It opens to Machine removed and the time of that report, Cause, "Run ended" for a run
     that exited or "Machine stopped responding" for a run that was lost (`runs.lost_at`), and Alive,
     from `dispatched` to the `gone` report; each is left out when it does not apply. A
     report that is no `gone` shows "Machine removal requested" or "Removal failed: the
     machine still exists" beside the name, with no duration. With no report, a run that
     has ended and whose dispatch was handed over shows "Waiting for a report" for 15
     minutes after the run ended, counted at render, and then "No removal report", with no
     duration; an open page changes at the 15 minutes without a reload. A run that goes on
     with no report has no such row. A report reaches an open page on the run's topic. A
     run on a permanent machine (a node of kind `node`) that ended has **Machine stays
     registered** as its last row in place of Stop machine, with no time, as the
     machine is not removed.

  A helper step has no row: a step of the kind `copy`, the copy of the run's work back
  from the wall after the last agent session, and the join and the wall of a bare session,
  such as the one that makes that copy. A wall is a bare session's only when no join of an
  agent session lies between the bare session's start and the wall. A bare session has no
  Start session. In records from before the kind `copy`, a copy step has no kind. A
  migration sets the kind to `copy` on each step with no kind and the name `copy work
  out`, so such a step has no row either.

  A failed step has a red cross. Once the run has ended, each step after a failed step
  that did not run has a grey row with the word Skipped and no content, such as Start the
  wall, Run the agent and Save the outputs after a failed Start the agent, Save the
  outputs after a failed Run the agent, the first Start session after a failed Prepare
  machine, or Prepare machine, Start run, the first Start session and Stop the run after a
  machine that did not start. Start the wall has such a row only for a run with a wall. A
  step made of steps counts as failed after its steps. A step that ran and did not fail
  clears the failure for the steps after it: after a failed Start session, a later Start
  session that ran has no Skipped row, nor does what follows it. Start run and Stop the
  run are no steps that ran after the failed one: they keep the failure, so after a failed
  Prepare machine and a green Start run, the first Start session is Skipped. A wall starts
  after its session's start; when it fails, the agent never ran, so Run the agent and Save
  the outputs are Skipped, with no Started or Finished, and the session's events are under
  the steps. Stop machine is green after a failed step when the machine was removed, as it
  ran. A step that did not run and follows no failed step has no row, and on a live run no
  step that has not run has a row.

  While the run is alive, a running row has the word Running, a mark that pulses (still
  under `prefers-reduced-motion`), and in place of its duration a clock that ticks in the
  browser (`<.duration elapsed_seconds= elapsed_at= id=>`), from the row's start, or, for
  Start machine before the starter's `dispatched`, from the claim. A run's exit closes
  a step without an exit as Cancelled; on a lost run such a step keeps the word Running,
  with no clock and no pulse, except a commit, a merge, the checks after a session, a
  hook at a session's end or a push in a run with a `commit` or a `merge` step, which is
  Cancelled. A step's row opens on a click to its
  output, for a reader who may read the run's log (`run.read_log`), or the run's
  log-pruned sentence with its date once retention deleted the log lines. The output is
  its lines, each with its number in the step's whole output and its time to a tenth of a
  second ("00:33:07.6", the time of the event the line began in), in a box that scrolls.
  A long output shows its first 100 lines (at most 16 KiB), one row "1,234 lines hidden
  · Show all", then its last 2,500 lines (at most 64 KiB); an output that fits in the two
  shows whole, with no row. While the step runs, the first lines stay and the last move
  on. Show all opens the step's whole output in a new tab as plain text, with the
  terminal codes removed as the page removes them
  (`/:org/:workspace/runs/:run_id/steps/:step/output`, `ApiaryWeb.StepOutputController`),
  for the same readers. A step that exits with code -1 has no exit status, and its line shows no code.
  A running or failed row is open when it appears, Start machine also while its
  `machine` step runs or once that step failed; the others are closed, and a person's
  open or close stays. A push step's row, and Save the outputs, open when the push fails
  on an open page, as their `id` changes to a new one that ends in `-failed`, so the page
  mounts them again; so does the row of a commit, a merge or the checks after a session
  that fail.

  A failed step has one cause line under its output and its events that states what
  happened, with no advice. It has none once the run went on after it, as after a failed
  check. The cause line starts with the step's label; when the name qory or Forager sent
  for the step has words beyond its label, the name follows in parentheses, as sent, with
  a set-up command in code font: "Set up the dev container failed with exit code 1
  (postCreateCommand: `npm ci`)." A join and a step whose name is one word, such as
  qory's `prepare`, have no parentheses: "Set up the dev container failed with exit code
  1." For an image step named by its image reference alone, the parentheses contain
  that reference: "Pull the images failed (registry.example.com/acme/storefront-dev:1)."
  An image step's reference pinned by its digest has the digest cut to its first 12
  digits: "Pull the images failed (registry.example.com/acme/app@sha256:0f1e2d3c0f1e…)."
  The diagnostics document names an image step Pull the images, as its row does, and
  leaves out the exit code -1 of every step and of the run.
  The environment image Qory Apiary built and stores for the workspace
  (`Apiary.Environments.own_image/2`) has no parentheses: "Pull the images failed with
  exit code 1." The fix after the cause line, in the set-up's Test run and in the
  diagnostics, names who acts by the run's pool: on the Qory Pool, "Nothing in acme/shop
  needs to change." (no sentence for a run with no target); on a pool of the workspace,
  its admin. The failed `compose` step of a run that ended with `runtime_install_failed`
  has the same fix.
  A run whose pull ended with one of Forager's image codes (`image_missing`,
  `image_access_denied`, `image_rate_limited`, `image_registry_unreachable`) has that
  line too. Under Start
  machine, for a machine that did not start, the line states the machine's cause,
  such as "Qory Pool did not start a machine within 10 minutes." A run that stopped
  before its first agent session started has no note after the list: the failed row
  and its cause line state what happened. A run whose preparation stopped after a
  session's start, as at a failed wall, has no note about missing session events when no
  agent session ran its agent. When an earlier agent session ran its agent, that
  session's notes stay in its Run the agent: the note about a wall or missing hook
  events, or the note about its runtime. The meta line's reason shows a machine's cause,
  and "How it ended" a step's.

  The heading's time counts only the rows the list shows. It runs from the first row's
  start, Queue run's for a run a pool claimed, to the end of the last row: the `gone`
  report, else the latest end of the dispatch, the machine's start, a step, a session or
  Save the outputs. While the run is alive it counts up from the first row's start, "4 m
  13 s so far". The page reads the run's preparation again at each flush until it has
  settled: until the session's first item, or until the session started with no step
  running. After that it reads it at each `dev.qory.run.step_started`,
  `dev.qory.run.step_exited`, `dev.qory.session.started`, `dev.qory.runtime.result`,
  `dev.qory.session.exited` and `dev.qory.run.exited`, so a later session's join and
  start, a session's end and a push show on an open page. It also reads it when a version
  is pushed to the run's work item (the work item's artifacts topic), so a version pushed
  with no push step shows at once. The starter's `dispatched` and the redemption of the
  run's code are broadcast on the run's topic, so they show at once. On the Steps tab
  the page also reads them at each quiet tick (5 s) while Start machine is running.
  When the Run list appears on an open page, or a session's wall fails after its start,
  the page sends its loaded events again, into their places, and keeps the count of new
  events. A later step's or agent session's start adds its row with a new list, and the
  page sends no events again: the events after that start go into it.
- **The end reason** is one line of words (`RunComponents.reason_words/1`), the same in
  the meta line, under State in the rail and in the runs list's preview, and in the
  timeline's last item too unless the run was given an outcome: that item says the exit's
  reason, and the others the outcome's
  ([contract-assumptions.md](contract-assumptions.md), How a run ends):
  "time limit reached", "permission to run expired",
  "stopped, no outcome given", "interrupted", "machine stopped responding", "end
  unknown", "events refused", "couldn't check whether the run may go on: no answer",
  "couldn't check whether the run may go on: unreadable answer", "machine stopped
  responding" too for a run the lost-run check ended for 10 minutes of silence, for a
  paused run "usage limit" (`model_key_limit`) and "key not valid" (`model_key_switch`),
  which the timeline's "Session ended" item shows too in place of the code, the words
  of qory's end codes (below), for a run whose agent
  did not start "agent did not start" (`no_session`), "image registry not reachable",
  "no access to the image", "too many image pulls" and "image not found" (Forager's
  image codes), "no longer needed" for a run that ended while it waited, as its work item
  left its stage or its event cleared (`superseded`), and for a run that did not start
  its refusal: for a code of a check of the run's settings on the machine
  (`run_configuration_invalid`, `tool_unknown`, `image_unknown`, `image_not_allowed`,
  `image_user_root`, `variable_reserved`, `placeholder_conflict`, `mount_mode_conflict`
  and `mount_contains_forager_files`), "The run's settings did not pass a check on the
  machine (image_unknown).", with the code in mono in the meta line and the rail; for
  `engine_unreachable`, "The machine could not check an earlier run's container
  (engine_unreachable).", the code in mono there too; for any other code, "did not start"
  and the code in mono ("did not start: image_missing"); with no code, "did not start". A run whose starter sent its outcome
  with no state reads "the starter gave no outcome" in the meta line, the rail and the
  preview, after the state's word "Cancelled", with no "as its starter said" sentence.
  None names who or what ended the run. `workflow_not_in_harness`, which qory gives
  when the harness it composed for the run has no skill for the run's workflow, reads
  two sentences: "The harness has no skill for workflow analyze-request.", then where
  the harness came from, from the run's harness walk:
  "The harness comes from the harness file at the root of target acme/web-shop."
  ("repository" in a software workspace), "The harness comes from
  https://git.example.com/acme/harness, stack core." (or "folder" and the path, or the
  address alone), "The harness is the workspace's harness." for a harness section that
  lists modules alone, or "The harness is the Qory harness."; a hidden harness has the
  first sentence alone. The work item shows the same under "Explore did not
  start.". qory gives four codes for a read-only run it closes before a session joins
  it: `read_needs_wall` reads "read-only run with no wall",
  `read_needs_setup_outside` "setup runs inside the agent's container",
  `read_needs_no_nested_docker` "image has nested Docker" and
  `read_needs_setup_removed` "setup container not removed". The work item shows, under
  "Explore ended without a result.", one line that asks the admin of the machines for the
  fix, then the cause: "Ask the admin of your machines to set a wall in forager.yaml, then
  run Explore again. This stage only reads, and the machine has no wall."; "Ask the admin
  of your machines to set wall.setup to outside in forager.yaml, or remove it, then run
  Explore again. This stage only reads, and the machine runs its setup inside the agent's
  container."; "Ask the admin of your machines to choose an image without nested Docker
  in the target's environment, then run Explore again. This stage only reads, and its
  environment image uses nested Docker." ("repository's" in a software workspace); and
  "Run Explore again. The machine did not remove the setup container, so a process in it
  could still write the files.". Every text that names Explore here shows the name that the
  work item's process gives the stage. On the
  Qory Pool, whose forager.yaml a person in an organisation cannot edit, "Contact
  support." replaces the ask of the first two. A run that writes, with access `write` or
  `write-no-push`, that qory closes for want of a wall gives `write_needs_wall`, which
  reads "write run with no wall"; the work item shows "Ask the admin of your machines to
  set a wall in forager.yaml, then run Explore again. This stage writes, and the machine
  has no wall.", and on the Qory Pool "Contact support." replaces the ask. A run
  that builds its environment image and fails gives one of seven codes. Three say the
  cause is in the repository's development container configuration:
  `build_config_missing` reads "no development container configuration",
  `build_config_refused` "development container configuration not accepted" and
  `build_commands_failed` "a build command failed". `build_platform_failed` says the cause
  is on Qory's side and reads "environment could not be prepared".
  `prebuilt_image_too_large` reads "environment image too large" and
  `environment_image_missing` "image to build from not found". `prebuild_failed` is the
  code of builds recorded before the four codes that say the side, and reads
  "environment image build failed".
  The fix of the failed step's cause line (`Apiary.Runs.Preparation`), which the
  diagnostics document and the set-up's test run show after "Build the environment image
  failed with exit code 1.", reads, by the code:
  - `build_config_missing`: "northwind/storefront has no development container
    configuration. Add one on its default branch, for example
    .devcontainer/devcontainer.json.";
  - `build_config_refused`: "The development container configuration of
    northwind/storefront asks for something Qory does not build, for example
    dockerComposeFile. Change it; run #128's log shows
    what was refused.";
  - `build_commands_failed`: "A build command in the development container configuration
    of northwind/storefront failed. Fix it; run #128's log shows which command and why.";
  - `build_platform_failed`: "Qory could not prepare the environment for target
    northwind/storefront. Nothing in northwind/storefront needs to change." ("repository"
    in a software workspace);
  - `prebuilt_image_too_large`: "The environment image of northwind/storefront is larger
    than Qory accepts. Make it smaller, for example with a smaller base image in
    .devcontainer/devcontainer.json, or ask support to accept a larger image.";
  - `environment_image_missing`: "The image this build starts from is no longer in the
    registry. Nothing in northwind/storefront needs to change.";
  - `prebuild_failed` keeps "A workspace admin reads the cause in the step's output.".

  "#128" is the run itself, so it has no link there. Once retention deleted the run's log
  lines, `build_config_refused`, `build_commands_failed` and `prebuild_failed` show the
  retention line as the fix instead: "The step's output was deleted under the
  workspace's log retention, so the cause is no longer shown." The run page shows only
  "Build the environment image failed with exit code 1." in the step, and the code's
  words in the header. The work item of that run, and of each run that waited for its
  build, shows a line by how the build ended, with no fix, so
  the card asks for another round, which builds again (`Apiary.Stages.StopCause`):
  - `build_config_missing`: "The stage did not start, because northwind/storefront has no
    development container configuration. Add one on its default branch, for example
    .devcontainer/devcontainer.json.";
  - `build_config_refused`: "The stage did not start, because the development container
    configuration of northwind/storefront asks for something Qory does not build, for
    example dockerComposeFile. Change it; run #128's log
    shows what was refused.";
  - `build_commands_failed`: "The stage did not start, because a build command in the
    development container configuration of northwind/storefront failed. Fix it; run
    #128's log shows which command and why.";
  - `prebuilt_image_too_large`: "The stage did not start, because the environment image of
    northwind/storefront is larger than Qory accepts. Make it smaller, for example with a
    smaller base image in .devcontainer/devcontainer.json, or ask support to accept a
    larger image.";
  - `prebuild_failed`: "The stage did not start, because the environment for
    northwind/storefront could not be built. Its development container configuration, for
    example .devcontainer/devcontainer.json, may need a change; run #128's log shows
    why.";
  - `build_platform_failed`, `environment_image_missing`, any other end (a loss or a time
    out), and a run that waited when no run that built is found: "The stage did not
    start, because Qory could not prepare the environment for target northwind/storefront.
    Nothing in northwind/storefront needs to change." ("repository" in a software
    workspace).

  "#128" is the run that built, linked to its page where the reader may read runs. None
  of the four codes that say the side reads the `prebuild_failed` line. The run that
  built gets these lines only when it ended `failed` with one of the seven codes. A run
  that built and was lost reads as any lost run (below). Explore's tab shows "Explore did
  not start." for a run that waited, and "Explore ended without a result." for the run
  that built, over the same cause without
  its opening, for example "northwind/storefront has no development container configuration. …", "The
  development container configuration of northwind/storefront asks for something Qory
  does not build, …", "A build command in the development container configuration of
  northwind/storefront failed. …" or "Qory could not prepare the environment for target
  northwind/storefront. …".
  A run that ended with `timeout` reads "time limit
  reached" on its run page; the work item shows "Attempt 3 reached its time limit, so
  Build has no result." ("Build" is
  the stage's name, and "the stage" stands for a run with no stage), with no fix: another
  round is the next step. A run that qory closes with `next_session_failed`,
  `outputs_invalid` or `run_api_failed` reads "next session failed", "an output does
  not meet its output type" or "lost contact" on its run page. The work item shows, as the whole
  point, "Build stopped after the session Plan implementation (2): the next session did not
  start." ("Plan
  implementation (2)" is the name of the run's last session on its run page, its Start
  session without "Start session: ", `Apiary.Runs.Sessions.names/1`; a session with no
  workflow, which the run page names by its number, reads "Build stopped after session 2:
  session 3 did not start."; "The stage …" for a run with no stage; a
  run with no session number shows "The stage ended without a result."). It shows, after "The run
  stopped:" and with no fix, for a run whose first session never started, "its first
  session did not start.". A run closed with
  `outputs_invalid` whose end names the output that failed shows, as the whole point,
  "Build stopped: the output release-notes does not meet its output type."
  ("The stage stopped: …" for a run with no stage). A run whose end names none shows,
  after "The run stopped:", "the output walkthrough does not meet its output type."
  ("one of its outputs (walkthrough, decision-record)" for a stage with
  several outputs, "an output" when none is known). A run closed with
  `run_api_failed` shows, as the whole point, "Build stopped, because Qory had a
  fault." Explore's tab shows the same line under "Explore ended
  without a result.", then the reader's action (below), in place of the general line of a
  run without a result.
  Each other end code qory closes a run with for a cause it knows has words on the run
  page, and a cause on the work item
  (`Apiary.Stages.StopCause.end_code_words/3`); the words in parentheses are a software
  workspace's:
  - our side, then "Nothing in acme/shop needs to change.": `push_credential_missing`,
    "work could not be sent", "The stage's work could not be sent, because the stage had no
    permission to send it."; `push_not_recorded`, "sent work not recorded", "The stage sent
    its work to acme/shop, but the sending was not recorded."; `run_documents_invalid`,
    "run settings could not be read", "The machine could not read the run's settings.";
  - the pool's machine: `machine_setup_invalid`, "machine not set up for the run", "The
    machine was not set up for this run.", then on the Qory Pool "Nothing in acme/shop
    needs to change.", and on a pool of the workspace the fix "An admin of Main reads the
    cause on the page of run #128."; `runtime_install_failed`, "runtime could not be
    installed", "The machine could not install the runtime.", then another round;
  - a side the code does not say, then another round: `target_fetch_failed`, "target
    could not be fetched", "The machine could not fetch acme/shop."; `forge_unreachable`,
    "target not reachable", "The machine could not reach acme/shop.";
    `repository_check_failed`, "a step on the target's files failed" ("a git step
    failed"), "A step on the files of acme/shop failed on the machine." ("A git step on
    acme/shop failed on the machine."); `step_out_of_disk`, "a step ran out of disk
    space", "A step ran out of disk space.";
  - the agent's work, then another round: `push_scope_refused`, "files changed outside the
    plan", "The agent changed files that this step may not change, for example a file
    outside its plan, so the run's work was not sent."; `push_key_found`, "work contains
    a secret", "The stage's work contains the value of a secret, or is too large to check,
    so not all of it was sent."; `history_rewritten`, "earlier work changed" ("history
    rewritten"), "The agent changed the work that the run started from, so the run's work
    was not sent." ("The agent rewrote commits that the run started from, so nothing was
    pushed.");
  - the workspace's side, with its fix after the cause:
    `push_head_changed`, "changed outside the run" ("branch changed outside the run"), "acme/shop
    has changes to this work item that Qory Apiary has no record of, so the run's work was
    not sent." ("The branch of this work item in acme/shop has commits that Qory Apiary has
    no record of, so nothing was pushed."), fix "Undo those changes in acme/shop." ("Set
    the branch back to the commit that the push step shows."); `push_refused`, "target did
    not allow the work" ("push not allowed"), "acme/shop did not allow the run's work."
    ("acme/shop did not allow the push."), fix "Check that the connection for acme/shop may
    change it, for example that no rule in acme/shop blocks the change." ("Check that the
    integration for acme/shop may push to branches whose names start with qory/, for
    example that no branch rule protects them.");
  - the harness: `harness_invalid`, "harness stopped the run", "The stage stopped: a
    problem in the harness.", with no fix, as the card already shows Run Build again; for
    a harness shared with every workspace, the one built into Qory Apiary, the Qory
    harness of the workspace's type, or the Qory harness the workspace chose on the
    set-up step Harness, then "Nothing in acme/shop needs to change.". Where the run's
    end names the module that stopped it (`fault`), its `from` decides in place of the
    harness: `qory` reads as shared, `workspace` as the workspace's.
    Explore's tab says "The harness stopped this run." in its place.

  Below the cause, each reader reads the action their role allows, worked out when the
  page is shown (`Apiary.Stages.StopCause.end_code_action/4`): on the work item in place
  of the stored fix, on Explore's tab in place of who acts, and on the run page after the
  cause of the failed step and in How it ended. On the work item, the action of
  `forge_unreachable`, `repository_check_failed`, `run_api_failed`,
  `runtime_install_failed` and `step_out_of_disk` on a pool of the workspace says what to
  do if the run fails again: it follows the stored fix rather than replacing it, and Run
  another round stays the filled button. Whoever may change the
  organisation's connections reads the connection lines, whoever may save the
  workspace's harness the harness lines, and whoever may change the workspace's machines
  and pools the lines of its pool. "Explore" is the stage the run ran in,
  "Main" the workspace, "Acme" the organisation. A reader with no action below keeps what
  the cause and its stored fix say.
  - `push_refused`: an admin of the organisation, its stored fix, as above; anyone else, "Ask an admin of Acme to check that the connection
    for acme/shop may change it." ("…that the integration for acme/shop may push to
    branches whose names start with qory/.").
  - `target_fetch_failed`: an admin of the organisation, "Check that the connection for
    acme/shop still reaches it."; anyone else, "Ask an admin of
    Acme to check that the connection for acme/shop still reaches it."
  - `forge_unreachable`, `repository_check_failed`, `run_api_failed`,
    `runtime_install_failed` and `step_out_of_disk` on a pool of the workspace: its admin,
    "If it fails again, see the cause on the page of run #128.";
    anyone else, "If it fails again, ask an admin of Main to see the cause on the page of
    run #128.". `machine_setup_invalid` there: "See the cause on the page of run #128.",
    and "Ask an admin of Main to see the cause on the page of run #128.".
  - These six on the Qory Pool: an instance admin, "See the cause on the page of run
    #128."; nobody else has an action.
  - `harness_invalid` on the workspace's harness: its admin, "Correct the harness on the
    set-up step Harness." ("Correct the harness on the set-up step Harness or in the
    harness file of acme/shop."); anyone else, "Ask an admin of Main to correct the harness.".
  - `history_rewritten`: an admin of the workspace, "If it happens again, check that the
    harness's workflow does not change the work that the run started from." ("If it
    happens again, check that the harness's workflow does not rebase, amend or reset
    commits."); anyone else, "If it happens again, ask an admin of Main to check the
    harness's workflow.".
  - `prebuilt_image_too_large`: an instance admin, "Make the image smaller, or raise
    Largest environment image in Instance settings › Configuration.".

  A code whose cause names the target has no action for a work item with no target. Any
  other code keeps its line, with no action and no support line.

  A stop on a fault in Qory, not in the work item, pauses the work item. "Your decision on
  Build" then shows one line in place of the numbered points, "Paused: a problem in Qory,
  not in this work item.", in every kind of workspace, and under it **Run Build again**
  alone: no note, criteria, accept, other track or Move back. That round carries no note,
  even where a request sends one (`Apiary.Stages.resolve_escalation/5`), and starts the
  loop again at round 1, with its full rounds, as Run Build again does after any
  escalation. `Apiary.Stages.StopCause` is the one list of these stops
  (`paused_stage?/2`), so work that stopped before a version with a longer list shows the
  line too. They are:

  - on a harness shared with every workspace: `harness_invalid`, a failed check
    (`check_failed`), a run with no verdict, and a run that ended with an error or stopped
    reporting while its machine still responded;
  - on any harness and any pool: `run_documents_invalid`, `run_api_failed`,
    `next_session_failed`, `push_credential_missing` and `push_not_recorded`;
  - on a pool shared with every workspace: an agent or an image that did not start, a
    machine that stopped responding, `machine_setup_invalid`, `runtime_install_failed`,
    `step_out_of_disk` and `forge_unreachable`;
  - a run that did not start: a writing run with no work item, a cause that Qory Apiary
    cannot describe, and a refusal, such as `internal`, but for `model_key_missing`,
    `wall_required`, `credential_conflict` and the codes of a check of the run's settings on
    the machine, such as `variable_reserved`, which a person fixes
    (`Apiary.Runs.StartRefusal.person_fixes?/1`).

  Every other stop has a person's fix and keeps its text, as do the round limit, the return
  limit and a stage's verdict `escalate`. A run that a member cancelled does not pause.

  While a work item is paused, the server refuses each other act on it with `:paused`:
  Approve, Send, a round on a comment, Accept, another track, Move back, a member's start of
  a process, the answers and Approve at Explore. Close works, and so do events and a
  member's open session. The page sent from before the pause is drawn again and shows the
  line. The page has no box of questions or comments while it is paused. A run that pushed
  escalate or left open questions and then stopped on a fault in Qory stops its stage as
  `run_stopped`, so it pauses. Its questions stay open, and come back with the answers
  that the reader typed when the next run ends.

  The label on the stage's card, in the page's head and in the Work items list reads Paused
  in place of "Waits for a person". After `harness_invalid` so does the workflow's entry on
  the work item's Executions tab, and the run reads stopped in the list of its runs, as do a
  shared run's line and its newest session with no report; the other runs keep their words.
  The card has no "Waits for you" line, as the member has no point. Explore pauses
  by the same rules.

  A process that starts besides at take in, such as Resolve conflicts, stops only its row:
  the stage keeps its place, its gate or its question. While such a row is stopped, its
  cause is still open and no run of the stage works (`Apiary.Stages.beside_stopped/1`), the
  page shows that stop in place of what the stage asks: its gate, its questions, its inputs
  or its own decision. The block has one button, **Resolve conflicts again**, and no note,
  criteria or Approve. For a fault in Qory it has the pause line: one of the stops above, or
  the verdict `escalate` on a harness shared with every workspace whose points only offer to
  run again (`Apiary.Stages.StopCause.paused_beside?/2`). For every other stop, such as a
  refused model key or a machine of the workspace's pool that was lost, it has the points
  that a stage's stop has. For a process that an event starts, the cause is open
  while the adapter's record of that event is. A run of the stage that waits for the
  conflict to be resolved does not work. What the stage asks is back, with what the member
  typed, while the process runs again (its gate, not its stop: see below), once it passed,
  and once the adapter cleared the record. After Resolve conflicts sent the work item back to Build, a stopped Fix failed
  checks shows only once Build pushed (`Apiary.Stages.checks_held?/1`). With two such rows,
  the block is that of the process which comes first in the process file. A process that waits for answers shows its questions beside the gate, as
  before. While the block has the pause line, the Work items list reads Paused and the
  server refuses the same acts as for a paused stage, another round of the stage too; for
  another stop, the list reads the stage's row, so it says that the gate waits.

  While a run of a process beside the stage waits for a machine or runs, the page asks for no
  decision on a stop, of the stage or of another process beside it
  (`Apiary.Stages.works_beside/1`): it shows no block, and the stage reads Queued or Running
  by that run. The Work items list reads the same, and the work item is not in Waiting on
  you or its count. The stop is back when the run ends; if its process stopped too, that stop
  comes first. Only a run that goes on without a person hides a stop. These hide none: a
  queued run that a red base or a conflict holds, one that waits for variables, for a new
  sign-in or value of a model key, for a pool that can start its machine type, or for a
  machine that has not called for as long as makes a run lost, and one whose work item a
  member has in their program. An open work item page follows such a change, within five
  seconds for a model key or a pool; the Work items list and its count follow at the next
  event. The server takes an act sent from an older page meanwhile. The process's line under
  the title reads Queued until its newest run is handed over, and is gone once that run ended.

  A run of a process's start that dies before its first session stops the process too,
  whatever started it: an event, a request for changes, a comment, or a member from the "…"
  menu. The block is the same. The note stays unread, so **Analyze feedback again** starts a
  run that reads it. Two such runs show no block: one that a member cancelled, unless an
  event started it, and one that a member started on a change request that they named.

  A run that stopped with `harness_invalid` on a harness shared with every workspace is
  stored `failed` and reads Stopped wherever its state shows: on its page "Stopped ·
  harness stopped the run", with no "Continues in run", and in every list. It keeps the
  mark and colours of a failed run, and its page keeps its cause line. The runs list's Stopped filter finds it and Failed does not,
  Ended badly does not count it, the overview does not count it as failed, and a target's
  counts leave it out of ended badly. These lists use
  `Apiary.Stages.StopCause.paused_condition/0`, the rule of `paused?/1` as a query
  condition. The diagnostics API keeps the stored state `failed`.

  A run whose every model key the provider refused, `failed` with
  `model_key_unauthorized`, reads Stopped in the same places, "Stopped · key not valid",
  and on the work item's Explore tab; `paused_condition/0` takes it too. Its row in the
  stage's list of runs reads "Stopped · key not valid" (`Apiary.Dispatches.Pause`). Its
  stage does not pause: the work item keeps its escalation, whose point reads "Not
  valid: Team sign-ins.", with the names of
  the run's model keys, each once, joined with commas
  (`Apiary.Runs.Waiting.key_names/2`): a key's label, else its provider's name. A key of
  a provider that is deleted or of another organisation has none; with no name the point
  reads "Access was refused."

  A cause that names the target reads "The stage ended without a result." for a work item
  with no target.

  Explore's tab shows these under "Explore ended without a result.": the cause as a
  sentence, then who acts as on the work item, with "An admin of Main can see the cause on
  the page of run #128." for its admin. For `run_api_failed` it shows the work item's line,
  "Explore stopped, because Qory had a fault.", then the
  reader's action, where it showed the general line of a run without a result before. Its step card keeps "Attempt 1 ended without a
  result.". A run whose agent did not start reads
  "The agent did not start, because the machine could not pull the image." when its
  first failed step of the machine's side was an image step or it ended with one of
  Forager's image codes, and "The agent did not start on the machine." when it was a
  join or a wall step. On the Qory Pool, "Nothing in acme/shop needs to change." follows
  (none for a work item with no target) and the card asks for another round. On a pool of
  the workspace, the fix "An admin of Main can see the cause on the page of run #128."
  replaces "Run Build again.". A run that ended with `session_lost`, or that the
  lost-run check ended for 10 minutes of silence, reads "The stage stopped: it was lost,
  because its machine stopped responding. Nothing in acme/shop needs to change.". A run
  lost another way, and a run with another end, keep their lines. Explore's tab shows the same causes: "The
  agent did not start." over "The machine could not pull the run's image." or "The machine
  could not start the agent.", and "Explore stopped reporting." over "Its machine stopped
  responding.", then who acts as on the work item, on a pool of the workspace "An admin of
  Main can see the cause on the page of run #128.". Its step card reads "Attempt 1
  stopped before its agent started, so Explore has no result." and "Attempt 1
  was lost when its machine stopped responding, so Explore has no result.", with "That was
  attempt 3 of 3, the last attempt of this take in." after it on the last attempt. The
  Thread reads "Attempt 2 (Run 20) was lost when its machine stopped responding, so Build
  has no result" for such a lost run, and "Attempt 2 (Run 19) stopped before its agent
  started, so Build has no result" for a run whose agent did not start ("Explore" at
  Explore). Any other code is the run's starter's, shown as given with spaces for
  underscores: "no longer needed".
  A run a pool's claim registered whose machine never started it reads its cause in
  the meta line, the rail and the preview: "No machine was made: <the starter's reason>."
  when the starter released its dispatch, "The pool did not start a machine within 10
  minutes." when the dispatch's lease lapsed, "The machine stopped before it started the
  run." when the machine's log came first, and, for a run lost with its run code never
  redeemed, "The machine did not start the run within 15 minutes of the request." A run of
  the queue that ended before its handover because of a fault, such as a harness that could
  not be read (`harness_unresolved`) or a failed build of its environment
  (`build_failed`), reads "The run did not start." there.
- **The rail's State and Exit.** State is the state's dot and word, with "Registered only"
  under Pending for a run that registered, or "Ping only" for a run that only pinged,
  stored before the registration replaced the ping, and the end reason's words under it. Exit, on a session's run whose exit was
  recorded, whatever its state, is the runtime's exit as recorded, in mono: the signal
  ("SIGTERM"), else the code ("0", "1"), and "not recorded" for `-1` without a signal,
  the placeholder of an exit that holds no exit status of the runtime's.
- **The timeline's last item** is one kind for every end: "Run ended", then the end
  reason's words, else the runtime's exit ("exit 1", "SIGKILL"; nothing for `-1` without
  a signal, nor for an exit with no code at all), then how long the run ran. Its mark is the state's: a check for Completed, a grey stop for
  Cancelled and for Stopped (a paused run), an amber signal-slash for Lost and a red x-mark
  for Failed, a run that stopped on a fault in Qory included. A run that paused after it
  pushed its questions or a proposal ended Completed, and its last item is a completed
  run's, with no reason. A run whose agent ended it with the verdict `escalate`, read
  Failed, has a failed run's last item, with the red x-mark and the first point of that
  verdict as its end reason; a run its starter said failed keeps its exit's item. A run
  that did not start ends on "Run did not start" and the
  refusal's code in mono, with the red x-mark.
- **The announcer** (`#run-announcer`) says a change of state at once: "Run started.";
  "Run completed after 12 m 04 s.", or "Run completed."; "Run failed with exit 1.", "Run
  failed with SIGKILL.", or "Run failed." where the header says no exit; "Run did not
  start."; "Run cancelled: time limit reached.", or "Run cancelled." with no reason; "Run
  lost: machine stopped responding." for a run whose exit's state is `lost`, and for one
  the lost-run check marked for its silence; a paused run as its page reads it, "Stopped ·
  usage limit · Continues in run 15", or "Stopped · usage limit" where no run continues
  it (`ApiaryWeb.PauseWords.line/2`); a run that stopped on a fault in Qory as its header
  reads it, "Stopped · harness stopped the run"; and "Heartbeats resumed." when a quiet
  run is heard again. A state stored under an older name is said as its new state.
- **A run through a gateway** looks as any run: its Machine or pool is the machine or pool that registered it,
  and its Host the machine the runtime ran on.

## The terminal

`<.terminal>` in `RunPageComponents` is dark in both themes: the recorded output's colours
are written against a dark ground. It fills the window below the tab bar, never under
380 px. It has two views, **Transcript** and **Raw**, as a two-button segment at the bar's
start when the run has both.

- **Transcript** (`ApiaryWeb.TranscriptComponents`) is the session drawn by the LiveView
  from its runtime events (`dev.qory.runtime.*`), in sequence order, as HTML in the mono
  font. It reads no runtime's output format, so a runtime whose Forager descriptor maps
  its output to these events needs no change here. Its lines:
  - a prompt: `❯` and the prompt, from `runtime.prompt_submitted`, or a text whose `role`
    is `user`, such as a subagent's prompt (the Timeline shows it as a Prompt row);
  - a tool call: `⏺`, the tool and the first line of its `summary` in brackets
    (`⏺ Skill(harness:greet)`), or the tool alone without one; under it, after `⎿`, the
    first 3 lines of the result the runtime gave the model (`runtime.tool_result`), then
    "%{number} more lines", which opens the rest, read whole, and "Show less", which
    folds it again. A string result shows as written; of an array of blocks, each text
    block's text shows, and each other block its type in brackets. A call with no result
    has no line under it. A denied call shows `⎿ Denied:` and the reason, or "Not run:
    denied" without one, on one line; a failed call shows its error, in the failure
    colour only where the run ended on that call. When lines of another agent arrived
    between a call and its result (a subagent's lines under its Task call), the result is
    drawn after them, at the call's indent, by sequence and agent alone;
  - a text: `⏺` and the text as Markdown through `Apiary.Sources.Body`, as on a work
    item, with each line kept (`hard_breaks: true`), and no HTML of the text; thinking
    with text is folded under "Thinking", and empty thinking is left out;
  - the result: `✓`, or `✗` where the run ended on it, else `⏺`, and its outcome, turns,
    duration and cost, without its text, which the text line before it shows.

  A subagent's lines are indented. A text or result the session cut at 64 KiB ends with
  "Cut at 64 KiB. Raw has every byte.". Each line read from the session's output has a
  **Raw** link at its end, shown on hover and on focus, named "Show line %{number} in
  Raw": the server finds where that line starts in the log (`Record.log_offset/5`,
  counting the session's stdout chunks outside steps, as Forager counts `line`), and Raw
  is read again with that line marked at the top of the screen; a Raw that showed stderr
  alone shows both streams. The Transcript is a window of the items, as the Timeline is:
  "%{number} earlier events" and "Load newer" load more, a live run adds its lines as
  they arrive, and the end is followed while the reader is at it. A Timeline link
  (`?seq=`) brings its line into view. Wrap is off as the Transcript opens: a tool's line
  and its result's lines are cut at the box's edge with `…`, and a text wraps; Wrap on
  wraps every line.
- **Older runs.** A run recorded before Forager sent texts, results and denials shows
  its tool lines, and each turn's last message (`turn_finished`) in place of the texts; a
  tool's line opens to what the tool returned, as JSON. With neither texts nor turn ends,
  the result shows its text.
- **Raw** is the log's bytes in xterm.js. The `Terminal` hook reads them from the run's
  log endpoint and hands them to xterm.js as `Uint8Array`s, never decoded strings, in
  slices per frame so a long log does not block input, and interprets none of them. A
  sequence that scrolls, inserts or deletes more than 10,000 lines, or repeats a character
  more than 65,536 times, is dropped, as no screen needs it and carrying it out held the
  page for seconds. The bytes never cross the LiveView socket: the LiveView sends the
  foot's numbers and a signal that the log advanced. xterm.js is vendored under
  `assets/vendor/xterm`, built as a separate bundle and loaded the first time Raw shows,
  by no other page. The screen is `role="log"` with `aria-live="off"`, with the note under
  the box.
- **The view it opens in.** A run on pipes with a Transcript opens in Transcript, or in
  Raw when that is the reader's choice, kept in `localStorage`. A run on a pseudo-terminal
  opens in Raw, as its log is cursor movement, and so does a run with no runtime events.
- **The recorded width is kept.** A run whose record says its pseudo-terminal's size is
  drawn at those columns and rows, centred only inside the box's darker ground, which
  fills the column; it scrolls inside the box when it is larger. A run on pipes is fitted
  to the box, with Wrap.
- **The bar**: the view, then Raw's stream (stdout, stderr or both), search (`/`), follow
  (End) and wrap, which show only in Raw; in the Transcript, **Jump to end** (End), which
  loads the lines after the window and follows the end, and **Wrap**; the **text size** (A−, A+, 11 to 18 px, and Fit,
  the largest size at which a recorded screen's columns fit), a reading preference kept in
  `localStorage` for both views; download; **Focus** (`f` outside a field; Escape
  leaves), a class on the root that folds the shell, the header, the tabs and the rail
  away so the box takes the window; and **Full screen**, the browser's, on the box, shown
  only where the browser has it. A narrow box names its buttons on hover only (a
  container query), so the bar never wraps. Search reads Raw's screen, so typing in it
  shows Raw ("Search the log. Searching shows the Raw view."); with no match, an ended run
  shows the start of its log.
- **Access and retention.** The tab is `run.read_log`'s, as tool results are log content.
  The Transcript follows the events' retention and Raw the log's, and the log goes first:
  a run whose log was pruned shows the log's pruned notice and the Transcript alone.
- **No output.** For a run with neither a log nor runtime events, the column shows an
  empty state in place of the box.

## The stages canvas

`<Canvas.canvas>` in `ApiaryWeb.StagesLive.Canvas` draws a process's stages with React
Flow (`assets/js/canvas.js`, a separate bundle loaded on first mount). Workspace settings ›
Workflows, Instance settings › Workspace types, a workspace type's page and a work item's
Executions tab use it.

- **The column.** The stages lie top to bottom on a dotted ground (dots 20 px apart, the
  theme's text colour at 22 %), each a 360 px card with its name (18 px), its description
  where it has one (14 px, muted, plain text with its line breaks, wrapped and cut to
  three lines, in full in its title and in the inspector's Description field), its
  workflows and loops (16 px; a loop is a dashed box inside the card, labelled with its
  rounds), its gate line and its alert lines, joined to the next card by an arrow. A
  workflow with a return has one line under its name (13 px, muted), in a loop too:
  "Returns to Build, at most 2 times", or "Returns to this stage, from the start, at most
  2 times". The gate line of a last stage that hands the change over reads "Gate: change
  requests merged, or a member approves", and the inspector's choice "The change requests
  are merged, or a person approves" (`ApiaryWeb.StagesLive.Words`). The
  cards are drawn at zoom 1; a pinch or the zoom buttons zoom from 0.75 to 1.5. You
  reach stages out of view by scrolling the canvas; there is no "more" control.
- **Edit mode** (`mode={:edit}`): a "+" above the first card, between two cards and below
  the last adds a stage there. You drag a card to a new place, or move it one place with
  the up and down arrow keys; Enter opens it in the inspector beside the canvas.
- **View-only mode** (`mode={:view}`): no "+", no drag and no move. With
  `selectable={false}` a card opens nothing and Tab passes it by.
- **The buttons**, at the canvas's top right in both modes: Zoom out, Zoom in, **Focus**
  (`f` outside a field; a class on the root that folds the shell and the sidebar away so
  the box takes the window; Escape leaves) and **Full screen**, the browser's, shown only where the browser
  has it.
- **Size.** In a `.q-canvas-fill` box (app.css) the canvas takes the rest of the window,
  as the terminal does: from 1024 px the page is the window's height, every element down
  to the box stretches, and the box takes the rest, never under 380 px. A `.q-canvas-side`
  after the canvas in that box (the inspector, or a side panel) sits beside it, 30rem wide
  unless `--q-canvas-side` sets another width, and scrolls; below 1024 px it goes under
  the canvas, which is then 70 % of the window tall. Focus and Full screen show the whole
  box, the side too. Outside such a box the canvas is as tall as its column. A box that
  is the page's first element, or comes right after the shell's notices while no notice
  shows, starts at the top bar, with no page padding above it.
- **The settings pages.** Workspace settings › Workflows and Instance settings › Workspace
  types each have two tabs under the page's title (`page_tabs/1`, `place="section"`):
  **Stages**, at the page's address, is the canvas with the inspector beside it in a
  `.q-canvas-fill` box, right under the tabs; **Details**, at `?tab=details`, starts with
  the page's sentence, then every other setting (on Workspace types the type's Name,
  Summary and How it works first) and the history. The version line, **Save**, **Save
  as trial** (Workspace settings only) and **Discard changes** are at the right end of the
  tabs' row on both tabs: one draft has the edits of both, and a switch of tabs keeps it.
  Details' **Default machine type** and a workflow's **Machine type** in the inspector are
  selects of the instance's machine types by name ("Large: 4 vCPUs, 16 GiB"), each with
  its key as its value: the default's first, "Default (Standard)", and a workflow's
  "Workspace default (Standard)", with "Default (Standard)" also for a workflow set to
  `default`. A key that no type has is the first option's value, with its words, so a
  save keeps it; a value that breaks the key's pattern stays as one more option. A member
  who cannot edit gets both selects with the same value and options, disabled, and the
  Details form sends no change. Its hint on Workflows is "Workflows that
  pick no machine type run on this one. The people who run this Qory Apiary add machine
  types."; on Workspace types, "New workspaces of this type start with this default. Add
  machine types in Instance settings › Machine types.", with a link. The page exists
  wherever this one does, because `workflow_model` needs `factory`.
  Workspace settings adds a row under the tabs for owners and admins (`process.edit`), on
  both tabs:
  **Export process.yaml** downloads the current version, with no draft or trial. The text
  beside the button is "Commit this file to a harness repository. Workspaces that use
  that harness get it at their next update.", and "Gates that list people export as all
  members." follows it when a
  gate of the current version lists people. The file has each machine type key as the
  version has it, with no line about it.
- **Lanes.** A `qory.process/v2` file is drawn as one lane per process, top to bottom in
  rank order (`ApiaryWeb.StagesLive.Canvas`, `laneCard` in `assets/js/stage_card.js`).
  The order of the lanes shows the rank, the order of the file's processes; no line on the
  page says it. When runs of two processes wait to write the same place, the run of the
  higher lane goes first. Each lane has its number, its name and
  its starts, one per line: "When taken in", the label the workspace's integrations give
  the event kind (the kind itself in code font where none does), "When a member gives
  feedback" and "From the … menu". The take-in process's lane frames the stage cards;
  each other lane has its step, the workflow by the name its stack declares ("No
  workflow" for none), or each stage's name for a process of several stages. **Add
  process** sits under the last lane. A lane alone has no grip. On Workspace settings ›
  Workflows a `qory.process/v1` file reads as v2: one process, Deliver, which starts at
  take in, with its stages. Every read gives the same ids, and any Save stores v2. On
  Instance settings › Workspace types a type's v1 file reads as v2 the same way, as one
  process, and Save stores v2. The view-only canvases, a template's page and a work
  item's Executions tab, show a v1 file with no lanes.
  On Workspace settings › Workflows, owners and admins (`process.edit`) drag a lane by its
  grip, or move it with the up and down arrow keys, to change the rank; the take-in
  process's lane takes its stage cards with it while it is dragged. **Add process** adds
  a process last, with one step that runs the first workflow offered and no gate; it is
  named after that workflow and starts only from the … menu. A click on a lane but the
  take-in process's opens it beside the canvas, in place of the stage, as "Edit Fix failed
  checks" with **Starts** (none, "When a member gives feedback", or a kind the
  integrations label, but `change.review_commented`, `change.base_failed`,
  `change.checks_passed` and `ticket.change_linked`), "From the … menu", **Workflow** for a
  process of one step
  ("No workflow", then the workflows offered; a process named after its old workflow takes
  the new one's name), and **Rounds before a member is asked**, 1 to 10 (2 where the file
  sets none). A round limit that is no number from 1 to 10 changes nothing and shows
  "Choose 1 to 10 rounds." under its field. Every change is part of the draft, and
  **Save** keeps the whole file, its starts and the rank, as one new version; no other
  approval of the starts follows. For a member the lanes are read only: no grip, no
  **Add process**, and a lane opens nothing; the server refuses every change of the lanes
  from a member.
  Instance settings › Workspace types, the template's page under New workspace and New
  workspace's preview (`ApiaryWeb.WorkspaceComponents.process_preview/1`) show the lanes
  read only: no grip, no **Add process**, and a lane opens nothing.
- **The inspector.** A stage's form has fields for the stage's name and description, then
  four boxes (`sect/1`, `q-sect-side`) in the order a stage works: Inputs, Sequence,
  Outputs and Gate.
  A member who cannot edit the process (`process.edit`) gets the same inspector: the same
  boxes, rows, folds and lines, with the same values. Every field is disabled, as a time
  limit is for whoever `time_limit.edit` refuses. The heading is the stage's name, such as
  "Explore", where an editor's is "Edit Explore". There is no **Remove**, no **Add** button, no **Save time limit** or
  **Save model choice**, and a fold's line has no **Change** or **Close**; the line still
  opens the fold. The form sends no change event, and the page refuses each edit event
  from a member.
  Each workflow is a row with its name, then one line in a native `<details>`: **Machine
  type: Workspace default (Standard)**, ending in **Change**, or **Close** while open. Its
  fields stay in the form while closed. A refused machine type shows on that line while
  the fold is closed. A key that no type has shows "Pick a machine type: no type has the
  key browser." under that line, and in the fold, above the picker, the notice "Draw
  mockups: pick a machine type." with the `process.yaml` that sets the key and the type
  the runs start on; on Workspace types the notice is the line.
  The check's words are in the fold, and on the row for a screen reader and as a title;
  the cross keeps its words on the row.
  Under that line a workflow the harness lists has one line, with no Change and no field,
  with the access level of its runs: **Access: Read only (set by the harness)**; with the
  levels Write, no push and Write and push, the same line. Where the stage's entry in
  `process.yaml` has a lower `access` than the harness's stack declares for the workflow,
  the line shows the lower level first: **Access: Read only (set for this stage; the harness
  allows Write and push)**. Where the `access` of its process is what lowers it: **Access:
  Read only (set for this process; the harness allows Write and push)**. Neither raises the
  level. A workflow the harness does not list has no Access line; its row has the mark "Not in the harness". A workflow the harness
  lists with no access level that Qory Apiary knows has no Access line either. The form
  writes no `access`, and a save keeps the entry's and the process's. Workspace
  types has no Access line.
  The last line of a workflow is its return, in a `<details>` too: "On changes requested:
  do not return" for a workflow with none. Its select, **On changes requested, return
  to**, offers **Do not return**, each earlier stage by name and **This stage, from the
  start**; with a stage picked, the fold has **Returns at most**, 1 to 10, and the line
  "At the third return, Qory Apiary escalates to a member." A workflow in a loop has the
  same fold. Its run returns only when it asks to go back, so its select, **On a request
  to go back, return to**, offers only **Do not return** and **This stage, from the
  start**, and its line reads "On a request to go back: do not return" or "On a request
  to go back: return to this stage, from the start, at most 2 returns". A return in a
  loop to another stage shows "In a loop, pick this stage or Do not return." on the line
  and for a save. **Remove loop** keeps a workflow's
  return, which is then a return outside a loop.

## A stage's tab

A stage's tab on the work item's page shows the stage's outputs for people first, each in
a frame: a mockup first, then the others, the first frame and the first frame after the
mockups open (`ApiaryWeb.WorkItemComponents.stage_tab/1`). After them comes
one folded section, "Agents' working documents (2)", with the number of frames in it and
the line "What the agents wrote for their work. You can read it here; nothing in it needs
you." It contains the frames of the types whose entry in `artifact_types` of the process
version the work item is in has `audience: agents` (`Apiary.Processes.agent_types/1`, from the
version's harness record). Each frame inside is folded and opens as it does outside the
section, and its version is read only when it opens. A frame that shows an output or an input
as a link, such as a picture on Build's tab, has the link alone. A version that does not count
keeps its mark under the link or the title, such as "cancelled, not counted". The work item's
Artifacts list has the same link, the file count and the run.

- `audience` is `people` or `agents`. An entry with no `audience` is for people, so a
  process that never sets the key has no section, and a type such as `feedback` stays with
  people unless its entry has `audience: agents`. The rule reads only the key, never a
  type's name, so it works the same in any kind of workspace.
- The section is the same for every reader who can open the tab, a viewer included. The
  frames keep their ids, so a link with `?open=<type>` to a type in the section opens the
  section and the frame.
- Where the stage has no output for people yet, such as a running Build that has stored
  only its plan, the tab shows the run line and the folded section.
- While the stage runs again after a later stage returned the work item to it, the heading
  over its outputs reads "Build is running again, sent back by Verify.", or "is queued
  again", with the blocking findings that sent it back right below it, on every target
  (`Apiary.Stages.sent_back/1`), and no line on what the agent reads. A finding stays there
  once the stage answered it as fixed: the list says why the stage runs, not what is left. A
  return with no finding stored lists the points of its verdict, with no badge. So does a
  return by another process whose verdict has a `go_back` point: "Build is queued again, sent
  back by Resolve conflicts." The heading
  stays for each run of the stage, a
  retry too, until the stage passes its gate, or a member asks for changes, sends comments,
  runs another round on a comment from outside, resolves its escalation other than by
  running a stopped run again, or moves the work item. A run that answers or comments
  started says those instead. The later stage's tab reads "Verify sent it back to Build.",
  with Build a link to its tab, until that stage runs again.
- A work item whose stage the process no longer has waits: its stage reads "Waits for a
  person", and the card has "Its stage was removed. Move it to another stage." with the
  list **Move to** of every stage, a note and **Move**.
- In a stage that only a trial has, an owner or an admin acts in that trial. For any other
  member an act but a move shows "This stage is only in a trial. Ask an owner or an
  admin."

Explore's tab shows the proposal, then each other output that Explore's gate approves, in
the same frames (`ApiaryWeb.WorkItemComponents.explore_tab/1`).

A mockup of pages in its frame shows as on its version's page: see "A mockup of pages"
below.

## An artifact's names

An artifact's title is its type with a space for each "-", its name where it is not `main`,
and the version's number: "build plan v1", "mockup checkout v1"
(`ApiaryWeb.ArtifactComponents.title/2`). It is the heading of the version's page and the
artifact's row in a work item's Artifacts. Ids, addresses and the names of downloads keep
the type's id.

The page of a version of a structured type shows its JSON as a table. The row of a
member has the `title` that its property has in the type's JSON Schema, through
`properties`, `items` and `$ref`s to `$defs`: for a run's version, the schema of the
process its run works by, else the workspace's type's. A property without a title, or a
type without a schema, gives the member's name with spaces for "_" and "-" and a capital
first letter: "Acted by" for `acted_by`.

## A mockup of pages

A version of `mockup` with a `screens.json` shows its screens in a sandboxed frame, on
the version's page and in its frame on a stage's tab (`ApiaryWeb.ArtifactComponents.view/1`).
Its header is one line: "Mockup", on a stage's tab with its version beside it, then
**Comment** where the page has it, **Show clickable areas** and **Full screen** at its
right end
(`ApiaryWeb.ArtifactComponents.mockup_controls/1`).

- **Show clickable areas**, on when the page opens: every link of the screen, and a button
  that is one, has a ring of a light and a dark line, which shows on any colour, and a wave
  in `--q-ring` that spreads from it and fades. The lines are drawn inside the edge too,
  for an element whose parent clips the outside. With reduced motion the ring stands still.
  The colour is the light theme's, or the dark theme's when the system's colour scheme is
  dark, whatever theme the person chose in Qory Apiary. While the switch is on, the ring
  replaces the element's animation and box-shadow, and a link with no rounded corners gets
  small ones. The frame runs no script, so the ring is a style that the screen's route adds
  (`ApiaryWeb.ArtifactMockupController`). Turning the switch loads the frame again at the
  screen it showed, on a page without **Comment**.
- **Screens**, a sidebar at the left of the frame, as high as the frame and always shown:
  the line "5 screens · 1 of 5 seen", then the numbered screens, which scroll in the
  sidebar when they are many. The sidebar is narrower from 1024px to 1280px; under 1024px
  the list is over the frame, at most 30% of the figure's height. A click anywhere on a
  row opens its screen. A screen the reader opened in the frame, by the list or a link of a
  screen, has a check mark; the screen shown has a tinted ground and a bar of `--q-ring` at
  its left. The marks are per person and per version, so a new version starts unseen
  (`Apiary.Artifacts.SeenScreens`), and the frame loads it when it arrives. The screen
  shown is per browser window, and stays marked after the connection drops while **Show
  clickable areas** is on (`ApiaryWeb.ArtifactLive.MockupViewer`).
- **Comment**, off when the page opens, for a page that gives the view `commenting`. While
  it is on, a click in the frame is on the element there, or on the screen as a whole
  beside every element, and opens no screen. The element under the pointer has a tinted
  ground and a ring. **Show clickable areas** is off meanwhile, and turning it on turns
  Comment off. The wheel scrolls the screen, and a part of it that scrolls, as before. With
  the keyboard, Tab goes from element to element and Enter clicks. On such a page neither
  switch loads the frame again: the screen stays where the person scrolled it
  (`ApiaryWeb.ArtifactLive.MockupLayer`).
- **The field of a comment** opens over the frame under the click, above it where there is
  no room, and always inside the window; a dot marks the click. The frame takes no click
  while the field is open. Escape cancels it, and does not leave Full screen. The page
  gives the field as the slot `:spot` (the `MockupSpot` hook), and on a work item's page it is
  the field of every comment (below).
- **Pins**: a comment's number, in a circle at the top right corner of its element, or of
  the screen for a comment on the whole of it; two on one element are side by side. They
  show with Comment on and off. After a comment is added, the frame opens its screen at
  its element, about where it was.
- **Full screen**: the list and the frame cover the page in the browser's window, over the
  header and the menus. It never asks the browser for its full screen, as a film's does.
  **Leave full screen** and the switch are over the list, and nothing fades. Under 768px
  the list is over the frame there too. The focus stays inside, and the page behind does
  not scroll. Escape or Leave full screen leaves, and the focus goes back to Full screen.
  A click in the frame moves the focus to the figure, so Escape works and Space or Enter
  presses no button. A card that the page marks with `data-mockup-beside` is a column at
  the right of the frame from 1007px, and takes the focus too; under that width it is not
  shown.
  A key pressed inside the frame does not reach the page: after Tab moves the focus into a
  screen, Escape works again once Tab has left it.

## A written output

Every document an agent wrote has one style wherever it is shown (`.q-written`): a spec, a
proposal or a decision record, a proposal's Sources, a question's context, and the quotes of
a criterion and of a proposed wording; on a stage's tab, on Explore's tab, the Questions
tab, a version's page and a run's page. The text is 15px on 1.55 in a column of at most
720px; `#` is a large title, the paragraph after it (or the first of several) is the lead at
17.5px, `##` and `###` are headings, bold is in the text's colour, and a quote is set apart.
A ticket's body and a session's transcript keep their own style.

A short text that an agent wrote inside another part is formatted Markdown too, in the size
of its place, with its line breaks kept and raw HTML shown as text
(`WorkItemComponents.run_text/1` without `written`): a reply to a review comment, an open
question, an option's explanation, the reason of a decision, a criterion and its observed
line, a finding, a point of a review, a line of **Look at this before you accept the work**
and a run's note on a version.

Where the text is part of a line, it keeps its inline marks alone: bold, emphasis, code and
strikethrough (`ApiaryWeb.ArtifactLive.Markdown.inline/1`, rich text). A link is its words,
an image its alt text, raw HTML its text, and blocks and line breaks are one line. In a line
and in a short block, the stars and underscores of a path, a glob, a name or a product stay:
`src/__tests__/a.ts`, `lib/**/*.ex`, `__init__`, `2*3*4`. So show a question and a
decision's reason in the line of a fold, an option's title, a point under **Your decision on
Build**, the fix after "To fix:", a criterion after its id, why the work started at a stage,
an agent's option given as the answer, the lines of a gate's changes, a scenario's title and
steps, and the agent's last message after "How it ended". A tooltip, an `aria-label` and the
line under Verify's film have the same words without marks (`QoryUI.RichText.plain_text/1`). What a
person wrote shows as written.

## A work item's Executions tab

The Executions tab, after the stage tabs and before Questions and Thread, at
`/work/:number/executions`, shows where the work item has been and where it is
(`ApiaryWeb.WorkItemLive.Executions`). It exists with `workflow_model`; without it the
address opens the work item. It is the stages canvas in view-only mode, with no card to
open, for the process version the work item is in. A gate that lists its approvers names them, as
Workspace settings › Workflows does.

- **Only the work item's track.** Each card shows the lane of the work item's track, with
  no track heading and no line of the tracks that skip the stage or that a gate offers. A
  stage the track skips has no card. A work item on no track yet, such as one in Explore,
  shows every lane.
- **The state of each workflow entry**, a badge under its name, read by its place in the
  stage's sequence, so a workflow named twice has a state for each place: Done (its
  verdict passed, or the run or session ended normally with no verdict), Running,
  Queued, Paused (its run stopped on a fault in Qory,
  `Apiary.Stages.StopCause.paused?/1`), "Paused · Starts at 14:00" (its newest run
  continues a paused run and waits on a limit of its model keys: a cooldown, or the
  report wait after a refused access; it reads Queued while that run
  waits for a sign-in, a new value or anything else, or once a pool claims it, and
  Running once the run starts), Stopped (its newest run is a paused run), Waits for a
  person (its verdict is escalate and the stage waits on its run: its escalation or its
  questions are open), Did not pass (its verdict, or it stopped or failed), or Not
  started (no run yet). A session reads the verdict it stored, not how its run ended
  after it, and a session that has not reported reads Running or Queued while its run
  does. The state is read from the stored runs and sessions (`Apiary.Stages.runs/1`,
  `run_sessions/1`) of the current take in and follows the newest pass; every workflow
  of a stage after the current one reads Not started, also after a move back, and its
  list still has its earlier runs. A run that ended before it started (undone,
  superseded, released or closed) counts for nothing. A loop shows the round of its
  newest run beside its limit, "at most 3 rounds · Round 2 of 3", and its workflows show
  that round. A run counts for the place in the sequence it ran at; a run from before
  runs kept their place, or one that ran under another process version, such as before an
  update of the process, counts for the first entry of its workflow.
- **The newest pass.** A Send at a gate, feedback and another round start a stage again.
  The new pass is the newest run of a stage that runs its workflows as one run, else the
  runs from the one whose place and round come before those of the run before it. It
  starts at the earliest of its first run's place and the places the runner passed over
  in it, so a pass that feedback or a Send start begins at the first entry. From
  the place where the new pass starts, inside a loop and outside one, a workflow reads
  Not started until the new pass reaches it; an entry before that place, which the
  new pass does not run again, keeps its state. The old pass's runs stay in each list.
- **The current position.** The current stage has "Now" beside its name and the ring of a
  selected card; the workflow that runs or waits for a machine has a blue ring. A work
  item that ended, finished (its last stage's gate passed) or closed, has no "Now": the
  stage it ended at keeps its workflows' last states. A later stage with no workflow has
  "Not started" beside its name. In a stage the work item
  has left, a workflow with no run in the take in is hidden, and a loop left with none; a
  stage passed over whole keeps its workflows with no badge. From the current stage on,
  an entry whose condition is not met today, such as `{input: demo-scenarios}` before
  the demo scenarios exist or `unless: {feedback: new}` while feedback waits, is hidden
  while it reads Not started (`Apiary.Stages.held_entries/3`); it shows Not started
  once its condition is met, and an entry before where the new pass started keeps its
  state. A condition on a track is left to the lanes. In the current stage, an
  entry the runner passed over in the newest pass (`Apiary.Stages.skips/1`) and that
  has no run in it is hidden: one passed over for another reason, such as after a first
  attempt that passed, and one its condition held back while that condition is still
  not met. In the stage a work item ended at, every entry the runner passed over in the
  newest pass is hidden.
- **One lane per process.** A work item that was in more than one process has a lane for
  each, numbered and named as on Workspace settings › Workflows: a process with a row of
  the work item (`Apiary.WorkItems.WorkItemProcess`), live or ended, and the process of
  its start run (`Apiary.Stages.start_runs/1`). The taken-in process comes first
  (`Apiary.Processes.take_in_process/1`) and frames the stages, then the file's processes
  in its order (`Apiary.Processes.processes/1`), then those the file no longer has, with
  the name and stages of the version their start run ran under. Each lane has its stages
  and their states; a running process's stage has "Now", and a process with no row is at
  its first stage. A run of another process (`Apiary.Stages.list_runs/1`),
  such as the one a comment's Run <stage> again queues, counts in that process's lane,
  at the first entry of its first stage that runs its workflow. Every run of a stage stays
  in its stage, also one of an entry with `when: {feedback: new}`.
- **The runs.** A click on a workflow that ran, in any take in, opens the list of its runs
  under it: "Run 10 · round 1" and the state, each a LiveView link to its session on the
  run page, which numbers the run's agent sessions in the order they started
  (`#prepare-machine-session`, `#prepare-machine-session-2`, …). A session that has not
  started links to the place the run page draws for it once the machine prepares it
  (`ApiaryWeb.PreparationComponents.session_places/1`), else to the run page, as does a
  run with no sessions. A run with no number yet has no entry. Earlier take ins show only
  here. A paused run, and a run that stopped on a fault in Qory, read Stopped in this list
  (`stopped`), also where their workflow's entry reads Paused. The run that continues a
  paused run reads Queued until it starts.
- **Updates.** The page reads the tab's view again on each change of the work item. The
  canvas has `data-follow` and draws each new `data-view`, which the page sends only
  when the view changed, also after a reconnect; the page pushes no `"stages:view"`.

## A work item taken in from a change request

A work item may have a change request in its ticket's place (`Apiary.WorkItems.ticket/4`,
`change_request`). Its page then shows the change request where another's shows its
ticket, in the integration's word (`SourceComponents.change_request/1`), and has no word
of a ticket:

- **Header:** the change request's ref, linked, as a ticket's key.
- **Details:** a row named with the word, such as **Pull request**: the state's icon, the
  ref as a link, the checks and behind-its-base slots, as in a line of Change requests
  (`ApiaryWeb.ChangeRequestComponents.change_request_ref/1`), with "On GitHub · Riley
  Example opened it 2 hours ago" under it. That line is there only where the integration
  reported both who opened it and when. Change requests does not list it again.
- **First tab:** named with the word. The icons and the ref, the collection in mono,
  "· Riley Example opened it 2 hours ago", Open on GitHub at the right, then the text as
  a ticket's description (`ApiaryWeb.WorkItemComponents.source_tab/1`). With no text
  there is nothing under the line.
- **Thread:** "You took this in from" with the icons and the ref.
- **Undo take in** says nothing of a label, and the notice after an uninstall is its first
  line alone.

On the Work items list its ref, with the icons, is where a ticket's key is, without its
link, and Search finds it by its ref. Activity has "Took in a pull request".

**Before its first stage.** While its start run (`Apiary.Stages.start_run/3`) runs, the
work item is in no stage (`ApiaryWeb.WorkItemLive.Workflow.start/2`). The header lists the
stages, none reached, there is no Explore tab, and the rail has the start run's card
(`ApiaryWeb.WorkItemLive.StageComponents.start_card/1`): the workflow's name, Queued or
Running, and the run's link, as any run reads. The card names the workflow by the `name`
its stack declares, else by its id (`Apiary.Stages.workflow_name/2`). Its status in the
header and on the Work items list is Queued or Running, then Waits for a person, never
Explore's words (`StageComponents.start_status/1`). On Executions every stage reads Not
started, and the start run is in its process's lane (`Apiary.Stages.start_runs/1`).
Once that run ended with no stage picked, the card lists why
(`Apiary.Stages.start_points/1`) and, for a member who may take an item in, **Start at**:
the stages after the first that have a workflow, the last one chosen
(`Apiary.Stages.start_at/3`). A Start at that starts nothing says why under it, with the
words of a send that wrote nothing (`WorkItemComponents.send_error/1`), or as the page's
error where the work item left that state meanwhile. Where the run picked the stage, that
stage's card on the rail reads "Started at Build: " and the run's line of why, and its card
on Executions "Started here: " and the same line. A member's pick has no such line. Each
stage before it reads Skipped on Executions, with no workflows.

Once another workspace has its collection, and the Change requests page of this one no
longer lists it, none of these shows its ref, its state, who opened it or its text: they
show what a ticket's do then.

## A work item's change requests in Details

Details on a work item's page lists the change requests that its runs opened and those
that it is linked to (`Apiary.ChangeRequests.Link`), in the row **Change requests**, after
its ticket (`ApiaryWeb.ChangeRequestComponents.change_requests/1`,
from `Apiary.ChangeRequests.for_details/1`). The row's heading is "Change requests" in
every kind of workspace. A test work item has no such row. A work item with no change
request has the row, with **Link a change request** alone, for a member who may act and
where a change request with an address is held of a collection that the workspace has
(`Apiary.ChangeRequests.Links.linkable?/1`); else it has none.

- **Only a change request with an address is listed.** One whose adapter reported no url
  has no line.
- **One group for each place**, the adapter's collection that the change requests were
  sent to. The group with the newest change request is first, and in a group the newest
  is first. Accepted and closed change requests stay in the list. A group starts with
  its heading in mono, faint: the path of the place, such as `example/shop`; for a place
  with no path, the collection's title; with neither, the group has no heading.
- **A line** is the state's icon, the link, the checks slot, then the behind-its-base
  slot. A slot is drawn only when it applies, and the line has no words for its state.
  - **The state:** accepted or closed; else has conflicts, while the adapter's
    `change.conflicted` is open; else handed over, when the entry that Qory Apiary last
    wrote to the change request said so; else open. A change request that no run opened is
    handed over while the adapter's `change.handed_over` is open, which is not shown for
    one that a run opened.
  - **The checks**, for an open change request: failing while `change.checks_failed` is
    open; else running while `change.checks_running` is open, an amber dot and no icon.
  - **Behind its base**, for an open change request, while `change.out_of_date` is open.
  - **The link** opens the change request in a new tab. Its text is the ref as the
    adapter reported it, such as "#31", shown as data. A change request with no ref
    shows the word that the work item's integration declares for one, with a capital
    first letter, such as "Pull request", and "Change request" where it declares none.
- **The icons** are the workspace domain's (`Apiary.Lingo.Domain.change_icon/2`): the
  Lucide git icons in a software factory, and Heroicons in every other kind of workspace.
  The colours are the same in both.
- **The hint** is the tooltip (`tooltip/1`), with one line for each icon shown, in the
  icons' order: the state, the checks, then behind its base. The hint opens
  on hover, and while the link has keyboard focus. The link is the line's one tab stop,
  beside the menu of a member's acts.
  The link has no `aria-label`. After its ref it
  has the same words for a screen reader only, joined with full stops, so the link is
  read as "#8: Open and handed over for review. Checks are running (opens in a new
  tab)". A change request whose url may not be a link is drawn as text with the same
  words, and is no tab stop.

  | Icon | Hint | In a software factory |
  |---|---|---|
  | Open | Open, not handed over for review yet | the same |
  | Handed over | Open and handed over for review | the same |
  | Has conflicts | Has conflicts with its base | Has conflicts with its base branch |
  | Checks running | Checks are running | the same |
  | Checks failing | Checks are failing | the same |
  | Behind its base | Behind its base | Behind its base branch |
  | Accepted | Accepted | Merged |
  | Closed | Closed without being accepted | Closed without merging |
- **A member's acts** (`work_item.link_change`), on a live work item. Anyone else sees the
  list alone.
  - **Link a change request**, under the list, opens an inline form in its place: the field
    **Change request address**, **Link** and **Cancel**. The field takes the focus. Link
    adds the change request to the list and closes the form. An address that the workspace's
    collections hold no change request with gets "Not in the linked repositories.", with
    the sources' words for their collections; one that the work item is linked to gets
    "Already linked."
  - **Remove link** is in the "…" menu at the end of a line, never on the line of a change
    request that a run of the work item opened. An inline confirmation takes the line's
    place: "Remove the link to #8?", with **Remove link** and **Cancel**. Once the link is
    removed the line is gone, its group too where it has no other line, and "Link to #8
    removed." stays under the list until the member leaves the page. The link stays removed
    until a member links the change request again by its address.
  - The focus goes back to the button or the menu that opened the form or the confirmation
    when it closes, and to **Link a change request** after a removal, and where the
    confirmation closes because its link is gone.
- **Updates.** The page reads the list again on each change of the work item, which an
  adapter's event is (`POST /v1/work-item-events`), so a line changes with no reload.

## The Change requests page

A workspace's **Change requests** (`/<org>/<workspace>/change-requests`,
`ApiaryWeb.ChangeRequestLive.Index`, from `Apiary.ChangeRequests.Page`) lists the open
change requests of the workspace's collections, those that runs opened and those that an
adapter reported. It is in the sidebar's Work group, after the Backlog, for each person
who may read the workspace's work items. Its name is "Change requests" in every kind of
workspace; its icon is the one that the workspace's domain has for a change request
handed over.

- **Only a change request with an address is listed**, as in Details.
- **The order** is the one opened last first, by the time its adapter reported, or else by
  the time Qory Apiary has for it.
- **A row** (`ApiaryWeb.ChangeRequestListComponents.change_request_row/1`) has three parts:
  - the line that Details has, with its icons, hint and link (A work item's change requests
    in Details), then the title, on at most two lines; under them the collection's path, or
    its title, and "opened 2 hours ago" for a run's change request. For another it is
    "Riley Example opened it 2 hours ago", where its adapter reported both the name and
    the time;
  - the work items of the workspace that it is linked to, each a link; "Not linked" where
    an adapter reported it and it has none; "Opened by its run" for a run's;
  - **Take in**, then the "…" menu. A run's change request has neither. Take in leads to
    the change request's Take in page. It is there for a member who may take an item in
    (`work_item.take_in`), with the `workflow_model` feature, where a stage after the first
    has a workflow. A change request that a work item holds as its source shows that work
    item and no Take in, until a member closes the work item or its take in is undone.
- **Link to a work item**, in the "…" menu, for a member who may (`work_item.link_change`),
  opens an inline form in the row, one at a time: the field **Work item**, which takes a
  work item's number, with or without #, **Link** and **Cancel**. The field takes the focus.
  An empty field gets "Enter a number.".
  A number of no live work item of the workspace gets "No open work item #9.", and one that
  the change request is linked to gets "Already linked." When the form closes, the focus
  goes back to the menu, or to the Filter button once the list has no such row.
- **The newest open comment** on a change request that an adapter reported shows under it,
  on at most six lines, while it is linked to no work item of the workspace.
- **One that a run cannot write to**, because its adapter reported no `write_path`, has the
  line "Qory can't change this pull request." under it, with the integration's word, and
  "Can't take in" in place of Take in.
- **Texts from other systems** (titles, comments, names, paths) are shown as text, and an
  unbroken word wraps.
- **The Filter menu** has the collections, Linked and State; State's values are the hints
  of the icons. Several collections or states show the change requests that have any of
  them. Each filter in force is a token with its ×, then Clear and the count. Each is in
  the address: `collection` (Qory Apiary's id of it), `linked` (`yes` or `no`), `state`
  (`open`, `handed_over`, `conflicts`, `checks_failing`, `checks_running` or `behind`),
  and `after` or `before` for a page. A value that the page does not know matches nothing.
- **Updates.** The page reads the list again once a change request or a work item of the
  workspace changes, at most once in 250 ms.
- **Empty.** With no change request under no filter the page says "No open change requests".
  Where the workspace has no collection, a person who may connect an integration has Connect
  a work source, to the workspace's set-up.
- **Narrow.** Below 1024 px the work items go under the change request.

## The Take in page of a change request

A change request that an adapter reported has a page to take it in
(`/<org>/<workspace>/change-requests/<cr_…>/take-in`, `ApiaryWeb.ChangeRequestLive.TakeIn`,
from `Apiary.ChangeRequests.Page.get_take_in/2`), with the `workflow_model` feature, for
a member who may take an item in (`work_item.take_in`). Take in on its row of Change
requests leads to it. The address of any change
request that the Change requests page does not list, and of one that a run opened, leads
to that page, as does every one where no stage after the first has a workflow. That of one
already taken in leads to its work item, or to that page where
another workspace took it in; one whose work item was closed by a member, or whose take in
was undone, has the form.

- **The change request** is in a box, as its row starts: the line that Details has, the
  title, the collection, and who opened it and when. Under them is its text, in the format
  that its adapter reported, or nothing where it has none. Both are shown in full.
- **The newest open comment** on it, linked or not, is under the heading "Comment on" with
  the integration's name.
- **Instructions (optional)** is the form's one text. The page focuses its `<h1>`, not
  this field, as the change request's text stands before it.
- **Where the work starts.** The workflow of the process that the take-in process names
  in `start_stage.picked_by` picks it: "Analyze feedback picks the start: Build or Verify."
  names the stages after the first that have a workflow. With no such process the member
  picks one of them under **Start at**, the last one chosen. A workflow is named by the
  `name` its stack declares for it, else by its id (`Apiary.Stages.workflow_name/2`).
- **The line above Cancel** reads "Take in starts a run on the Qory Pool."
- **One that a run cannot write to** has "Can't take in", "Qory can't change this pull
  request." and Back to change requests, in place of the comment and the form.
- **Take in** (`Apiary.WorkItems.take_in_change_request/3`) makes the work item, or brings
  back the one a member closed, and opens its page. It writes the change request's title
  and text as the work item's first `change-description`, takes the comment with it, and
  starts that process's run, or the stage picked. Where nothing can be taken in, the page says
  why under the form and takes nothing in: "This pull request is no longer open.",
  "Already taken in as work item #12." or, from another workspace, "Already taken in.";
  "You can't take this in." where the member may no longer take an item in; "The process
  has no stage to take this into." where no stage can start the work any more. One that a
  run can no longer write to gets the box of one that a run cannot write to. Where the
  `feedback: new` entry came meanwhile, Take in starts its run and the stage the member
  chose is not used. Where it went, or the chosen stage can no longer start the work, the
  form is drawn again. The Backlog's sentences for the other refusals name the change
  request with the integration's word, such as "pull request", else "change request".

## A work item's questions

A question's number is its place in the order the questions were asked
(`Apiary.WorkItems.ExploreView`), the same on every tab, and every frame lists its rows in
that order, so the numbers read 1, 2, 3 from the top. In the frame **Open questions**, the
decisions of the stage that waits sit among the open questions; each run of decisions keeps
its heading **Decisions**. The frame **Answered questions** on the Questions tab is one list
in the order asked, with no groups: each row shows the name of its stage as a short muted
label after the question, the stage of the run that asked it or reopened it last
("Explore" with no stage card).

## Comments on a stage's outputs

While a stage's questions wait, and at every gate, Explore's included, a person comments on
the outputs where they are, and one button sends everything
(`ApiaryWeb.WorkItemLive.Feedback`, `Apiary.WorkItems.Feedback`). It is the same on
Explore's tab, on each stage's tab and on the Questions tab. At a gate, only who may approve
it can comment and send comments; any member can answer the questions, change the decisions
and send those. A question that another process of the work item asked can be answered while
no run of the stage goes on: at every gate, also of a stage with no workflow, and while the
stage is escalated. The answer starts the next run of that process, which also reads the
comments sent with it where that process reads comments, and the stage waits as before. The
dialog of **Send** names each run that starts. Nobody can comment while a stage waits for a
person without a gate or a question: that card keeps its form.

- **Where a comment can be.** On a sentence of an output's text: the sentence under the
  pointer has a tinted ground, and a click or a tap on it opens the field. Where the output
  has the same sentence twice, the comment's place is the text around it, such as a cell's
  row. On a criterion, by the button in its row. On a whole output, by the button in its
  frame's header. In a mockup, on the element clicked while **Comment** is on. On the stage,
  in the column, and with the menu there on what a verification shows.
- **The menu in "Comment on Verify"** is over the field, in one frame with it, at a stage
  with a `verification` output. It says what the comment is on: the stage, "Film", a
  "Picture · AC-4" for each picture that proves a criterion, and what the process delivers,
  such as "Pull request", which is no link in the column. What does not exist has no entry,
  and with the stage alone there is no menu, unless a typed text is on an entry that is
  gone. A picture has a number where a criterion has several, "Picture 1 · AC-4", or where
  it proves several, "Picture 1 · AC-1, AC-2". With several targets, the target's name
  follows: "Film · acme/api". The menu is the same on every tab. The entry stays while the
  page updates, and is the stage again after **Add** and **Send**. The comment has the
  entry's name everywhere; a click on it shows the film, or the row of the picture's first
  criterion.
- **With the keyboard** each text has one stop, the button **Comment** in its right margin.
  The arrow keys, Home and End move it from sentence to sentence, and Enter opens the field
  (the `FeedbackFrame` hook).
- **The field** opens at its place, takes the focus and has **Cancel** and **Add**. Escape
  cancels. One is open at a time. The focus goes back to the button that opened it. The
  field, and a comment open in **Change**, stay with their text when the page connects again,
  as after a deploy (`feedback_recover`).
- **The numbers.** Each comment has a number, in the column and at its place, by the order
  they were written in. A place shows the numbers of the comments on the version it shows. A
  comment on an earlier version stays in the column, with that version.
- **Let the run change AC-4** is a tick in the field of a comment on a criterion, where the
  criteria are locked and the next run reads it. It is off at first. A ticked comment has an
  open lock in the column. Where the gate's stage does not show the criteria, their rows on
  the tab of the stage that wrote them take the comment, with the tick, for that gate, and
  the gate's card links that list: **Acceptance criteria**.
- **The column** is in the stage's card, at the right of the page
  (`Feedback.column/1`). What a person does is first, and nothing that grows is above it:
  "Comment on Shape", the field of a comment on the stage, one line, and **Approve** and
  **Send**. The line is a reason that **Approve** is off, else "Approve leaves 3 comments
  unread.", else "1 of 2 answered". Below the buttons are **Questions**, each a link to its
  question; **Decisions**, the ones the person changed; and **Comments**, the newest first,
  each with its place, **Change** and **Delete**. A text edited in **Change** stays open
  while another field opens. A click on a place shows it, on its stage's tab. The card has
  no scroll of its own.
- **Send** says what it sends: "Send 2 answers and 3 comments". It counts the text typed in
  "Comment on Shape", a new comment being written at a place, and the comments that a reply of
  a person opened again. A text typed in **Change** and not saved is sent as typed, with its
  tick; an empty field is ignored. It is off with nothing to send, and while a run goes on that
  reads no comments. Where one of these texts is refused, its field says why, and nothing is
  sent; any other refusal is above the buttons. At the gate of a stage that ran no agent,
  the text of "Comment on Review" goes to the next run as the note of the request for
  changes; a gate `none` has no Send there. "Approve leaves 3 comments unread." counts the
  unsent comments, and those sent from the gate that are still open. The line is not there
  while the gate waits for a run that reads the comments.
- **Approve while questions wait.** Where the stage's run ended `passed`, recommends an
  option without a `proposal` for every open question, and the stage could be approved with
  no question open (`Apiary.Stages.on_answers/1`), a member who may approve has **Approve**
  too, off beside **Send**. Once they pick the recommended option of every question and write
  nothing else, it takes the place of **Send**: one click, with the dialog of an approval,
  saves the answers, approves the stage and starts the next one, with no new round. With
  another option, a note, a comment or a changed decision, **Send** shows and **Approve** is
  off. Before the picks and after them, the tab has what it has at the
  gate (What a person reads before an approval, below). At Explore it approves the
  proposal: the card is the one at Confirm, and the tracks that the gate offers are above the
  field, and in a small window at the end of the page.
- **Unsent comments** are the person's alone. They stay after a reload, in every window of
  theirs. After the stage moves on they stay on its tab, under **Comments not sent**, with
  **Delete** only.
- **Under 1007px** the column is a bar at the foot of the window (`.q-fb-bar`, the hook
  `FootBar`), above a phone's keyboard and its safe area: the field, which grows with its
  text, the button "3 comments", which opens what is folded, the line, and the buttons. The
  page ends above the bar, and a control that gets the focus stands above it. The card's
  short lines are under the header, and **Details** is under the tab.

In the Thread one Send is one entry, with each comment, its place and the replies to it. The
text of "Comment on Review" at a stage that ran no agent is the note of the request for
changes there.

## Notes to a stage's next run

At a gate or while questions wait, a person's comments go to the stage's next run (above). A
note that goes to a stage's next run is written in
**Move back** at the gate or while a stage waits for inputs, and under the points of "Your decision on
Build" while a stage waits for a person. Under **Note**, each of these forms has the
group "Criteria this note changes" where the criteria are locked and the work item has
acceptance criteria. The criteria are locked at a stage after the last stage, in the order
of the process version, whose outputs list `acceptance-criteria`
(`Apiary.Stages.NoteCriteria.locked?/2`); with no such stage they are locked nowhere. In
the software factory that is Build and every stage after it: at Explore and Shape the
forms do not show the group. The stage is the one whose run reads the
note last: for Move back at the gate or while a stage waits for inputs, the stage picked in
its list, so the group shows again when the list changes, with the note and the ticks kept; for an
escalation's note, also with its Move back, the
escalated stage. That note stays open until the escalated stage is approved, or, for an
escalation a member accepted, until the take in ends, so runs of
the stage it moves back to and of each stage after it may read it first, and the escalated
stage is the last stage to read it. A request that sends ticks where the group is not
shown keeps none. The group is a `<fieldset>` with that `<legend>`, a hint, and one
checkbox per criterion with no `removed`, in their order, labelled "AC-3 · " and the
criterion's text (`ApiaryWeb.WorkItemLive.StageComponents.note_criteria/1`). The hint
reads "The next run changes only the criteria you tick or ask to change in your note."
where the act's run starts in a stage whose criteria are locked. Where it starts in an earlier stage whose criteria are not locked, that run can change every
criterion, and the limit holds from the first stage after it, in the process's order,
where the criteria are locked: the hint reads "From Build on, runs change only the
criteria you tick or ask to change in your note." A criterion opens by a tick, by an
answer, or by the member's note that asks for the change: a request for changes, a Move
back, an escalation's note or a comment with a run; never by a comment on the change
request. The hint names the first locked stage in the process's order, even where the work item's track passes over that
stage. The escalation has one note for all its acts, and its hint follows the stage that Move
back stands for: the return's stage, else the nearest earlier stage
(`ApiaryWeb.WorkItemLive.Workflow.move_back_target/2`). Each item of the Move back menu sends
its stage. The menu ends with the escalated stage, "Build, from its first step"; where the return of a return limit names
that stage, Move back stands for it. A Move back to it enters the stage again at its first
entry, round 1, where the criteria are locked when the boxes show, so the hint reads "The
next run changes only the criteria you tick or ask to change in your note." Earlier
stages keep their results, and nothing runs there. A Move back enters that stage as a person's move
and runs it, so the hint reads that stage's lock from the process, with no other read, and
a change of the note or of the ticks leaves it as it is. The hint holds for the other acts
too: Run Build again starts its run in the escalated stage, and Accept as it is starts
it there too, or, where the escalated stage's gate is `none` and passes it on, in a later
stage, and those stages are locked wherever the boxes show, so the stage the hint names,
or a later one, reads the ticks. The criteria are those of the newest version of
`acceptance-criteria` `main` that no cancelled run wrote, and there are none when that
version is a withdrawal. With no such criteria the group is not shown. The ticks go to the
next run with the note (`criteria` in the run API's `notes`), until a run of the stage, for an
accept of any stage, ends with a result, and never beyond the take in they were written in.

## A work item that a member has

While a member has the work item in a program on their computer
(`Apiary.WorkItems.WorkItem.with_member?/1`), the card of its stage says so in its first
line, whether a run is live, waits or none is: "With sam since 19:37", or "With you since
19:37" for that member, with the date before the time on any other day
(`ApiaryWeb.MemberComponents.with_line/1`). At its right is **Free work item**, for a person
who may take tickets in (`work_item.take_in`), or **Hand back** for the member. The rest of
the card stays as it is: others may still approve and answer. The member's run has no
Cancel Build and no Cancel run. A stop of it never pauses the stage
(`Apiary.Stages.StopCause`): the page offers what it offers after any other stop.

A run that then waits is the member's, so no line speaks of a machine: its state reads
"Queued · With sam", or "Queued · With you" for that member, and the stage's tab
keeps "Build is queued." with the line of a running one, and a dialog such as Approve's
does not say what starts.

The button opens a dialog, "Free work item #12?" or "Hand back work item #12?", with
**Cancel** and the button's words. Its text says only what is certain
(`Apiary.Dispatches.RunEnd.member_leaving/1`):

- "sam's run is cancelled.", or "Your run is cancelled.", where the member's run is live;
- "Build starts on the Qory Pool.", where a machine then starts the stage, one pool serves
  the workspace's runs, and that pool is ready and fits the run, with no model key that
  needs a person (`Apiary.Runs.Waiting.needs_person?/1`);
- nothing at a gate, while questions wait, and where the live run lacks only its end, as it
  then keeps its results.

An open dialog is read again with its page, and closes once the member has the work item no
more. A confirm acts only where the dialog still says what is true.

## What a person reads before an approval

At a gate, and while questions wait whose recommended options approve the stage, the tab of
the stage starts with what to read, at the full width of the page
(`ApiaryWeb.WorkItemLive.GateReading`). Each part is a frame, and one with nothing to say is
not there:

1. what runs changed since the reader last looked;
2. **Look at this before you accept the work**: the areas and the points of the
   verification, then a line for each kind of change a person asked for, "Changed on your
   request: AC-2, AC-3", each a link to the criterion's row;
3. **What Qory changed**;
4. **Findings left unfixed**, those of the stages before with those of the stage. Explore's
   gate has this part alone;
5. "Verify needs the walkthrough", the required outputs that are missing;
6. on a tab with a verification, a version of another stage that Approve records and no
   frame shows;
7. a line for each optional output that was not made, "Demo video · Optional, none".

Then come the outputs, each with its version, how its check went and its marks in the
caption. On another tab, the card links to the first part by its heading. A stage with no tab
has the parts above the tabs.

**A changed criterion** has its text and check once, in its row (`GateChanges.marked/1`):
the words that went are struck through in red, the new ones green, with "Removed:" and
"Added:" for a screen reader. Where less than half of the words stayed, the new text is
there, with the old one folded under **Earlier**. A word ends at white space; in a script
written without spaces, such as Han or Thai, each character is a word. Under the text is the
mark of the version that changed this criterion last: "Changed on your request" and its like
where that version links a person's note (`decision_id`), whether the note ticked the
criterion or not, else "Changed by Qory", with "New" or "Removed" and the reason. The
comparison is of the version that Approve records with the one a person approved last. The
rows come in this order: not met, yours to judge, changed, new, removed, the rest. Where no
frame of the tab has the criteria, the changed ones are a list in part 2, and those Qory
changed in part 3.

### What Qory changed

The part lists what runs changed since the last approval by a person at a gate with a
person, of any stage of the take in (`ApiaryWeb.WorkItemLive.GateChanges.note/1`). An
approval at a gate `none` does not count, also where a member's **Accept as it is** wrote
it. A run counts when its run of the queue was made after that approval, a withdrawn approval
included. With no such approval in the take in, every run of the take in counts. A run a
member cancelled counts for nothing (`Apiary.Stages.runs_since_approval/1`). So a later
stage's gate does not list again a change a member approved at an earlier gate.

A run records each change as a decided question whose `decision.changed` names the kind
of change, such as `criterion` or `already_met`: any kind a module names, lower-case
letters, digits and `_`. Each change has one line: what changed, the decision's `option`,
such as "AC-3 was already met.". Why it changed, the decision's `reason`, such as "The product
already does this.", is in the decision's row. Where the question's `about` is an item of the
acceptance criteria whose text or check differs between the version a person approved last
and the newest version, a link to the criterion's row follows. Qory Apiary reads no kind's
value: a kind it does not know shows as the others do. Each line links to the decision's row
in the Decisions frame on the tab of the stage whose run made it,
`#work-item-tab-decisions-decision-<n>`, or `#work-item-explore-decisions-decision-<n>` on
Explore's tab, `n` the question's number.
Every reader sees the same list. A criterion that is removed now has no line of a decision
that came before its removal; the decision of the run that removed it keeps its line
(`ApiaryWeb.WorkItemLive.Show.told/4`).

A record, of any kind, links the version of the output its `about` names that its run
pushed, as a person's note links a version (`Apiary.Explore.Questions.linked/1`).
Such a version is a change: later runs read it in place of the approved one, and Approve
at the next gate records it beside the gate's versions (`Apiary.Stages.gate_frames/3`). A
version a run made with no record or note linking it is not recorded, unless the process
delivers its type (`deliver` in the harness) and a process that starts besides at take in
made it: Approve records the newest version of each artifact of such a type that a run of
such processes made in the stage.

### What runs changed since the reader last looked

The first part is what runs changed since the reader last saw the gate asking, under
"Changed since you last looked". The reader sees it asking where the page shows these parts,
so the page on another tab leaves the list for later. A reader who never saw it asking gets
what changed since the last approval, under "Changed since Verify was last approved", or
"Changed since you last looked" if they gave that approval (`Apiary.Stages.changes_since/4`,
`Apiary.Stages.gate_mark/2`, `Apiary.Stages.mark_gate/2`,
`ApiaryWeb.WorkItemLive.GateChanges.since/3`). Each run, of any of the work item's
processes, that made a version that Approve records so has one sentence, and its "What
changed" links to that version's page. The sentence follows the fact that the processes of
the run answered, by their `start`: a conflict with the base, else a member's note, else
failed checks. A run of a process that starts besides at take in that ran no session, and
only merged the base, has one too. Else a run of a process has "Run 12 of Release.", with
the process's name. A run with none of these has no sentence, and with no sentence there is
no block. Under the sentences, the reader who approved the stage reads that the approval
stays on record, and every reader that Approve also covers the change. The line about
Approve is not there where change requests pass the gate.

## The gate card where change requests pass the gate

The last stage of a process, where it hands the change over (`hands_over: true`), passes a
person's gate by itself once the change requests that count there are all accepted
(`Apiary.Stages.AcceptedGate`). Those are the ones that a run of the current take in sent
a version to, and the one the work item was taken in from. Of each artifact and place,
only the newest counts. A linked one does not count.

- **The change requests** (`#work-item-stage-gate-change-requests`) are above the buttons,
  one line each: its link, and its state in the words of Details. Each place is once above
  its lines, as in Details, and the card leaves out "Pull request: example/shop", but not
  why a version was not sent. A state changes with no
  reload. "This stage has no outputs." is not there beside them.
- **Approve** is not there, and the server refuses one that an old page sends as
  `stage_changed`. No line of the card names Approve or who may approve. The comments and
  **Send** stay.
- **Approve stays** where no change request counts, and where no event can report any of
  the ones left as accepted: its integration is gone, is no longer connected or does not
  declare `change.accepted`, or its sending failed for good.

The pass holds to the checks of Approve: an open blocking finding, a missing required
output or a run that holds the draft keeps the stage waiting. It happens with the event, on
entry to the stage, or within a minute (`Apiary.Stages.AcceptedSweep`).

## The gate card while a run goes on

While a run of the work item waits for a machine or runs, **Approve** is off, and a line
above the buttons says which run the gate waits for (`Apiary.Stages.gate_hold/1`), with the
run's number a link to its page for a reader who may read runs of this
workspace. **Send** stays on where that run reads the comments, with the workflow that reads
them in the line: a process starts on `feedback` there, and the run can start it. Elsewhere
both are off. Where change requests pass the gate, there is no **Approve** and the line
does not name it: "You can send comments when Run 12 ends.", or "If you send comments
now, Analyze feedback reads them in Run 12." The line is there only for a reader
who may decide. The server refuses the acts too, and a move forward. Confirm, Move back
and Close work item do not wait. A run that waits for checks to pass on its base holds no
gate: **Approve**, a move forward, and
**Send** where no process reads the comments, end it.

With no run going on, **Send** at a gate starts a run of the process that starts on
`feedback`, where one does and its start holds. The work item stays at its gate, and the dialog reads "Runs Analyze feedback." Elsewhere it
starts the stage again, or returns the work item, as the stage says.

## A comment from outside in a work item's Thread

A comment that someone wrote on the integration about a change request of the work item
shows in its Thread, and counts in the number beside the Thread's tab
(`Apiary.Facts.Comments.thread/1`), with the workflow model on. The change request is one that a run of the work item
opened, or the one it was taken in from, open or ended. The comment reads "Riley Example
commented on GitHub", with the integration's tile before its name, its time, **Open on
GitHub**, and its text.

Under the comment, a reader who may decide at the stage gets **Run Build again**, with
the line "The next Build run reads this comment." It names the stage with a workflow entry
that has `{feedback: new}`, the work item's stage first, else the process that starts on
`feedback` (`Apiary.Stages.feedback_reader/1`). Where neither reads the comment, the line
says what the act does (`Apiary.Stages.comment_offer/1`): "Nothing runs for this comment
until a member clicks Run Build again." The comment that the work item was taken in with has
that line too, or,
where a process reads the act's note, "Nothing runs for this comment until a member clicks
Run Build again. Then Analyze feedback reads the comment." In **Run Build again**, Build
is the stage the work item is in. While the stage waits for answers, a question of a run
that read the comment waits for one (`Apiary.Stages.asked_comments/1`), or a run that
reads no note goes on, the button is off and the line says when the act is possible.
While the stage runs and no session of its run reads the comment, only the line "The next
Build run reads this comment." shows, with no button. On a work item that is closed or in
no stage, on a comment that is no longer open, and on one with no text, nothing shows. The
server refuses the act too.

While a run's session reads the comment with no member's act, every reader sees "Run 71
reads this comment.", with a link to the run, and there is no button
(`Apiary.Stages.reading_comments/1`). A comment that came after that session started waits
for the next run. Where the run ends and did not handle the comment, as it failed or a
member cancelled it, the line above shows again, with the button unless another run has
started.

Once a run read the comment with no member's act, every reader sees "Run 71 read this
comment.", with a link to the run, and there is no button. Once a member cancels that run,
or its push fails, what it read counts for nothing, and the comment has the line and the
button above again.

Once a member ran another round, every reader sees where the comment went
(`Apiary.Facts.Comments.went/2`): "You clicked Run Build again. Analyze feedback reads
this comment in Run 70.", with "after its current session" where a run went on at the act,
or "You clicked Run Build again for this comment." where the act started the stage again
or returned the work item. The comment keeps the run it went to. Each line names the stage of
the click, also after the work item moves on: the stage of that run, else the stage of the
act's audit entry `another_round` (`Apiary.Facts.Comments.went_stage/2`). The lines name
a workflow by the name its stack gives it, else by its id.

### A comment on a linked change request

A comment on a change request that no run opened and that is linked to the work item shows
in its Thread too, and counts. A change request linked to two work items shows its comments
on both. Its head names the change request: "Riley Example commented on example/payments
#8", with the change request's icons. Once a member removes the link, its comments leave the
Thread, but on the work item that a member started a run on them from.

Under the comment, a reader who may decide at the stage gets **Start a run on #8**, with no
line (`Apiary.Stages.named_round/4`). It asks first in the spend dialog, "Start a run on
#8?". Where Qory can't change the change request, "Qory can't change this pull request."
shows in its place. While the stage waits for answers, the line is "You can run another
round when the questions are answered."; with an escalation open, nothing shows. Nothing
shows either on a change request that another work item was taken in from, or that another
work item's run opened. The server refuses the click in each of these cases.

After the click, every reader sees "You started Run 72 1 minute ago.", with the run a link
where it is a run of the reader's workspace. While a run of the work item goes on, the
click starts none: the line is "You asked for a run just now. It starts when Run 71 ends.",
or, where a process waits for a person, "It starts once Deliver is answered."
Once the run ended wanting changes, a reader who may take in gets **Take in #8**, to the
change request's Take in page. On another work item the change request is linked to, a
click that waits reads "You asked for a run just now.", and there is no Take in.

## Move back from a gate

At a gate, a work item's More menu has **Move back…** over **Close work item…**, for a
reader who may decide at the stage (`gate.approve`), where the process has an earlier stage
(`ApiaryWeb.WorkItemLive.Workflow.gate_move?/1`). It opens, above the tabs, the block "Your
decision on Build" with the form that is there while a stage waits for inputs: **Move back
to**, a list of the earlier stages, nearest first, **Note**, **Move back** and **Cancel**. The
list has every earlier stage of the process, also one that the work item's track skips: a move
to it runs it. Where the move starts a run, the spend dialog opens first. Move back… closes
Close's question, and Close's question closes Move back's form.
The form closes too when the work item leaves the gate. The gate's card stays as it is.

The gate that the work item leaves gets no approval, and the approvals of the stage it moves to
and of every later stage no longer count. A track that such an approval recorded no longer
counts either: the next approval at the gate that offers tracks records one again. The change
requests of the work item stay open and linked.

## Start a process from a work item's More menu

A work item's More menu (`ApiaryWeb.WorkItemComponents.work_item_header/1`) has, between
**Copy link** and **Move back…** or **Close work item…**, one item per process of the
workspace's `qory.process/v2` file that a member may start, with a workflow, in the file's
order:
**Run resolve-conflicts**, named by the name its stack gives the workflow, else its id
(`Apiary.Stages.member_starts/1`). The items are
there with the workflow model on, for a reader who may decide at the stage
(`gate.approve`), on a work item in a stage that waits for no person: none while an
escalation or questions wait, and none on an ended work item. The server refuses the act
too (`Apiary.Stages.member_start/4`).

With no run of the work item going on, the click opens the spend dialog, "Run
resolve-conflicts?" with **Run resolve-conflicts**, and the confirm starts a run of that
entry alone; the work item stays where it is. While a run goes on, the click opens no
dialog and starts nothing: that run starts the entry after its current session, or a run
starts for it when it ends. While a start of an entry is open, its item is off and reads
"Queued" while its run waits for a machine, nothing while its session runs, else "Starts
next.". The start closes once a session of the entry that began after it ends, however
it ends: nothing runs it again. It closes too at the end of the run started for it,
where the work item's run fails or is cancelled, and where the work item ends. While a
member's cancel of a run winds down, the menu has no item.

## Words

Every visible or announced string goes through Gettext in engine words, one whole sentence
per msgid, and markup inside a sentence goes through `QoryUI.RichText`; the rules are
in [lingo.md](lingo.md). A page says organisation and workspace as plain words, and names
the product Qory Apiary. Where an instance admin set a name in Instance settings › General
(`Apiary.ProductName`), it replaces Qory Apiary in the browser title, the Qory Apiary
menu's button and names (which, where no name is set, show the edition's name,
`c:ApiaryWeb.Edition.product_name/0`, Qory Apiary in the core's), the log-in, sign-up,
set-up and welcome pages (`Layouts.auth`: the name beside the mark, the brand panel's name
and line, the headings, and the sentences there that say "this Qory Apiary", which then
name the instance), the button of the page `/docs` shows when the docs are not built, and
every email's from-name, subject and body. Those places then also say "Powered by Qory
Apiary": the sidebar's foot (The shell), under the form of every page with the brand panel
(`#powered-by`), and each email's last line.
Everything else keeps Qory Apiary: the docs, the console's other sentences that say "this
Qory Apiary", the sentences where Qory Apiary acts or is what a machine connects to, and
the Activity page's.

- Plain and exact: second person, present tense, sentence case. Full stops on sentences,
  none on buttons, labels or headings. No exclamation marks, no "oops", no "successfully".
- A button says what happens ("Send me a log-in link"); a toast says what happened
  ("build-01 is revoked."); a confirm states the consequence, then whether it can be
  undone. Deleting a workspace or an organisation asks for its slug, and deleting an
  account for its email, typed, and the
  button stays disabled until it matches; a control that cannot act, such as the only
  owner's Delete account, is disabled and the page says why beside it.
- The page says what the record says and infers nothing. A value the record lacks reads
  "n/a"; a key that never posted says so.
- A workflow shows by the name its harness gives it (`Apiary.Stages.workflow_name/2`),
  never in the mono font. A workflow the harness does not name, or whose name is not read
  yet, shows its id.

## Accessibility

- **Focus.** One global `:focus-visible` ring in `--q-ring`; a control never loses its
  focus style without a replacement. The tab order is the visual order, with no positive
  `tabindex`. A failed submit puts the caret in the first invalid field, or the first
  radio of an invalid radio group. A live navigation gives focus to the settings section's
  title (`#settings-section-title`, `tabindex="-1"`) where the page has one, else to the
  new page's `<h1>` (`tabindex="-1"`, as `<.header>` and `page_header/1` render it),
  unless the page put it somewhere itself, so a screen reader says where the reader
  landed. After any LiveView update that removed the element that had the focus (Cancel,
  Save, an inline confirmation, a × or Show all), the focus goes the same way, but only
  when it has fallen to `<body>`: a page that moves the focus itself (the `FocusOn` hook, a
  `phx-mounted` focus, `JS.focus`) keeps it. The focused title is described by the
  organisation's notices (`#shell-notices`, the edition's `:notices` slot) where there are
  any, so a screen reader reads them though they sit above it.
- **Keys.** A shortcut of a single key (/ for search, `[` for the fold, `a` and `?` on
  the policy pages, `f` on the terminal, the timeline's letters) works only outside a
  field, and only while Preferences' **Keyboard shortcuts** is on, as it is unless the
  reader turned it off (WCAG 2.1.4): a reading preference of the browser
  (`qory:shortcuts` in `localStorage`), written on `<html>` as `data-shortcuts="off"`
  before the first paint, which every hook asks, the application's through `singleKeys()`
  (`assets/js/hooks/shortcuts.js`). A shortcut with ⌘ or Ctrl, such as ⌘K, asks nothing.
  In an output's text the arrow keys move the button **Comment** from sentence to sentence
  while it has the focus: one stop for Tab, whatever the length of the text.
- **Names.** An icon-only button has an `aria-label`. A row action names its object
  ("Revoke build-01") while its visible text stays short. A field has a visible label, and
  its error is tied to it with `aria-invalid` and `aria-describedby`. Each `<nav>` of the
  sidebar has a name: its heading, Main for the first group, else its first
  entry's; the second column is named by its heading, the level (Workspace settings,
  Organisation settings, Your settings, Instance), not by the place beneath it, at every
  width, its heading a button below 1024 px. The current entry is marked
  by `aria-current`, `"page"` for the exact page and `"true"` for its parent (The shell).
  No control sits inside another: a timeline item's number inside its
  `<summary>` is text that carries its path, which `c` copies.
- **Live regions.** A page that changes while it is read has one polite announcer
  (`#run-announcer`, `#policy-announce`) for the few things worth saying. Ticking text, a
  filling timeline and the terminal are `aria-live="off"`. Toasts are `role="status"` or
  `role="alert"`; an info toast leaves after 5 s, and hovering or focusing it holds it. A
  copy is announced politely: a button by a live span inside it, a row's copy by the
  shell's one `#copy-announcer`, never a live region a row.
- **Motion.** Motion shows cause and effect for what floats; layout, rows and streamed
  inserts never animate. The only loops mean "still being written": the spinner, the
  skeleton and the alive ripple. Under `prefers-reduced-motion: reduce` the global block
  in `ui/priv/css/base.css` zeroes every duration, the loops stand still, and a hook that scrolls uses
  `behavior: "auto"`.

## Phones and touch

The breakpoint is 768 px (Tailwind's `md`). Below it the sidebar is the drawer, which
scrolls as one piece and holds the sidebar alone under a head that opens the
organisation and workspace menus where there are any (The shell), the gutter is 16 px,
controls are 40 px high and inputs take 16 px text so the browser does not zoom. The
second column is a column from 1024 px and, below it, at every width, one disclosure under
the top bar, `[ Workspace settings · Main ▾ ]`, whose links open in place. On a touch screen (`pointer: coarse`) a small control gets a 40 px hit area
whatever its drawn size. At 320 px wide, and at 200% zoom, the page never scrolls
sideways: tables, code, the filter bar and the terminal scroll inside their
containers.
