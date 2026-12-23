---
version: 1
slug: "sources-teamworktimer-popover-swift"
primary_target: "Sources/TeamworkTimer/Popover.swift"
related_targets: ["Sources/TeamworkTimer/MainWindow.swift","Sources/TeamworkTimer/Forms.swift"]
---

# Stint for Keito, the app

Scope: the menu bar pill, the popover and every screen in it, the main window and its sheets, in Operate mode. Same views, data and behaviour as Stint; only the look differs (`Look.quiet`), and Settings › General can put the classic look back.
Audience: someone who tracks client work all day, often on Jira tickets that share one task, and may run Stint for Teamwork beside it.
Action: see what is running, stop it, carry on with something else, see how full the day is.
Constraints: SwiftUI on macOS 26, system type, light and dark, keyboard and VoiceOver as before, no looping motion, no rolling digits, the popover resizes in one frame. No purple (Stint's) and nothing of Keito's own brand. Colour is never the only signal.
Pinned by the user (2026-12-23): not a colour per project (too many colours), not one deep teal flooding the top with a week strip and hour marks (too bold, too crowded), and not greys with a faint teal (too bare, though its simplicity stays). So: a simple layout, and one soft teal that is clearly there.
Assumptions: the maker chose the direction from those answers. The direction roll was not run.

## Direction contract

THESIS: One soft card that says what you are on and for how long, and a simple page under it. Refuses the dense grey list with an accent on every control, the flood of deep colour, and the bare grey page.

OWN-WORLD: The system's white or charcoal, wide margins, no lines. One light teal at a few strengths: the card under the clock, a filled round button, the week as seven short bars, a wash under buttons and the row pointed at. System type, the big time rounded and medium. All other text black or grey.

STORY: The pill in the menu bar is soft teal, so is the card that opens under it: the time, the work, its ticket, stop. Below, the day's time of its target, the week as bars to click, then one line per entry with its play button. Stop, and the card pales and the button turns to play, for the same work.

FIRST VIEWPORT: the card with 1:02, a filled round stop button, the work and "ABC-43 · Website"; "Today" with 3:47 of 7:30; seven bars Mon to Sun; the entries, one line each: what, where, how long, play; New Timer, then Pinned, Time Summary and "…".

FORM: Code-led, native controls and navigation kept. One authored motion: play and stop turn into each other as the tint comes and goes. seed: none (not run)

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
