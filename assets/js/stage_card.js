// A stage's card on the Stages canvas, as elements of `h` (React's createElement in
// canvas.js), so that a test can draw it without React: its name, its description, its
// lanes with their workflows and loops, its gate line and its alert lines. All text is a
// text child or a title, never markup.
//
// On a work item's Executions tab the card also has the stage's place (`run`: "Now" beside
// the current stage's name, with the selected ring) and each workflow's state (`states`):
// a badge under its name, a ring on the current workflow, a dashed border on one not
// reached yet, and the round a loop shows beside its limit. A workflow that ran opens the
// list of its runs, each a link to its place on the run page. A workflow's state is read
// by its place in the stage's sequence (`key`, a loop's `keys`), so a workflow named twice
// has a state for each place. `outsideCard` is the box of the standalone workflows.
//
// Each lane is a track the gates before the stage offer, headed with its name, or the
// names of the tracks that share it. A stage before any such gate has one lane with no
// heading, drawn without the lane's box. The card is 360 px wide; with two or three
// lanes it is wider where the canvas has room, and the lanes then sit side by side
// (`.q-stage-card` and `.q-lanes` in app.css).

import {OUTSIDE_WIDTH} from "./hooks/stages_canvas.js"

const line = (h, text, key, className) =>
  h("p", {key, className, title: text}, text)

// The mark set for `name`, read with hasOwn: a name such as "constructor" is a key of every object.
const markOf = (marks, name) => (marks && Object.hasOwn(marks, name) ? marks[name] : undefined)

// A state as a badge, in the colours of the app's badges: a stage's place ("now",
// "later") or a workflow's state. A run that stopped reads in the look it had as paused.
const BADGE = {
  passed: "border-transparent bg-success-soft text-success-soft-content",
  running: "border-transparent bg-info-soft text-info-soft-content",
  queued: "",
  done: "",
  failed: "border-transparent bg-error-soft text-error-soft-content",
  paused: "border-transparent bg-primary-soft text-primary-soft-content",
  stopped: "border-transparent bg-primary-soft text-primary-soft-content",
  waits: "border-transparent bg-primary-soft text-primary-soft-content",
  not_reached: "text-muted",
  now: "border-transparent bg-info-soft text-info-soft-content",
  later: "text-muted",
}

const badge = (h, kind, text, key) =>
  h("span", {key, className: `badge badge-sm shrink-0 ${BADGE[kind] ?? ""}`.trim()}, text)

// A workflow's state under its name, as a badge, and `extra` after it, if any.
const stateLine = (h, state, extra) =>
  h(
    "p",
    {key: "s", className: "mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[13px]/5"},
    badge(h, state.state, state.word, "b"),
    extra ? h("span", {key: "x", className: "text-base-content"}, extra) : null,
  )

// The state set for the place `key`, read with hasOwn, as `markOf` reads a mark.
const stateOf = (states, key) => (states && Object.hasOwn(states, key) ? states[key] : undefined)

// The list of a workflow's runs: each its label ("Run 10 · round 1"), a link to its place
// on the run page where the reader may read the run, and its state. The link is a
// LiveView link (`data-phx-link`), so it opens the run page without reloading the app.
const runList = (h, runs) =>
  h(
    "ul",
    {key: "runs", className: "mt-1.5 grid gap-1 border-t border-base-300 pt-1.5 text-[13px]/5"},
    ...runs.map((run, i) =>
      h(
        "li",
        {key: `r${i}`, className: "flex flex-wrap items-center gap-x-2 gap-y-0.5"},
        run.path
          ? h(
              "a",
              {
                key: "a",
                href: run.path,
                className: "q-link",
                "data-phx-link": "redirect",
                "data-phx-link-state": "push",
              },
              run.label,
            )
          : h("span", {key: "a"}, run.label),
        badge(h, run.state, run.word, "b"),
      ),
    ),
  )

// A workflow's box, with `lines` inside: a box that opens the list of its runs where
// `state` has any (a native <details>, its summary the lines, so a click or Enter on it
// opens the list), else a plain box.
const box = (h, key, className, state, lines) =>
  state?.runs?.length
    ? h(
        "details",
        {key, className},
        h(
          "summary",
          {key: "s", className: "cursor-pointer list-none [&::-webkit-details-marker]:hidden"},
          ...lines,
        ),
        runList(h, state.runs),
      )
    : h("div", {key, className}, ...lines)

// A workflow box's border: a ring on the current workflow, dashed for one not reached yet.
const border = state =>
  state?.current
    ? "border-info ring-2 ring-info"
    : state?.state === "not_reached"
      ? "border-dashed border-base-300"
      : "border-base-300"

