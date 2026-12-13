# Samlar – Farm & Item Tracker

*Samlar* is Nynorsk for "collector". A small, movable window that shows how much of the items you
care about you have, how much you have farmed this session, and what that is worth per hour.
Track ore, herbs, leather, or anything else, including gold earned through any item.

Built for and tested on **WoW: Forever**.

## Features

- **Track anything.** Drag an item onto the drop slot, use `/samlar add <item link>`, or let
  auto-track pick up what you loot.
- **Per item:** have, farmed this session, per hour. Optional goals (`have/goal`).
- **Per character:** each character has its own tracked list, goals and session. Presets are shared.
- **Alts:** every character saves what it carries. Turn on *Count items on alts* to see `25+12`, with the 12 being your other characters' items; hover the count for who holds what.
- **Session timer** with start / pause / reset. Starts by itself on the first farmed item.
- **Advanced view:** AH value and vendor value of what you farmed, plus totals and per-hour totals.
- **Three views:** Simple, Advanced and a one-line Compact bar.
- **Looks:** Classic, Flat and Minimal (no border) styles, background opacity, window scale,
  drag-to-resize width (grip shows on hover), lock position and size.
- **Sorting:** none, name, vendor value, AH value, farmed count, have count.
- **Presets and sharing:** save tracked lists as presets, export and import them as text.
- **Auto-track:** trade goods only or all items, with a minimum item value.
- **Minimap button:** left-click shows/hides, right-click opens settings, drag to move.

## Prices

AH values come from **Auctionator** or **TradeSkillMaster** (DBMarket) if installed. Vendor values
use the item's sell price. Neither price addon is required.

## Commands

`/samlar` or `/sam`

| Command | What it does |
| --- | --- |
| `/samlar` | Show / hide the window |
| `/samlar config` | Settings |
| `/samlar presets` | Presets and import / export |
| `/samlar add <link or id>` | Track an item |
| `/samlar remove <link or id>` | Stop tracking an item |
| `/samlar goal <item> <n>` | Set a goal (0 clears) |
| `/samlar start` / `pause` / `reset` | Timer and session |
| `/samlar view simple\|advanced\|compact` | Switch view |
| `/samlar style classic\|flat\|minimal` | Switch style |
| `/samlar opacity <0-100>` | Background opacity |
| `/samlar scale <60-180>` | Window scale |
| `/samlar sort none\|name\|vendor\|ah\|farmed\|have` | Sort order |
| `/samlar auto` | Toggle auto-track of looted items |
| `/samlar minvalue <50s\|1g\|1g 50s\|0>` | Minimum item value for auto-track |
| `/samlar lock` | Lock / unlock position and size |
| `/samlar minimap` | Show / hide the minimap button |
| `/samlar bank` | Count bank items too |
| `/samlar clear` | Stop tracking all items |

## License

MIT, see `LICENSE`. Copyright (c) 2026 Lanjelin.
