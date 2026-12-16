// The Stages canvas's layout and order (assets/js/hooks/stages_canvas.js): the stages in a
// column, top to bottom, joined by arrows, a "+" in each gap and after the last card,
// loops as groups, text props only, the order a drag or the arrow keys leave, the
// viewport's bounds, and no "more" control. `node --test 'assets/js/test/*.test.mjs'` (no
// npm).

import {test} from "node:test"
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"

import * as canvas from "../hooks/stages_canvas.js"
import {laneCard, stageCard} from "../stage_card.js"

const {
  ADD_SIZE,
  CARD_WIDTH,
  GAP,
  MARGIN_BOTTOM,
  MARGIN_TOP,
  SIDE,
  ZOOM,
  column,
  descriptionLines,
  dropY,
  estimateHeight,
  fitViewport,
  isStage,
  keyMove,
  layout,
  orderByDrop,
  panExtent,
  paneHeight,
  revealY,
  sameOrder,
} = canvas

const view = {
  editable: true,
  selected: "st_b",
  first: "Add a stage before Explore",
  stages: [
    {
      id: "st_a",
      name: "Explore",
      label: "Explore. a loop of analyze-request, at most 3 rounds. Gate: a member approves",
      lanes: [{tracks: null, sequence: [{loop: "at most 3 rounds", workflows: ["analyze-request"]}]}],
      gate: "Gate: a member approves",
      add: "Add a stage after Explore",
      alerts: [],
    },
    {
      id: "st_b",
      name: "Build",
      lanes: [{tracks: null, sequence: [{workflow: "build"}]}],
      gate: "No gate",
      add: "Add a stage after Build",
      alerts: ["x"],
    },
    {
      id: "st_c",
      name: "<b>Release</b>",
      lanes: [{tracks: null, sequence: []}],
      gate: "",
      add: "Add a stage after <b>Release</b>",
      alerts: [],
    },
  ],
}

// Measured heights: Explore 160, Build 150, Release 120.
const heights = {st_a: 160, st_b: 150, st_c: 120}

const stages = (v, h = heights) => layout(v, h).nodes.filter(isStage)

test("stages lie in a column, top to bottom, at their measured heights", () => {
  const g = GAP.edit
  const middle = CARD_WIDTH / 2
  assert.deepEqual(
    stages(view).map(n => [n.id, n.position.x, n.position.y, n.selected]),
    [
      ["st_a", middle, g, false],
      ["st_b", middle, g + 160 + g, true],
      ["st_c", middle, g + 160 + g + 150 + g, false],
    ],
  )
  // Each card's top middle is its position, so a wider card stays centred on the column.
  assert.ok(stages(view).every(n => n.origin[0] === 0.5 && n.origin[1] === 0))
  // The column ends with a gap after the last card, for its "+".
  assert.equal(layout(view, heights).length, g + 160 + g + 150 + g + 120 + g)
})

test("a view-only column has no gap before the first card or after the last", () => {
  const v = {...view, editable: false}
  assert.deepEqual(
    stages(v).map(n => n.position.y),
    [0, 160 + GAP.view, 160 + GAP.view + 150 + GAP.view],
  )
  assert.equal(layout(v, heights).length, 160 + GAP.view + 150 + GAP.view + 120)
  assert.deepEqual(column([], false), {tops: [], length: 0})
})

test("a card React Flow has not measured has its estimated height", () => {
  const nodes = stages(view, {})
  assert.equal(nodes[1].position.y - nodes[0].position.y, estimateHeight(nodes[0].data) + GAP.edit)
  // A loop's card is taller than a card with one workflow, and an alert adds a line.
  assert.ok(estimateHeight(nodes[0].data) > estimateHeight({...nodes[1].data, alerts: []}))
  assert.ok(estimateHeight(nodes[1].data) > estimateHeight({...nodes[1].data, alerts: []}))
})

test("each stage is joined to the next, and only to the next, by a straight arrow", () => {
  assert.deepEqual(
    layout(view).edges.map(e => [e.source, e.target, e.type]),
    [
      ["st_a", "st_b", "straight"],
      ["st_b", "st_c", "straight"],
    ],
  )
})

test("cards are 360 px wide", () => {
  assert.equal(CARD_WIDTH, 360)
})

test("names reach the card as text, unchanged, with the full label for a screen reader", () => {
  const card = stages(view)[2]
  assert.equal(card.data.name, "<b>Release</b>")
  assert.equal(card.ariaLabel, "<b>Release</b>")
  assert.equal(stages(view)[0].ariaLabel, view.stages[0].label)
  assert.deepEqual(stages(view)[1].data.alerts, ["x"])
})

test("a description reaches the card as text, unchanged; a stage without one has an empty one", () => {
  const text = "Plan the <b>Checkout</b> change.\n**Not Markdown.**"
  const v = {...view, stages: [{...view.stages[0], description: text}, view.stages[1], {...view.stages[2], description: null}]}
  const [first, second, third] = stages(v)
  assert.equal(first.data.description, text)
  assert.equal(second.data.description, "")
  assert.equal(third.data.description, "")
})

test("a description adds to a card's estimated height, at most three lines", () => {
  const card = stages(view, {})[1].data
  const height = estimateHeight(card)
  assert.ok(estimateHeight({...card, description: "Short."}) > height)
  assert.ok(estimateHeight({...card, description: "a".repeat(200)}) > estimateHeight({...card, description: "Short."}))
  assert.equal(estimateHeight({...card, description: "a".repeat(500)}), estimateHeight({...card, description: "a".repeat(200)}))
})

test("a description's line breaks count as lines, up to three", () => {
  assert.equal(descriptionLines("Short."), 1)
  assert.equal(descriptionLines("Plan the change.\nA member checks it."), 2)
  assert.equal(descriptionLines("One.\n\nThree."), 3)
  assert.equal(descriptionLines("a\nb\nc\nd\ne"), 3)
  assert.equal(descriptionLines(`${"a".repeat(60)}\nb`), 3)
})

// The card as plain objects: `h` returns each element's type, props and children.
const h = (type, props, ...children) => ({type, props: props || {}, children})
const drawn = data => stageCard(h, {data, selected: false, words: {no_workflow: "No workflow"}, handle: () => null})
const byKey = (card, key) => card.children.find(child => child?.props?.key === key)

