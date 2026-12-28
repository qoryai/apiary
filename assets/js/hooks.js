// The console's LiveView hooks, the external ones, each under hooks/: app.js registers
// them beside the colocated hooks of its application, and an edition's bundle imports
// this collection to register the same ones beside its own. `autoDismiss` is the toasts'
// timer, which app.js also runs for a page a controller rendered.
import {CopyToClipboard} from "./hooks/copy_to_clipboard"
import {Menu} from "./hooks/menu"
import {Choice} from "./hooks/choice"
import {NavDrawer} from "./hooks/nav_drawer"
import {Switcher} from "./hooks/switcher"
import {Palette} from "./hooks/palette"
import {Toast, autoDismiss} from "./hooks/toast"
import {Ticker} from "./hooks/ticker"
import {RunList} from "./hooks/runs"
import {LiveEnd} from "./hooks/live_end"
import {TimelineKeys, TimelinePush} from "./hooks/timeline_keys"
import {Terminal} from "./hooks/terminal"
import {FocusOn} from "./hooks/focus_on"
import {PolicyPage, RuleComposer, ChangeRow} from "./hooks/policy"
import {RulePanel} from "./hooks/rule_panel"
import {HostSuggest} from "./hooks/host_suggest"
import {DaysChart, OverviewPage} from "./hooks/overview"
import {FamilyBoxes} from "./hooks/family_boxes"
import {SecretValues} from "./hooks/secret_values"
import {GenerateKey} from "./hooks/generate_key"
import {Mermaid} from "./hooks/mermaid"
import {SpendDialog} from "./hooks/spend_dialog"
import {VideoSpeed} from "./hooks/video_speed"
import {ArtifactPlayer} from "./hooks/artifact_player"
import {FeedbackFrame} from "./hooks/feedback_frame"
import {FootBar} from "./hooks/foot_bar"
import {MockupFullScreen} from "./hooks/mockup_full_screen"
import {MockupSpot} from "./hooks/mockup_spot"
import {QueueMedia} from "./hooks/queue_media"
import {RevealPicture, RevealRow} from "./hooks/reveal_row"
import {VerifyFilm} from "./hooks/verify_film"

export {autoDismiss}

export const hooks = {
  CopyToClipboard,
  Menu,
  Choice,
  NavDrawer,
  Switcher,
  Palette,
  Toast,
  Ticker,
  RunList,
  LiveEnd,
  TimelineKeys,
  TimelinePush,
  Terminal,
  FocusOn,
  RulePanel,
  HostSuggest,
  PolicyPage,
  RuleComposer,
  ChangeRow,
  DaysChart,
  OverviewPage,
  FamilyBoxes,
  SecretValues,
  GenerateKey,
  Mermaid,
  SpendDialog,
  VideoSpeed,
  ArtifactPlayer,
  FeedbackFrame,
  FootBar,
  MockupFullScreen,
  MockupSpot,
  QueueMedia,
  RevealPicture,
  RevealRow,
  VerifyFilm,
}
