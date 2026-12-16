# Admin: menu shortcuts, and screens in the header search

## Intent
Staff get to any screen from the keyboard. Those who know the name type it in the search box; those who don't
open the menu with one key and see which letter goes where.

## Approaches
| Way | Trade-off |
|---|---|
| **Menu key (chosen):** `m` opens the menu, each item shows a letter | Nothing to memorize; two presses |
| `g` then a letter | Fast once learned, invisible until a help list is opened |
| `Alt` + `Shift` + letter | Awkward to press, can clash with the browser and screen readers |

## Menu shortcuts
- `m` opens the menu, on the same terms as `/` today: not in a field or the editor, not with a dialog open, not
  with Ctrl, Cmd or Alt, and only when signed in. `Esc` closes it, as now.
- While the menu is open (however it was opened), a letter opens that screen. Folded groups are unfolded when the
  menu was opened by key. Letters for items the person can't open do nothing.
- Each item shows its letter in a `<kbd>` at the end of the row, hidden from screen readers; the link carries
  `aria-keyshortcuts`. Letters are hidden on touch-only devices.

| Screen | Key | Screen | Key | Screen | Key |
|---|---|---|---|---|---|
| Dashboard | d | Series | s | QR Codes | q |
| Analytics | a | Emails | e | Surveys | u |
| Ordering | o | Pages | p | Import | i |
| Customers | c | News | w | Shop Settings | g |
| Chat | h | Events | v | Locations | l |
| Notifications | n | Media | m | Staff | r |
| Titles | t | FAQ | f | Backup | b |
| Help | ? | | | | |

- **Off switch:** Staff → My Account gets "Keyboard shortcuts" (On by default, remembered on the device). Off
  turns off `m`, `/` and the menu letters. Single-key shortcuts must be able to be turned off (WCAG 2.1.4).
- **QR scanner:** no timing guard is needed. A scanned link's first `/` comes before any `m` and already moves
  typing into the search box.

## Screens in search
- A **Go to** group comes first in the results, above Customers and Titles, with up to 6 rows.
- It matches screen names and tab names ("Place Order", "Out This Week", "Store Order"). A tab's row reads
  "Place Order · Ordering". Matching is by the start of any word, from two characters, like the rest of the search.
- Only what the person can open is listed: the screens come from the menu itself, so owner-only, Locations,
  Notifications and Chat follow the same rules. A tab that a shop doesn't have (Can't Order, Approvals) is listed
  only when the screen would show it; if that can't be known in advance, it is left out.
- Enter or a click opens the screen, then selects the tab. Unsaved changes are asked about as they are now.
- With nothing typed, the list stays closed.
- The placeholder is unchanged; the box's label adds "screens".

## Not included
Shortcuts for actions inside a screen, remapping keys, and a separate shortcut help page.

## Builder's choice
File layout, how the tab list is kept (one list, with a test that every tab in it exists), and styling within the
style guide's tokens.

## Also in the same change
Style guide entries for the key letters and the Go to group, the admin help article for search, and tests.