test("a card draws its description under the name, as text with its line breaks, cut to three lines", () => {
  const text = "Plan the <b>Checkout</b> change.\nA member checks it."
  const data = {...stages(view)[1].data, description: text}
  const card = drawn(data)
  const description = byKey(card, "description")

  assert.equal(card.children.indexOf(description), card.children.indexOf(byKey(card, "name")) + 1)
  assert.equal(description.type, "p")
  assert.deepEqual(description.children, [text])
  assert.equal(description.props.title, text)
  const classes = description.props.className.split(" ")
  for (const name of ["whitespace-pre-line", "line-clamp-3", "break-words"]) assert.ok(classes.includes(name), name)

  // A card without a description draws no line for it.
  assert.equal(byKey(drawn({...data, description: ""}), "description"), undefined)
})

test("a card draws a stage's condition and the tracks its gate offers as text, and none when it has none", () => {
  const plain = stages(view)[1].data
  assert.equal(byKey(drawn(plain), "condition"), undefined)
  assert.equal(drawn(plain).children.some(child => child?.props?.key === "o"), false)

  const tracked = {...plain, condition: "Skipped on <b>Fast track</b>", offers: "Offers: Standard, Fast track"}
  const card = drawn(tracked)
  const condition = byKey(card, "condition")
  assert.equal(card.children.indexOf(condition), card.children.indexOf(byKey(card, "name")) + 1)
  assert.deepEqual(condition.children, ["Skipped on <b>Fast track</b>"])

  const gate = byKey(card, "gate")
  assert.deepEqual(
    gate.children.map(child => child.children[0]),
    [tracked.gate, "Offers: Standard, Fast track"],
  )
})

test("a card draws the handover line after its condition, and none when the stage has none", () => {
  const plain = stages(view)[1].data
  assert.equal(byKey(drawn(plain), "hands_over"), undefined)

  const stage = {...view.stages[1], hands_over: "Hands the change over for <b>review</b>."}
  const marked = stages({...view, stages: [stage]})[0].data
  assert.equal(marked.hands_over, "Hands the change over for <b>review</b>.")
  assert.equal(stages({...view, stages: [{...view.stages[1], hands_over: 1}]})[0].data.hands_over, "1")
  const card = drawn({...marked, condition: "Skipped on Fast track"})
  const line = byKey(card, "hands_over")
  assert.equal(card.children.indexOf(line), card.children.indexOf(byKey(card, "condition")) + 1)
  assert.deepEqual(line.children, ["Hands the change over for <b>review</b>."])
  assert.ok(estimateHeight(marked) > estimateHeight(plain))
})

test("on the Executions tab, a card draws why the work started at its stage under its name", () => {
  const plain = stages(view)[1].data
  const run = {place: "before", word: "", line: "Started here: The change is <b>written</b>."}
  const marked = stages({...view, stages: [{...view.stages[1], run}]})[0].data
  assert.deepEqual(marked.run, run)
  const card = drawn(marked)
  const started = byKey(card, "started")
  assert.equal(card.children.indexOf(started), card.children.indexOf(byKey(card, "name")) + 1)
  assert.deepEqual(started.children, ["Started here: The change is <b>written</b>."])
  assert.equal(byKey(drawn(plain), "started"), undefined)
  assert.ok(estimateHeight(marked) > estimateHeight(plain))
})

// Build on two tracks: Standard runs a loop of two workflows, Fast track one workflow, and
// Urgent none.
const laned = {
  ...view.stages[1],
  lanes: [
    {tracks: "Standard", sequence: [{loop: "at most 2 rounds", workflows: ["make", "review"]}]},
    {tracks: "Fast track", sequence: [{workflow: "make"}]},
    {tracks: "Urgent", sequence: []},
  ],
}
const laneOf = (card, i) => byKey(byKey(byKey(card, "lanes"), "g"), `l${i}`)

test("the layout keeps each lane's tracks and steps as text, with no condition", () => {
  const data = stages({...view, stages: [laned]})[0].data
  assert.deepEqual(data.lanes, laned.lanes)
  const odd = {
    ...view,
    stages: [
      {
        ...laned,
        lanes: [
          {tracks: 1, sequence: [{workflow: "a", condition: "Runs on Fast track."}]},
          {sequence: [{loop: "x", workflows: ["b"], conditions: ["c"], condition: "d"}]},
        ],
      },
    ],
  }
  assert.deepEqual(stages(odd)[0].data.lanes, [
    {tracks: "1", sequence: [{workflow: "a"}]},
    {tracks: "", sequence: [{loop: "x", workflows: ["b"]}]},
  ])
  assert.deepEqual(stages({...view, stages: [{...laned, lanes: undefined}]})[0].data.lanes, [])
})

test("a card draws each lane in order, headed with its tracks, its steps joined by arrows", () => {
  const card = drawn(stages({...view, stages: [laned]})[0].data)
  assert.equal(card.props["data-lanes"], 3)
  const lanes = byKey(card, "lanes")
  assert.equal(lanes.props.className, "q-lanes")
  assert.equal(lanes.props["data-lanes"], 3)

  const [standard, fast, urgent] = [0, 1, 2].map(i => laneOf(card, i))
  assert.deepEqual([standard, fast, urgent].map(lane => byKey(lane, "t").children[0]), ["Standard", "Fast track", "Urgent"])
  assert.equal(standard.props.role, "group")
  assert.equal(standard.props["aria-label"], "Standard")
  // The group's label names the tracks; the heading is not read a second time.
  assert.equal(byKey(standard, "t").props["aria-hidden"], "true")

  // A loop: a dashed group labelled with its rounds, the loop icon, its workflows with an
  // arrow between them, and the arrow back.
  const loop = byKey(standard, "s0")
  assert.equal(loop.props["aria-label"], "at most 2 rounds")
  assert.match(loop.props.className, /border-dashed/)
  assert.equal(byKey(byKey(loop, "l"), "i").props.className.split(" ")[0], "hero-arrow-path-micro")
  const body = byKey(loop, "b")
  assert.deepEqual(
    body.children.map(child => child.props.key),
    ["w0", "a1", "w1", "back"],
  )
  assert.equal(byKey(body, "a1").type, "svg")
  assert.equal(byKey(body, "back").props.className, "q-loop-back")

  // A workflow is a box with its name, 15 px, wrapping.
  const step = byKey(fast, "s0")
  assert.match(step.props.className, /q-step/)
  const name = byKey(step, "w")
  assert.ok(name.props.className.split(" ").includes("text-[15px]/[22px]"))
  assert.ok(byKey(name, "n").props.className.split(" ").includes("[overflow-wrap:anywhere]"))
  assert.equal(name.props["aria-label"], "make")

  // A lane with no workflow says so inside it.
  assert.deepEqual(byKey(urgent, "none").children, ["No workflow"])
})