// A workflow as a box: its name (`name`, else its id), which wraps, in full in its title
// and label. Where the page has the harness's list, a check or a cross before it: a
// different shape, not only a different colour, with the mark's words in the title and the
// label. Under it, the line of its return to an earlier stage, if it has one, starting
// where the name does. Marks and states stay keyed by the workflow's id.
const workflow = (h, step, key, marks, states) => {
  const mark = markOf(marks, step.workflow)
  const state = stateOf(states, step.key ?? step.workflow)
  const shown = step.name ?? step.workflow
  const label = mark ? mark.label : shown
  const name = h(
    "p",
    {
      key: "w",
      className: "flex min-w-0 items-start gap-1 text-[15px]/[22px]",
      title: label,
      "aria-label": label,
      ...(mark ? {"data-mark": mark.listed ? "listed" : "missing"} : {}),
    },
    mark
      ? h(
          "span",
          {key: "m", "aria-hidden": "true", className: mark.listed ? "shrink-0 text-success" : "shrink-0 text-error"},
          mark.listed ? "✓" : "✗",
        )
      : null,
    h("span", {key: "n", className: "min-w-0 [overflow-wrap:anywhere]", "aria-hidden": "true"}, shown),
  )
  return box(h, key, `q-step rounded-[6px] border bg-base-100 px-2 py-1 ${border(state)}`, state, [
    name,
    ...(state ? [stateLine(h, state)] : []),
    step.returns
      ? line(h, step.returns, "r", ["break-words text-[13px]/5 text-muted", mark ? "pl-[18px]" : ""].join(" ").trim())
      : null,
  ])
}

// The arrow from one step to the next.
const arrow = (h, key) =>
  h(
    "svg",
    {key, className: "q-step-arrow", width: 12, height: 14, viewBox: "0 0 12 14", "aria-hidden": "true"},
    h("path", {d: "M6 0v12.5"}),
    h("path", {d: "M2 8.5 6 12.5 10 8.5"}),
  )

// Items with an arrow between each two.
const withArrows = (h, items) => items.flatMap((item, i) => (i === 0 ? [item] : [arrow(h, `a${i}`), item]))

// A loop: a dashed box labelled with its rounds, and on the Executions tab the round its
// workflows show ("Round 2 of 3"), its workflows in order, and an arrow from the last back
// to the first (`.q-loop-back`). The group's label has the round, as the hidden line shows
// it, so a screen reader reads it.
const loop = (h, step, key, marks, states) =>
  h(
    "div",
    {
      key,
      role: "group",
      "aria-label": step.round ? `${step.loop} · ${step.round}` : step.loop,
      className: "rounded-[8px] border border-dashed border-base-content/35 px-2 pb-2 pt-1",
    },
    h(
      "p",
      {key: "l", className: "flex items-center gap-1 text-[13px]/5 text-muted", "aria-hidden": "true"},
      h("span", {key: "i", className: "hero-arrow-path-micro size-3.5 shrink-0"}),
      step.loop,
      step.round
        ? h("span", {key: "rd", className: "ml-1 font-medium text-base-content"}, `· ${step.round}`)
        : null,
    ),
    h(
      "div",
      {key: "b", className: "q-loop-body relative mt-1 grid pr-4"},
      ...withArrows(
        h,
        step.workflows.map((name, j) =>
          workflow(
            h,
            {
              workflow: name,
              ...(step.names ? {name: step.names[j]} : {}),
              ...(step.keys ? {key: step.keys[j]} : {}),
              ...(step.returns?.[j] ? {returns: step.returns[j]} : {}),
            },
            `w${j}`,
            marks,
            states,
          ),
        ),
      ),
      h("span", {key: "back", className: "q-loop-back", "aria-hidden": "true"}),
    ),
  )

const steps = (h, sequence, marks, states) =>
  withArrows(
    h,
    sequence.map((step, i) =>
      "loop" in step ? loop(h, step, `s${i}`, marks, states) : workflow(h, step, `s${i}`, marks, states),
    ),
  )

// A lane: its tracks as its heading, then its steps, or "No workflow". The group's label
// names the tracks, so a screen reader skips the heading, as it skips a loop's label.
const lane = (h, item, key, words, marks, states) =>
  h(
    "div",
    {key, role: "group", "aria-label": item.tracks, className: "q-lane grid rounded-[8px] border border-base-300 bg-base-200 p-2"},
    h(
      "p",
      {
        key: "t",
        className: "mb-1.5 px-0.5 text-[13px]/5 font-semibold text-base-content [overflow-wrap:anywhere]",
        "aria-hidden": "true",
      },
      item.tracks,
    ),
    ...(item.sequence.length === 0
      ? [line(h, words.no_workflow, "none", "px-0.5 text-[15px]/[22px] text-muted")]
      : steps(h, item.sequence, marks, states)),
  )

