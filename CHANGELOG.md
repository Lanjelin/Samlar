# Changelog

## 1.3.1 - 2026-12-22

- The session timer keeps running while the window is hidden.
- Items from the bank, mail, vendor (incl. buy-back), trade or auction house no longer count as farmed.
- "Clear all items" in settings asks for confirmation, like the header button.
- Less work in the background: no redraws while the window is hidden, and item-info events from other addons (e.g. AH scans) no longer trigger redraws.
- `/samlar view|style|sort` accept any letter case.
- New `/samlar forget <character>` removes a deleted or renamed character from the alt counts. Without a name it lists the saved characters.

## 1.3.0 - 2026-12-13

- Tracked items, goals and the session (timer and farmed counts) are now per character. Presets, settings and window position stay shared. Your existing list moves to the first character that logs in after the update.
- Every character saves a snapshot of everything it carries (bags, and the bank after a bank visit).
- New option: count items on alts. Counts show as `25+12`, where 12 is what your other characters hold, and `25+12/50` with a goal; hover the count for a per-character breakdown. Goals count your alts too.
- The count column sizes itself to fit.

## 1.2.0 - 2026-12-13

- Header buttons only show while the mouse is over the window.
- All header icons redrawn in one consistent style; fixes the missing play/pause icon.
- New option: turn off the timer and per-hour stats (removes the timer, its buttons and the /hr numbers).
- New option: hide the title and column headings.
- Item tooltips only appear when hovering an item's icon or name.
- Removed the red "x" on item rows; right-click removes an item.
- Tighter left edge: removed the extra gutter beside the item icons.
- Fixed: a few settings and preset edge cases that could raise errors.

## 1.1.0 - 2026-12-13

- Set a goal by clicking an item's count (0 clears it); count and goal turn green when reached.
- The whole window accepts item drops: an overlay appears while you hold an item. The drop box only shows when nothing is tracked.
- Resize grip (shows on hover, hidden when locked); narrower number columns.
- Sort by have count.
- Presets and import/export open as a flyout next to settings; settings remember their position.
- Clear-all button in the header.
- Fixed: settings and presets needed two clicks to open the first time.

## 1.0.0 - 2026-12-12

Initial release.

- Track any items: drag them onto the window, shift-click into `/samlar add`, or auto-track what you loot.
- Per item: have, farmed this session, per hour; optional goals.
- Session timer with start/pause/reset (auto-starts on the first farmed item).
- Advanced view: AH value (Auctionator or TSM DBMarket) and vendor value of what you farmed, totals and per-hour totals.
- Three views: Simple, Advanced, Compact.
- Styles: Classic, Flat, Minimal; background opacity, window scale, drag-to-resize width, lock.
- Sorting: name, vendor value, AH value, farmed count, have count.
- Presets and text import/export of tracked lists.
- Auto-track looted items (trade goods or all items) with a minimum item value.
- Minimap button and a settings window.