test("a card with one lane and no heading draws its steps alone; with no workflow at all, one line", () => {
  const plain = drawn(stages(view)[1].data)
  const steps = byKey(plain, "lanes")
  assert.equal(steps.props.className, "grid")
  assert.equal(byKey(steps, "s0").props.className.split(" ")[0], "q-step")
  assert.equal(plain.props["data-lanes"], 0)

  // One lane with a heading keeps its box and heading, and the card stays narrow.
  const one = drawn({...laned, lanes: [laned.lanes[1]]})
  assert.equal(one.props["data-lanes"], 1)
  assert.deepEqual(byKey(laneOf(one, 0), "t").children, ["Fast track"])

  // No workflow on any lane: one line, with no lane.
  for (const lanes of [[], [{tracks: "", sequence: []}], [{tracks: "Standard and Fast track", sequence: []}]]) {
    const none = byKey(drawn({...laned, lanes}), "lanes")
    assert.equal(none.type, "p")
    assert.deepEqual(none.children, ["No workflow"])
  }
})

test("a card's estimate grows with its lanes, its loops and its arrows", () => {
  const one = {...laned, lanes: [laned.lanes[1]]}
  const data = stages({...view, stages: [laned, one]})
  assert.ok(estimateHeight(data[0].data) > estimateHeight(data[1].data))
  const bare = {...data[1].data, lanes: [{tracks: "", sequence: [{workflow: "make"}]}]}
  // A lane's frame and heading add 44 px.
  assert.equal(estimateHeight(data[1].data) - estimateHeight(bare), 44)
  // A step after the first adds its arrow (18 px) and its box (32 px).
  const two = {...bare, lanes: [{tracks: "", sequence: [{workflow: "make"}, {workflow: "review"}]}]}
  assert.equal(estimateHeight(two) - estimateHeight(bare), 18 + 32)
})

test("each workflow's mark reaches the card as text, and a card with none has no marks", () => {
  const marked = {
    ...view,
    stages: [
      {
        ...view.stages[1],
        marks: {
          build: {listed: false, label: "build: not in the harness"},
          constructor: {listed: true, label: "<b>constructor</b>: a stage can run it"},
        },
      },
    ],
  }
  assert.deepEqual(stages(marked)[0].data.marks, {
    build: {listed: false, label: "build: not in the harness"},
    constructor: {listed: true, label: "<b>constructor</b>: a stage can run it"},
  })
  // Only `true` lists a workflow; anything else is a cross.
  const odd = {...view, stages: [{...view.stages[1], marks: {build: {listed: "yes", label: 1}}}]}
  assert.deepEqual(stages(odd)[0].data.marks, {build: {listed: false, label: "1"}})
  for (const stage of stages(view)) assert.deepEqual(stage.data.marks, {})
  const listed = {...view, stages: [{...view.stages[1], marks: ["build"]}]}
  assert.deepEqual(stages(listed)[0].data.marks, {})
})

test("a loop is a group of its workflows with its label inside one card; a workflow is a step", () => {
  const sequence = n => stages(view)[n].data.lanes[0].sequence
  assert.deepEqual(sequence(0), [{loop: "at most 3 rounds", workflows: ["analyze-request"]}])
  assert.deepEqual(sequence(1), [{workflow: "build"}])
  assert.deepEqual(sequence(2), [])
  assert.equal(stages(view).length, 3)
})

const oneLane = sequence => [{tracks: "", sequence}]

test("a workflow with a return reaches the card with its line, as text; one with none has no line", () => {
  const sequence = [{workflow: "build"}, {workflow: "verify", returns: "Returns to <b>Build</b>, at most 2 times"}]
  const v = {...view, stages: [{...view.stages[1], lanes: oneLane(sequence)}]}
  assert.deepEqual(stages(v)[0].data.lanes, oneLane(sequence))
  // An empty line is no line.
  const empty = {...view, stages: [{...view.stages[1], lanes: oneLane([{workflow: "build", returns: ""}])}]}
  assert.deepEqual(stages(empty)[0].data.lanes, oneLane([{workflow: "build"}]))
})

test("a loop's returns reach the card by place, as text; a list of another length or with no line is left out", () => {
  const line = "Returns to this stage, from the start, at most 2 times"
  const loop = {loop: "at most 3 rounds", workflows: ["plan", "review"]}
  const lanes = sequence => stages({...view, stages: [{...view.stages[1], lanes: oneLane(sequence)}]})[0].data.lanes
  assert.deepEqual(lanes([{...loop, returns: [null, line]}]), oneLane([{...loop, returns: [null, line]}]))
  assert.deepEqual(lanes([{...loop, returns: ["", {a: 1}]}]), oneLane([loop]))
  assert.deepEqual(lanes([{...loop, returns: [line]}]), oneLane([loop]))
  assert.deepEqual(lanes([{...loop, returns: line}]), oneLane([loop]))
})

test("a card draws a return under its workflow in a loop, and adds its height", () => {
  const line = "Returns to this stage, from the start, at most 2 times"
  const loop = {loop: "at most 3 rounds", workflows: ["plan", "review"]}
  const data = {...stages(view)[1].data, lanes: oneLane([{...loop, returns: [null, line]}])}
  const body = byKey(byKey(byKey(drawn(data), "lanes"), "s0"), "b")
  const returns = byKey(byKey(body, "w1"), "r")
  assert.equal(returns.type, "p")
  assert.deepEqual(returns.children, [line])
  assert.equal(byKey(byKey(body, "w0"), "r"), undefined)

  const plain = {...data, lanes: oneLane([loop])}
  assert.ok(estimateHeight(data) > estimateHeight(plain))
  const outside = {...data, lanes: oneLane([{workflow: "plan"}, {workflow: "review", returns: line}])}
  const none = {...data, lanes: oneLane([{workflow: "plan"}, {workflow: "review"}])}
  assert.equal(estimateHeight(data) - estimateHeight(plain), estimateHeight(outside) - estimateHeight(none))
})