// The lanes that have a heading, for the card's width: two or three widen the card.
export const laneCount = lanes => (lanes.length > 1 || lanes[0]?.tracks ? lanes.length : 0)

// The card's workflows: "No workflow" where no lane has one; the steps alone for a lane
// with no heading; else each lane.
const body = (h, lanes, words, marks, states) => {
  if (lanes.every(item => item.sequence.length === 0)) return line(h, words.no_workflow, "lanes", "text-muted")
  if (lanes.length === 1 && !lanes[0].tracks)
    return h("div", {key: "lanes", className: "grid"}, ...steps(h, lanes[0].sequence, marks, states))
  return h(
    "div",
    {key: "lanes", className: "q-lanes", "data-lanes": lanes.length},
    h(
      "div",
      {key: "g", className: "q-lanes-grid"},
      ...lanes.map((item, i) => lane(h, item, `l${i}`, words, marks, states)),
    ),
  )
}

// The card for `data` (layout's card data), selected or not, with `words` the canvas's
// words and `handle(type)` the element of a "target" or "source" handle.
export const stageCard = (h, {data, selected, words, handle}) =>
  h(
    "div",
    {
      className: [
        "q-stage-card grid gap-2 rounded-box border bg-base-100 px-[18px] py-4 text-left text-[16px]/6 shadow-sm",
        // The current stage on the Executions tab is marked as a selected card is.
        selected || data.run?.place === "now" ? "border-primary ring-2 ring-primary" : "border-base-300",
      ].join(" "),
      "data-lanes": laneCount(data.lanes),
      ...(data.run ? {"data-run": data.run.place} : {}),
    },
    handle("target"),
    // On the Executions tab, the stage's word beside its name, if it has one.
    data.run?.word
      ? h(
          "div",
          {key: "name", className: "flex min-w-0 items-center gap-2"},
          line(h, data.name, "n", "truncate text-[18px]/[26px] font-semibold text-base-content"),
          badge(h, data.run.place, data.run.word, "w"),
        )
      : line(h, data.name, "name", "truncate text-[18px]/[26px] font-semibold text-base-content"),
    // The line of the tracks that skip the stage, if any, under the name.
    ...(data.condition ? [line(h, data.condition, "condition", "text-[14px]/5 font-medium text-muted")] : []),
    // The line of a stage that hands the change over for review, if it does.
    ...(data.hands_over ? [line(h, data.hands_over, "hands_over", "text-[14px]/5 font-medium text-muted")] : []),
    // The description, if any: plain text with its line breaks, wrapped, at most three
    // lines; in full in its title.
    data.description
      ? line(h, data.description, "description", "line-clamp-3 whitespace-pre-line break-words text-[14px]/5 text-muted")
      : null,
    body(h, data.lanes, words, data.marks, data.states),
    // The gate line, and under it the tracks the gate offers, if any.
    data.offers
      ? h(
          "div",
          {key: "gate", className: "grid gap-0.5"},
          line(h, data.gate, "g", "text-muted"),
          line(h, data.offers, "o", "text-muted"),
        )
      : line(h, data.gate, "gate", "text-muted"),
    ...data.alerts.map((text, i) => line(h, text, `a${i}`, "text-error")),
    handle("source"),
  )

// The box of the standalone workflows, on a work item's Executions tab, under the last
// stage: its title, and each workflow that ran with its state and how many times it ran, a
// box as on a card.
export const outsideCard = (h, {data}) =>
  h(
    "div",
    {
      className: [
        "q-outside grid gap-2 rounded-box border border-base-300 bg-base-100",
        "px-[14px] py-3 text-left text-[16px]/6 shadow-sm",
      ].join(" "),
      style: {width: OUTSIDE_WIDTH},
    },
    line(h, data.title, "t", "text-[14px]/5 font-semibold text-muted"),
    ...data.workflows.map((item, i) =>
      box(h, `w${i}`, `q-step rounded-[6px] border bg-base-100 px-2 py-1 ${border(item)}`, item, [
        h("p", {key: "n", className: "text-[15px]/[22px] [overflow-wrap:anywhere]"}, item.name ?? item.workflow),
        stateLine(h, item, item.count),
      ]),
    ),
  )
