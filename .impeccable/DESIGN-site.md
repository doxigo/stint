---
name: Stint (public site)
description: Two apps side by side on flat color. Teamwork's half is lavender, Keito's is mint, and everything between them is neutral.
colors:
  text: "#1d1c39"
  muted: "#595771"
  line: "#e4e2ee"
  teamwork-field: "#e8e3fc"
  teamwork-ink: "#5329cf"
  teamwork-fill: "#6438e0"
  keito-field: "#d3efe9"
  keito-ink: "#0f6b5f"
  keito-fill: "#0f766e"
  dark-bg: "#131220"
  dark-teamwork-field: "#272247"
  dark-keito-field: "#16332f"
typography:
  display: { fontFamily: "Work Sans, system-ui, sans-serif", fontSize: "clamp(2.6rem, 5.4vw, 4.25rem)", fontWeight: 650, lineHeight: 1.02, letterSpacing: "-0.038em" }
  headline: { fontFamily: "Work Sans, system-ui, sans-serif", fontSize: "clamp(1.9rem, 3.5vw, 2.85rem)", fontWeight: 650, letterSpacing: "-0.032em" }
  body: { fontFamily: "Work Sans, system-ui, sans-serif", fontSize: "1.0625rem", lineHeight: 1.6 }
rounded: { field: "24px", box: "18px", button: "99px" }
---

# Design System: Stint (public site)

The static site in `docs/`, all four pages on `docs/assets/site.css`, whose variables are the source of truth. The native apps' design is in the root `DESIGN.md`.

- **The pair.** Teamwork left, Keito right (first and second on a phone), always the same size. Anything about one app sits on that app's field: `.tw` and `.kt` set `--field`, `--ink`, `--sub` and `--fill`, and every component reads those, so a new one works for both.
- **Flat.** No background gradients, glows or glass. Shadows only under real windows and popovers.
- **Neutral between.** Page, text, header and the shared buttons are ink on white, or the reverse in the dark. Purple and teal appear only for their app; pink only as the dot in Teamwork's popover.
- **Real UI, not illustrations.** The front page's two popovers work, with sample data (`docs/assets/demo.js`); the windows are off-screen renders of the apps.
- **Reading pages.** Shared text first, then an `.only` box per app for what differs. The help can show one app alone (`.pick`, CSS only). Keep section ids: people link to them.
- **Motion.** The two popovers drop open once; otherwise only state changes. All of it off under reduced motion.
