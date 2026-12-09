// A stage's card on the Stages canvas, as elements of `h` (React's createElement in
// canvas.js), so that a test can draw it without React: its name, its description, its
// lanes with their workflows and loops, its gate line and its alert lines. All text is a
// text child or a title, never markup.
//
// Each lane is a track the gates before the stage offer, headed with its name, or the
// names of the tracks that share it. A stage before any such gate has one lane with no
// heading, drawn without the lane's box. The card is 360 px wide; with two or three
// lanes it is wider where the canvas has room, and the lanes then sit side by side
// (`.q-stage-card` and `.q-lanes` in app.css).

const line = (h, text, key, className) =>
  h("p", {key, className, title: text}, text)

// The mark set for `name`, read with hasOwn: a name such as "constructor" is a key of every object.
const markOf = (marks, name) => (marks && Object.hasOwn(marks, name) ? marks[name] : undefined)

// A workflow as a box: its name, which wraps, in full in its title and label. Where the
// page has the harness's list, a check or a cross before it: a different shape, not only a
// different colour, with the mark's words in the title and the label. Under it, the line
// of its return to an earlier stage, if it has one, starting where the name does.
const workflow = (h, step, key, marks) => {
  const mark = markOf(marks, step.workflow)
  const label = mark ? mark.label : step.workflow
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
    h("span", {key: "n", className: "min-w-0 font-mono [overflow-wrap:anywhere]", "aria-hidden": "true"}, step.workflow),
  )
  return h(
    "div",
    {key, className: "q-step rounded-[6px] border border-base-300 bg-base-100 px-2 py-1"},
    name,
    step.returns
      ? line(h, step.returns, "r", ["break-words text-[13px]/5 text-muted", mark ? "pl-[18px]" : ""].join(" ").trim())
      : null,
  )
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

// A loop: a dashed box labelled with its rounds, its workflows in order, and an arrow from
// the last back to the first (`.q-loop-back`).
const loop = (h, step, key, marks) =>
  h(
    "div",
    {
      key,
      role: "group",
      "aria-label": step.loop,
      className: "rounded-[8px] border border-dashed border-base-content/35 px-2 pb-2 pt-1",
    },
    h(
      "p",
      {key: "l", className: "flex items-center gap-1 text-[13px]/5 text-muted", "aria-hidden": "true"},
      h("span", {key: "i", className: "hero-arrow-path-micro size-3.5 shrink-0"}),
      step.loop,
    ),
    h(
      "div",
      {key: "b", className: "q-loop-body relative mt-1 grid pr-4"},
      ...withArrows(
        h,
        step.workflows.map((name, j) => workflow(h, {workflow: name}, `w${j}`, marks)),
      ),
      h("span", {key: "back", className: "q-loop-back", "aria-hidden": "true"}),
    ),
  )

const steps = (h, sequence, marks) =>
  withArrows(
    h,
    sequence.map((step, i) => ("loop" in step ? loop(h, step, `s${i}`, marks) : workflow(h, step, `s${i}`, marks))),
  )

// A lane: its tracks as its heading, then its steps, or "No workflow". The group's label
// names the tracks, so a screen reader skips the heading, as it skips a loop's label.
const lane = (h, item, key, words, marks) =>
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
      : steps(h, item.sequence, marks)),
  )

// The lanes that have a heading, for the card's width: two or three widen the card.
export const laneCount = lanes => (lanes.length > 1 || lanes[0]?.tracks ? lanes.length : 0)

// The card's workflows: "No workflow" where no lane has one; the steps alone for a lane
// with no heading; else each lane.
const body = (h, lanes, words, marks) => {
  if (lanes.every(item => item.sequence.length === 0)) return line(h, words.no_workflow, "lanes", "text-muted")
  if (lanes.length === 1 && !lanes[0].tracks)
    return h("div", {key: "lanes", className: "grid"}, ...steps(h, lanes[0].sequence, marks))
  return h(
    "div",
    {key: "lanes", className: "q-lanes", "data-lanes": lanes.length},
    h(
      "div",
      {key: "g", className: "q-lanes-grid"},
      ...lanes.map((item, i) => lane(h, item, `l${i}`, words, marks)),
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
        selected ? "border-primary ring-2 ring-primary" : "border-base-300",
      ].join(" "),
      "data-lanes": laneCount(data.lanes),
    },
    handle("target"),
    line(h, data.name, "name", "truncate text-[18px]/[26px] font-semibold text-base-content"),
    // The line of the tracks that skip the stage, if any, under the name.
    ...(data.condition ? [line(h, data.condition, "condition", "text-[14px]/5 font-medium text-muted")] : []),
    // The line of a stage that hands the change over for review, if it does.
    ...(data.hands_over ? [line(h, data.hands_over, "hands_over", "text-[14px]/5 font-medium text-muted")] : []),
    // The description, if any: plain text with its line breaks, wrapped, at most three
    // lines; in full in its title.
    data.description
      ? line(h, data.description, "description", "line-clamp-3 whitespace-pre-line break-words text-[14px]/5 text-muted")
      : null,
    body(h, data.lanes, words, data.marks),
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