test("a card draws a workflow's return under the workflow, 13 px and muted, and adds its height", () => {
  const line = "Returns to Build, at most 2 times"
  const data = {...stages(view)[1].data, lanes: oneLane([{workflow: "build"}, {workflow: "verify", returns: line}])}
  const card = drawn(data)
  const step = byKey(byKey(card, "lanes"), "s1")
  const returns = byKey(step, "r")

  assert.equal(returns.type, "p")
  assert.deepEqual(returns.children, [line])
  assert.equal(returns.props.title, line)
  const classes = returns.props.className.split(" ")
  for (const name of ["text-[13px]/5", "text-muted"]) assert.ok(classes.includes(name), name)
  assert.equal(step.children.indexOf(returns), step.children.indexOf(byKey(step, "w")) + 1)

  // Under a check or a cross the line starts where the name does; a workflow with none has no line.
  assert.ok(!classes.includes("pl-[18px]"))
  const marked = drawn({...data, marks: {verify: {listed: true, label: "verify: a stage can run it"}}})
  assert.ok(byKey(byKey(byKey(marked, "lanes"), "s1"), "r").props.className.split(" ").includes("pl-[18px]"))
  assert.equal(byKey(byKey(drawn({...data, lanes: oneLane([{workflow: "build"}])}), "lanes"), "s0").props.key, "s0")

  const without = {...data, lanes: oneLane([{workflow: "build"}, {workflow: "verify"}])}
  assert.ok(estimateHeight(data) > estimateHeight(without))
})

test("a + sits above the first card, in each gap and below the last, and adds a stage there", () => {
  const nodes = layout(view, heights).nodes
  const adds = nodes.filter(n => n.type === "add")
  assert.deepEqual(
    adds.map(n => [n.data.at, n.data.label]),
    [
      [0, "Add a stage before Explore"],
      [1, "Add a stage after Explore"],
      [2, "Add a stage after Build"],
      [3, "Add a stage after <b>Release</b>"],
    ],
  )
  assert.ok(adds.every(n => n.draggable === false && n.selectable === false))
  // A click reaches the button: React Flow gives such a node no pointer events of its own.
  assert.ok(adds.every(n => n.style.pointerEvents === "all"))
  // Centred on the cards, and in its gap: below the card before it, above the card after.
  const cards = stages(view)
  for (const n of adds) {
    assert.equal(n.position.x + ADD_SIZE / 2, CARD_WIDTH / 2)
    const above = cards[n.data.at - 1]
    const below = cards[n.data.at]
    if (above) assert.ok(n.position.y >= above.position.y + heights[above.id])
    if (below) assert.ok(n.position.y + ADD_SIZE <= below.position.y)
    else assert.ok(n.position.y + ADD_SIZE <= layout(view, heights).length)
  }
})

test("Tab reaches each + between the cards it sits between", () => {
  assert.deepEqual(
    layout(view).nodes.map(n => n.id),
    ["add:0", "st_a", "add:1", "st_b", "add:2", "st_c", "add:3"],
  )
})

test("a member's canvas has no card to drag and no +", () => {
  const nodes = layout({...view, editable: false}).nodes
  assert.ok(nodes.every(n => n.draggable === false))
  assert.ok(nodes.every(isStage))
})

test("no view draws nothing", () => {
  assert.deepEqual(layout(undefined), {nodes: [], edges: [], length: 0})
})

// Four cards, 100 units tall, 72 apart: they start at 72, 244, 416 and 588.
const tops = [72, 244, 416, 588]
const ids = ["st_a", "st_b", "st_c", "st_d"]
const middle = n => tops[n] + 50

test("a card dropped with the pointer on another card takes that card's place", () => {
  // Across two cards: from the first place to the third.
  assert.deepEqual(orderByDrop(ids, "st_a", middle(2), tops, 72), ["st_b", "st_c", "st_a", "st_d"])
  assert.deepEqual(orderByDrop(ids, "st_d", middle(0), tops, 72), ["st_d", "st_a", "st_b", "st_c"])
  assert.deepEqual(orderByDrop(ids, "st_b", middle(1), tops, 72), ids)
  // A slot reaches to the middle of the gap: just above the third card is still its slot.
  assert.deepEqual(orderByDrop(ids, "st_a", tops[2] - 30, tops, 72), ["st_b", "st_c", "st_a", "st_d"])
  assert.deepEqual(orderByDrop(ids, "st_a", tops[2] - 40, tops, 72), ["st_b", "st_a", "st_c", "st_d"])
  // Beyond either end: the first or the last place.
  assert.deepEqual(orderByDrop(ids, "st_b", -500, tops, 72), ["st_b", "st_a", "st_c", "st_d"])
  assert.deepEqual(orderByDrop(ids, "st_a", 5000, tops, 72), ["st_b", "st_c", "st_d", "st_a"])
  assert.equal(sameOrder(orderByDrop(ids, "st_a", middle(2), tops, 72), ids), false)
  assert.equal(sameOrder(["st_a"], ["st_a"]), true)
})

test("a drop with no point keeps the order", () => {
  assert.deepEqual(orderByDrop(ids, "st_c", NaN, tops, 72), ids)
  assert.deepEqual(orderByDrop(ids, "st_c", undefined, tops, 72), ids)
})

test("a drop reads the pointer's y from a mouse or a touch, else the card's middle", () => {
  const toFlow = ({x, y}) => ({x, y: y - 100})
  const node = {position: {x: 0, y: tops[2]}, measured: {height: 100}, data: {}}
  assert.equal(dropY({clientX: 10, clientY: 400}, node, toFlow), 300)
  // A touch drag: a TouchEvent has no clientY; the touch that ended has.
  const touch = {clientX: undefined, changedTouches: [{clientX: 10, clientY: 250}]}
  assert.equal(dropY(touch, node, toFlow), 150)
  // No point at all: the card's middle, so the card stays where it was dropped.
  assert.equal(dropY({changedTouches: []}, node, toFlow), middle(2))
  assert.equal(dropY({clientX: 10, clientY: 10}, node, () => ({y: NaN})), middle(2))
  assert.deepEqual(orderByDrop(ids, "st_c", middle(2), tops, 72), ids)
})

test("up and down move a card one place; left and right move nothing", () => {
  assert.equal(keyMove("ArrowUp"), "-1")
  assert.equal(keyMove("ArrowDown"), "1")
  assert.equal(keyMove("ArrowLeft"), null)
  assert.equal(keyMove("ArrowRight"), null)
  assert.equal(keyMove("Enter"), null)
})

