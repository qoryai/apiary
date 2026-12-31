// The package's LiveView hooks. The application adds them to its hooks, under these names.
import {Choice} from "./hooks/choice.js"
import {CopyToClipboard} from "./hooks/copy_to_clipboard.js"
import {Menu} from "./hooks/menu.js"
import {NavDrawer} from "./hooks/nav_drawer.js"
import {Switcher} from "./hooks/switcher.js"
import {Toast} from "./hooks/toast.js"

export const hooks = {Choice, CopyToClipboard, Menu, NavDrawer, Switcher, Toast}
