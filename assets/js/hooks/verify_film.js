// The film of a verification and the list of the criteria under it
// (`ApiaryWeb.WorkItemLive.VerifyTab`). A button of the list with `data-at`, seconds from the
// start of the film, plays the film from there and brings it into view, and its row is then
// the marked one. `data-open-at` on the element does the same when the page opens a link to a
// criterion; the element has none for a film that comes later. A browser that does not let the film start leaves it at that moment. A film
// that starts pauses the page's other films. A mark is of the film it was set on: with
// another film, no row is marked.
//
// The line under the picture (`<figcaption>`) shows the caption of the moment, which the
// browser itself shows over the film only in full screen.
import {holdInView} from "./reveal_row.js"

export const VerifyFilm = {
  mounted() {
    this.at = null
    this.onClick = event => {
      const button = event.target.closest("[data-at]")
      if (!button) return
      this.mark(button.closest("li"))
      this.play(Number(button.dataset.at))
      this.video.closest("figure").scrollIntoView({block: "nearest", behavior: "auto"})
    }
    // The film's length is known: a moment asked for before now can be set.
    this.onLength = () => {
      if (this.at !== null) this.video.currentTime = this.at
    }
    this.onFullScreen = () => this.captions(document.fullscreenElement === this.video)
    this.onPlay = () => {
      for (const other of document.querySelectorAll("[phx-hook=VerifyFilm] video"))
        if (other !== this.video) other.pause()
    }
    // The full screen of a film on an iPhone, which has no `fullscreenchange`.
    this.onPhoneFull = () => this.captions(true)
    this.onPhoneLeave = () => this.captions(false)
    this.onStep = () => {
      const cues = [...(this.track?.activeCues ?? [])]
      const text = cues.map(cue => cue.getCueAsHTML().textContent).join(" ")
      const show = words => {
        if (this.step === text) this.line.textContent = words
      }
      this.step = text
      // An agent wrote the captions: the page takes the Markdown marks out of a text that
      // may have some.
      if (!/[*_`~[\\]/.test(text)) return show(text)
      this.pushEvent("film_line", {text}).then(reply => show(reply.text), () => show(text))
    }
    // The film's menu can turn the captions off, which would stop the line too.
    this.onMode = () => {
      if (this.track.mode === "disabled") this.track.mode = "hidden"
    }

    this.el.addEventListener("click", this.onClick)
    document.addEventListener("fullscreenchange", this.onFullScreen)
    this.follow()
    if (this.el.dataset.openAt) {
      // Browsers let a film start by itself only with its sound off.
      this.video.muted = true
      this.play(Number(this.el.dataset.openAt))
      this.stop = holdInView(() => this.video.closest("figure"))
    }
  },

  // A newer film is another element. A newer result can have no film.
  updated() {
    this.follow()
  },

  destroyed() {
    this.stop?.()
    this.el.removeEventListener("click", this.onClick)
    document.removeEventListener("fullscreenchange", this.onFullScreen)
  },

  follow() {
    const video = this.el.querySelector("video")
    if (video === this.video) return
    if (this.video) this.unmark()
    this.video = video
    this.at = null
    this.track = null
    if (!video) return
    video.addEventListener("play", this.onPlay)
    video.addEventListener("loadedmetadata", this.onLength)
    video.addEventListener("webkitbeginfullscreen", this.onPhoneFull)
    video.addEventListener("webkitendfullscreen", this.onPhoneLeave)

    this.line = this.el.querySelector("figcaption")
    this.track = this.line ? video.textTracks[0] : null
    if (!this.track) return
    this.captions(false)
    this.track.addEventListener("cuechange", this.onStep)
    video.querySelector("track").addEventListener("load", this.onStep)
    video.textTracks.addEventListener("change", this.onMode)
  },

  // Shows the captions over the film, or only reads them for the line.
  captions(over) {
    if (this.track) this.track.mode = over ? "showing" : "hidden"
  },

  play(at) {
    this.at = at
    if (this.video.readyState >= 1) this.video.currentTime = at
    Promise.resolve(this.video.play()).catch(() => {})
  },

  // `js()` keeps what it sets against a patch of the page.
  mark(row) {
    this.unmark()
    this.js().setAttribute(row, "aria-current", "true")
    this.js().addClass(row, "q-ruled")
  },

  unmark() {
    for (const marked of this.el.querySelectorAll("li[aria-current]")) {
      this.js().removeAttribute(marked, "aria-current")
      this.js().removeClass(marked, "q-ruled")
    }
  },
}