test("the cards start at zoom 1, and a pinch or the buttons zoom from 0.75 to 1.5", () => {
  assert.deepEqual(ZOOM, {start: 1, min: 0.75, max: 1.5})
})

test("outside a filling box the canvas is as tall as the column at its zoom, with the margins", () => {
  // The top margin has the zoom, Focus and Full screen buttons (28 px, 12 px from the
  // top) above the column, so they cover none of it.
  assert.ok(MARGIN_TOP >= 12 + 28 + 8)
  assert.equal(paneHeight(500, 1), 500 + MARGIN_TOP + MARGIN_BOTTOM)
  assert.equal(paneHeight(500, 1.5), 750 + MARGIN_TOP + MARGIN_BOTTOM)
  assert.equal(paneHeight(500, 0.75), 375 + MARGIN_TOP + MARGIN_BOTTOM)
})

test("the card is centred, and a short column starts at the top margin", () => {
  const size = {width: 900, height: 800}
  assert.deepEqual(fitViewport({x: 0, y: -300, zoom: 1}, size, 500), {x: 270, y: MARGIN_TOP, zoom: 1})
  assert.deepEqual(fitViewport({x: 0, y: 0, zoom: 1.5}, size, 400), {x: 180, y: MARGIN_TOP, zoom: 1.5})
})

test("a long column scrolls between its top and its end, and no further", () => {
  const size = {width: 900, height: 800}
  const end = 800 - MARGIN_BOTTOM - 2000
  assert.equal(fitViewport({x: 270, y: -500, zoom: 1}, size, 2000).y, -500)
  assert.equal(fitViewport({x: 270, y: 200, zoom: 1}, size, 2000).y, MARGIN_TOP)
  assert.equal(fitViewport({x: 270, y: -5000, zoom: 1}, size, 2000).y, end)
})

test("a card wider than the canvas scrolls sideways within its edges", () => {
  const size = {width: 320, height: 800}
  assert.equal(fitViewport({x: 100, y: 0, zoom: 1}, size, 300).x, SIDE)
  assert.equal(fitViewport({x: -500, y: 0, zoom: 1}, size, 300).x, 320 - CARD_WIDTH - SIDE)
  assert.equal(fitViewport({x: -10, y: 0, zoom: 1}, size, 300).x, -10)
})

test("a wider card stays centred on the column, and scrolls sideways within its edges where it does not fit", () => {
  // A 610 px card in a 900 px canvas: the column's middle is the canvas's.
  const size = {width: 900, height: 800}
  assert.deepEqual(fitViewport({x: 0, y: 0, zoom: 1}, size, 500, 610), fitViewport({x: 0, y: 0, zoom: 1}, size, 500))
  // In a 500 px canvas its left edge, at x (360 - 610) / 2 = -125, stays within SIDE px of
  // each side.
  const narrow = {width: 500, height: 800}
  const left = x => x - 125
  assert.equal(left(fitViewport({x: 1000, y: 0, zoom: 1}, narrow, 300, 610).x), SIDE)
  assert.equal(left(fitViewport({x: -1000, y: 0, zoom: 1}, narrow, 300, 610).x), 500 - 610 - SIDE)
  // The pan bounds stop where the fit does.
  const [[from], [to]] = panExtent(narrow, 300, 1, 610)
  assert.equal(from, -125 - SIDE)
  assert.equal(to, -125 + 610 + SIDE)
})

test("the pan bounds stop a pan or the wheel where the fit does", () => {
  const size = {width: 900, height: 800}
  const zoom = 1
  const [[left, top], [right, bottom]] = panExtent(size, 2000, zoom)
  // The view's edges, in the canvas's units, at each end of the fit's range.
  const fitTop = fitViewport({x: 0, y: 1e6, zoom}, size, 2000)
  const fitEnd = fitViewport({x: 0, y: -1e6, zoom}, size, 2000)
  assert.equal(-fitTop.y / zoom, top)
  assert.equal((size.height - fitEnd.y) / zoom, bottom)
  assert.equal(-fitTop.x / zoom, left)
  assert.equal((size.width - fitTop.x) / zoom, right)
  // A short column: the bounds are the view itself, so nothing scrolls.
  const [[, shortTop], [, shortBottom]] = panExtent(size, 300, zoom)
  assert.equal((shortBottom - shortTop) * zoom, size.height)
})

test("a card that takes the focus is scrolled into view as little as it can", () => {
  const size = {width: 900, height: 600}
  const length = 2000
  // Below the view: its end comes to the bottom margin.
  assert.equal(revealY(1000, 1150, {x: 0, y: MARGIN_TOP, zoom: 1}, size, length), 600 - MARGIN_BOTTOM - 1150)
  // In view: no move.
  assert.equal(revealY(100, 250, {x: 0, y: MARGIN_TOP, zoom: 1}, size, length), MARGIN_TOP)
  // Above the view: its top comes to the top margin.
  assert.equal(revealY(300, 450, {x: 0, y: -800, zoom: 1}, size, length), MARGIN_TOP - 300)
})

test("each card has a ring on keyboard focus", () => {
  for (const node of stages(view)) assert.match(node.className, /focus-visible:!outline-primary/)
})

test("a canvas whose cards open nothing draws cards a click does not select", () => {
  assert.ok(stages(view).every(node => node.selectable === true))
  const preview = {...view, editable: false, selectable: false}
  assert.ok(stages(preview).every(node => node.selectable === false))
  // Tab stops on no card of the preview (React Flow gives a node that is not focusable no
  // tabindex), and on each card of the Workflows page; each card stays a labelled group.
  assert.ok(stages(preview).every(node => node.focusable === false))
  assert.ok(stages(view).every(node => node.focusable === true))
  assert.ok([...stages(view), ...stages(preview)].every(n => n.ariaRole === "group" && n.ariaLabel))
  // View only: no "+", and no card to drag.
  assert.equal(layout(preview).nodes.filter(node => node.type === "add").length, 0)
  assert.ok(layout(preview).nodes.every(node => node.draggable === false))
})

test("there is no \"more\" control and no edge fade: extra stages are reached by scrolling", () => {
  for (const name of ["outside", "panLeft", "panRight", "clampX", "lineWidth"]) {
    assert.equal(name in canvas, false, name)
  }
  const bundle = readFileSync(new URL("../canvas.js", import.meta.url), "utf8")
  assert.doesNotMatch(bundle, /moreButton|more\(|fade|words\.(left|right)/)
  const component = readFileSync(
    new URL("../../../lib/apiary_web/live/stages_live/canvas.ex", import.meta.url),
    "utf8",
  )
  assert.doesNotMatch(component, /more stage|%\{count\} more/)
})

test("the canvas draws a dotted ground, 20 px apart, 1 px dots", () => {
  const bundle = readFileSync(new URL("../canvas.js", import.meta.url), "utf8")
  assert.match(bundle, /h\(Background, \{variant: "dots", gap: 20, size: 1\}\)/)
})

// A work item's Executions tab: Build is the current stage, its loop in round 2.
const ran = {label: "Run 10 · round 1", path: "/o/w/runs/10#prepare-machine-session-3", state: "done", word: "Done"}
const executions = {
  editable: false,
  stages: [
    {
      id: "st_b",
      name: "Build",
      lanes: [
        {
          tracks: null,
          sequence: [
            {workflow: "plan-implementation", key: "1"},
            {
              loop: "at most 3 rounds",
              workflows: ["implement-plan", "review-implementation"],
              keys: ["3.0", "3.1"],
              round: "Round 2 of 3",
            },
          ],
        },
      ],
      gate: "No gate",
      alerts: [],
      run: {place: "now", word: "Now"},
      states: {
        1: {state: "passed", word: "Passed", current: false, runs: []},
        "3.0": {state: "running", word: "Running", current: true, runs: [ran]},
        "3.1": {state: "not_reached", word: "Not reached yet", current: false, runs: []},
      },
    },
    {
      id: "st_c",
      name: "Release",
      lanes: [{tracks: null, sequence: []}],
      gate: "",
      alerts: [],
      run: {place: "later", word: "Not reached yet"},
      states: {},
    },
  ],
}

const texts = node =>
  node == null || typeof node !== "object" ? (node == null ? [] : [String(node)]) : node.children.flatMap(texts)

const find = (node, test) => {
  if (node == null || typeof node !== "object") return null
  if (test(node)) return node
  for (const child of node.children) {
    const found = find(child, test)
    if (found) return found
  }
  return null
}

const findAll = (node, test) =>
  node == null || typeof node !== "object"
    ? []
    : [...(test(node) ? [node] : []), ...node.children.flatMap(child => findAll(child, test))]

test("on the Executions tab, a stage's place, its workflows' states and a loop's round reach the card as text", () => {
  const [build, release] = layout(executions).nodes.filter(isStage)
  assert.deepEqual(build.data.run, {place: "now", word: "Now"})
  assert.deepEqual(release.data.run, {place: "later", word: "Not reached yet"})
  assert.deepEqual(build.data.states["3.0"], {
    state: "running",
    word: "Running",
    current: true,
    runs: [ran],
  })
  assert.equal(build.data.lanes[0].sequence[1].round, "Round 2 of 3")
  // Each step keeps its place in the stage's sequence.
  assert.equal(build.data.lanes[0].sequence[0].key, "1")
  assert.deepEqual(build.data.lanes[0].sequence[1].keys, ["3.0", "3.1"])
  // A click on a workflow reaches the card.
  assert.deepEqual(build.style, {pointerEvents: "all"})
  // Elsewhere a card has no place, no states and no round.
  for (const stage of stages(view)) {
    assert.equal(stage.data.run, null)
    assert.equal(stage.data.states, null)
    assert.equal(stage.style, undefined)
  }
  assert.ok(!("round" in stages(view)[0].data.lanes[0].sequence[0]))
  assert.ok(!("key" in stages(view)[0].data.lanes[0].sequence[0]))
})

test("a card draws each workflow's state under its name, rings the current one and dashes one not reached yet", () => {
  const [build] = layout(executions).nodes.filter(isStage)
  const card = drawn(build.data)

  const box = name =>
    find(card, node => node.props?.className?.includes("q-step") && texts(node).includes(name))
  assert.ok(texts(box("plan-implementation")).includes("Passed"))
  assert.ok(box("implement-plan").props.className.includes("ring-info"))
  assert.ok(box("review-implementation").props.className.includes("border-dashed"))
  assert.ok(!box("plan-implementation").props.className.includes("border-dashed"))

  // The stage's word beside its name, and the current stage ringed.
  assert.deepEqual(texts(byKey(card, "name")), ["Build", "Now"])
  assert.ok(card.props.className.includes("ring-primary"))
  assert.equal(card.props["data-run"], "now")

  // The loop's round beside its limit; the line is hidden from a screen reader, so the
  // loop's label has the round.
  assert.ok(texts(card).includes("· Round 2 of 3"))
  const group = find(
    card,
    node => node.props?.role === "group" && node.props["aria-label"]?.startsWith("at most"),
  )
  assert.equal(group.props["aria-label"], "at most 3 rounds · Round 2 of 3")

  // A card elsewhere has no badge.
  assert.ok(!texts(drawn(stages(view)[1].data)).includes("Now"))
})

test("a workflow that ran opens the list of its runs, each a link to its place on the run page", () => {
  const [build] = layout(executions).nodes.filter(isStage)
  const card = drawn(build.data)

  const details = findAll(card, node => node.type === "details")
  assert.equal(details.length, 1)
  assert.ok(texts(details[0]).includes("implement-plan"))
  const link = find(details[0], node => node.type === "a")
  assert.equal(link.props.href, "/o/w/runs/10#prepare-machine-session-3")
  // A LiveView link: the run page opens without reloading the app.
  assert.equal(link.props["data-phx-link"], "redirect")
  assert.equal(link.props["data-phx-link-state"], "push")
  assert.deepEqual(link.children, ["Run 10 · round 1"])
  assert.ok(texts(details[0]).includes("Done"))

  // A run with no path is its label alone.
  const plan = {...build.data.states[1], runs: [{...ran, path: ""}]}
  const plain = drawn({...build.data, states: {...build.data.states, 1: plan}})
  const first = findAll(plain, node => node.type === "details").find(node => texts(node).includes("plan-implementation"))
  assert.equal(find(first, node => node.type === "a"), null)
  assert.ok(texts(first).includes("Run 10 · round 1"))
})

test("each workflow's state line adds to a card's estimated height", () => {
  const [build] = layout(executions).nodes.filter(isStage)
  assert.ok(estimateHeight(build.data) > estimateHeight({...build.data, states: null}))
})

test("a workflow named twice in a stage has a state for each place", () => {
  const twice = {
    ...executions.stages[0],
    lanes: [
      {
        tracks: null,
        sequence: [
          {workflow: "plan-implementation", key: "0"},
          {workflow: "plan-implementation", key: "2"},
        ],
      },
    ],
    states: {
      0: {state: "passed", word: "Passed", current: false, runs: []},
      2: {state: "running", word: "Running", current: true, runs: []},
    },
  }
  const [node] = layout({...executions, stages: [twice]}).nodes.filter(isStage)
  const steps = findAll(drawn(node.data), n => n.props?.className?.split(" ").includes("q-step"))
  assert.deepEqual(
    steps.map(step => texts(step)),
    [
      ["plan-implementation", "Passed"],
      ["plan-implementation", "Running"],
    ],
  )
  // Each state line adds to the height: two lines.
  assert.equal(estimateHeight(node.data) - estimateHeight({...node.data, states: null}), 2 * 24)
})

test("a paused workflow, a stopped one and one that waits for a person have their badges", () => {
  const states = {
    1: {state: "paused", word: "Paused", current: false, runs: []},
    "3.0": {state: "waits", word: "Waits for a person", current: false, runs: []},
  }
  const [build] = layout(executions).nodes.filter(isStage)
  const card = drawn({...build.data, states})
  const badgeOf = word => find(card, node => node.type === "span" && node.children.includes(word))
  assert.ok(badgeOf("Paused").props.className.includes("bg-primary-soft"))
  assert.ok(badgeOf("Waits for a person").props.className.includes("bg-primary-soft"))

  // A stopped run has the look of a paused one, as its entry and as a row of its runs.
  const stopped = {state: "stopped", word: "Stopped", current: false}
  const run = {label: "Run 9", path: "/runs/9", ...stopped}
  const again = drawn({...build.data, states: {1: {...stopped, runs: [run]}}})
  const badges = findAll(again, node => node.type === "span" && node.children.includes("Stopped"))
  assert.equal(badges.length, 2)
  for (const badge of badges) assert.ok(badge.props.className.includes("bg-primary-soft"))
})

test("a canvas with data-follow draws each new data-view once; one without ignores it", () => {
  const drawn = []
  const hook = (dataset, text) => ({
    el: {dataset},
    text,
    view: JSON.parse(text),
    canvas: {update: view => drawn.push(view)},
  })

  const followed = hook({follow: "", view: '{"stages":[1]}'}, '{"stages":[]}')
  canvas.follow(followed)
  assert.deepEqual(drawn, [{stages: [1]}])
  assert.deepEqual(followed.view, {stages: [1]})
  // The same data-view again, as after a patch that changed something else: nothing.
  canvas.follow(followed)
  assert.equal(drawn.length, 1)

  const settings = hook({view: '{"stages":[2]}'}, '{"stages":[]}')
  canvas.follow(settings)
  assert.equal(drawn.length, 1)
  assert.deepEqual(settings.view, {stages: []})
})

test("a workflow's name, and each of a loop's, reach the card, which shows the name in place of the id", () => {
  const named = {
    ...view,
    stages: [
      {
        ...view.stages[1],
        lanes: oneLane([
          {workflow: "plan-it", name: "Plan it"},
          {loop: "at most 2 rounds", workflows: ["make-it", "check-it"], names: ["Make it", "Check it"]},
        ]),
      },
    ],
  }
  const [stage] = stages(named)
  assert.deepEqual(stage.data.lanes[0].sequence, [
    {workflow: "plan-it", name: "Plan it"},
    {loop: "at most 2 rounds", workflows: ["make-it", "check-it"], names: ["Make it", "Check it"]},
  ])

  const card = drawn(stage.data)
  const shown = texts(card)
  for (const name of ["Plan it", "Make it", "Check it"]) assert.ok(shown.includes(name), name)
  for (const id of ["plan-it", "make-it", "check-it"]) assert.ok(!shown.includes(id), id)

  // A loop's names that do not match its workflows are dropped: the card shows the ids.
  const odd = {...named, stages: [{...named.stages[0], lanes: oneLane([{loop: "x", workflows: ["a"], names: []}])}]}
  assert.deepEqual(stages(odd)[0].data.lanes[0].sequence, [{loop: "x", workflows: ["a"]}])
})

// A `qory.process/v2` document's lanes, on Workspace settings › Workflows: the take-in
// process ranked second, framing the stages, and two lanes of one step.
const lanes = {
  ...view,
  process_mode: "edit",
  add_process: "Add process",
  processes: [
    {id: "pr_a", number: 1, name: "Resolve conflicts", starts: [{text: "When the pull request has merge conflicts", code: false}, {text: "From the … menu", code: false}], column: false, steps: ["resolve-conflicts"], selected: false},
    {id: "pr_b", number: 2, name: "Deliver", starts: [{text: "When taken in", code: false}], column: true, steps: [], selected: false},
    {id: "pr_c", number: 3, name: "<b>Fix</b>", starts: [{text: "case.replied", code: true}], column: false, steps: ["Fix failed checks"], selected: true},
  ],
}

const laneNodes = (v, h = heights) => layout(v, h).nodes.filter(canvas.isLane)

test("lanes lie top to bottom in rank order; the take-in process's lane frames the stage cards", () => {
  const {nodes, length} = layout(lanes, heights)
  const [first, deliver, fix] = ["pr_a", "pr_b", "pr_c"].map(id => nodes.find(node => node.id === `lane:${id}`))
  assert.equal(first.position.y, 0)
  const firstHeight = canvas.estimateLane(first.data)
  assert.equal(deliver.position.y, firstHeight + canvas.LANE_SPACE)
  // The cards and their + sit inside the take-in lane, under its head, in their own order.
  const column = layout(view, heights)
  const cards = nodes.filter(isStage)
  assert.deepEqual(cards.map(card => card.id), ["st_a", "st_b", "st_c"])
  const offset = cards[0].position.y - column.nodes.find(node => node.id === "st_a").position.y
  assert.ok(offset > deliver.position.y)
  assert.equal(deliver.style.height, offset - deliver.position.y + column.length + 20)
  assert.equal(deliver.zIndex, -1)
  assert.equal(fix.position.y, deliver.position.y + deliver.style.height + canvas.LANE_SPACE)
  // A measured lane moves the ones under it.
  const measured = layout(lanes, {...heights, "lane:pr_a": 300}).nodes.find(node => node.id === "lane:pr_b")
  assert.equal(measured.position.y, 300 + canvas.LANE_SPACE)
  // Add process under the last lane, and the column ends after it.
  const add = nodes.find(node => node.type === "addProcess")
  assert.equal(add.position.y, fix.position.y + canvas.estimateLane(fix.data) + canvas.LANE_SPACE)
  assert.equal(add.data.label, "Add process")
  assert.equal(length, add.position.y + 32)
  for (const lane of [first, deliver, fix]) {
    assert.equal(lane.style.width, CARD_WIDTH + 48)
    assert.equal(lane.draggable, true)
    assert.equal(lane.dragHandle, ".q-lane-grip")
    assert.equal(lane.selectable, false)
  }
})

test("on the Executions tab, each process the work item was in frames its own cards, in order", () => {
  const fix = {id: "st_f", name: "Fix", lanes: [{tracks: null, sequence: [{workflow: "fix-checks", key: "0"}]}], gate: "No gate", run: {place: "now", word: "Now"}, states: {"0": {state: "running", word: "Running", current: true, runs: []}}}
  const executions = {
    ...view,
    editable: false,
    process_mode: "read",
    processes: [
      {id: "pr_b", number: 1, name: "Deliver", starts: [], column: true, steps: [], selected: false},
      {id: "pr_c", number: 2, name: "Fix failed checks", starts: [], column: true, steps: [], selected: false, stages: [fix]},
    ],
  }
  const {nodes, length} = layout(executions, heights)
  const [deliver, fixLane] = ["lane:pr_b", "lane:pr_c"].map(id => nodes.find(node => node.id === id))
  // Deliver frames the view's stages; Fix failed checks, under it, its own.
  assert.deepEqual(nodes.filter(isStage).map(card => card.id), ["st_a", "st_b", "st_c", "st_f"])
  assert.equal(fixLane.position.y, deliver.position.y + deliver.style.height + canvas.LANE_SPACE)
  const card = nodes.find(node => node.id === "st_f")
  assert.ok(card.position.y > fixLane.position.y && card.position.y < fixLane.position.y + fixLane.style.height)
  assert.deepEqual(card.data.run, {place: "now", word: "Now"})
  assert.equal(card.data.states["0"].state, "running")
  assert.equal(fixLane.zIndex, -1)
  assert.equal(length, fixLane.position.y + fixLane.style.height)
  // No arrow joins the cards of two processes.
  assert.ok(!layout(executions, heights).edges.some(edge => edge.source === "st_c" && edge.target === "st_f"))
})

test("a view with no processes is the column, and a lane that is read only has no grip, no button and no Add process", () => {
  assert.equal(laneNodes(view).length, 0)
  assert.equal(laneNodes({...lanes, processes: []}).length, 0)
  const read = {...lanes, editable: false, process_mode: "read", add_process: undefined}
  const nodes = layout(read, heights).nodes
  assert.ok(!nodes.some(node => node.type === "addProcess" || node.type === "add"))
  for (const lane of laneNodes(read)) {
    assert.equal(lane.draggable, false)
    const drawn = laneCard(h, {data: lane.data, onSelect: () => assert.fail("no event")})
    assert.equal(findAll(drawn, node => node.type === "button").length, 0)
    assert.ok(!find(drawn, node => node.props?.className?.includes?.("q-lane-grip")))
  }
})

test("a process alone, as of a v1 file, has its lane with no grip, as there is no other to move past", () => {
  const [deliver] = lanes.processes.filter(item => item.column)
  const alone = laneNodes({...lanes, processes: [{...deliver, number: 1, name: null}]})
  assert.equal(alone.length, 1)
  assert.equal(alone[0].data.grip, false)
  assert.equal(alone[0].draggable, false)
  const drawn = laneCard(h, {data: alone[0].data})
  assert.ok(texts(drawn).includes("When taken in"))
})

test("the take-in process's lane takes its stage cards with it while it is dragged, and another lane none", () => {
  const base = layout(lanes, heights).nodes
  const frame = base.find(node => node.id === "lane:pr_b")
  const moved = canvas.withColumn(base, base, {...frame, position: {x: frame.position.x + 5, y: frame.position.y + 40}})
  for (const node of base.filter(node => !canvas.isLane(node) && node.type !== "addProcess")) {
    const now = moved.find(other => other.id === node.id)
    assert.deepEqual(now.position, {x: node.position.x + 5, y: node.position.y + 40}, node.id)
  }
  for (const node of base.filter(node => canvas.isLane(node) || node.type === "addProcess"))
    assert.deepEqual(moved.find(other => other.id === node.id).position, node.position, node.id)
  const other = base.find(node => node.id === "lane:pr_a")
  assert.equal(canvas.withColumn(base, base, {...other, position: {x: 0, y: 999}}), base)
})

test("a lane draws its number, name, starts and step as text, and sends its selection and its moves", () => {
  const [fix] = laneNodes(lanes).filter(lane => lane.id === "lane:pr_c")
  const sent = []
  const drawn = laneCard(h, {data: fix.data, onSelect: id => sent.push(["select", id]), onMove: (id, by) => sent.push(["move", id, by])})
  const all = texts(drawn)
  for (const words of ["3.", "<b>Fix</b>", "case.replied", "Fix failed checks"]) assert.ok(all.includes(words), words)
  // A kind no integration labels is in code font.
  assert.ok(find(drawn, node => node.children?.includes?.("case.replied")).props.className.includes("font-mono"))
  assert.ok(drawn.props.className.includes("ring-2"))
  assert.ok(find(drawn, node => node.props?.className?.includes?.("q-lane-grip")))
  const [button] = findAll(drawn, node => node.type === "button")
  assert.equal(button.props["aria-pressed"], "true")
  button.props.onClick()
  const key = k => ({key: k, preventDefault: () => {}, stopPropagation: () => {}})
  button.props.onKeyDown(key("ArrowUp"))
  button.props.onKeyDown(key("ArrowDown"))
  button.props.onKeyDown(key("ArrowLeft"))
  assert.deepEqual(sent, [["select", "pr_c"], ["move", "pr_c", "-1"], ["move", "pr_c", "1"]])
  // The take-in process's lane opens nothing: its cards do.
  const [deliver] = laneNodes(lanes).filter(lane => lane.id === "lane:pr_b")
  const frame = laneCard(h, {data: deliver.data, onSelect: () => assert.fail("no event")})
  assert.equal(findAll(frame, node => node.type === "button").length, 0)
  assert.ok(texts(frame).includes("When taken in"))
})
