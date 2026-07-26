# Motomonsters — Pre-Release Roadmap

Last updated: 2026-07-26
Companion to `TODO.md` (the raw backlog) and `GAME_DESIGN_DOCUMENT.md` (the why). This doc answers a different question: **what order do I actually do things in, to get from "fun to play alone" to "friends are bug-hunting it"?**

---

## Read this part first

You're in better shape than a 23-item TODO list makes it feel. Skim it again with fresh eyes: a large chunk of it is already-working systems asking for a *second pass* (trampoline sizing, tunnel polish, more background themes), not missing pieces. Another chunk is stuff that's explicitly **post-launch or online-only** and shouldn't be touched yet (accounts, moderation, trophies, weather). The actual "must happen before a friend can play this" list is short.

The one thing on this whole list I'd call genuinely urgent and not just prioritized-low: **your project still isn't in version control.** Everything else here is a design/sequencing call; this one is closer to "you're one bad autosave or one confused merge away from losing work," and it costs you nothing to fix — a local `git init` in the project folder takes five minutes, needs no GitHub account, and just gives you undo-history for the whole project. I can set this up for you right now if you want (say the word and I'll do it via the device bridge) — I'd treat it as step zero before the UI overhaul or any big art pass touches a lot of files at once.

Second honest note: you said you don't know how to take this from "current stage" to "something to release." The honest answer is you don't need a grand plan — you need **one small, real playtest loop**: package a build, hand it to 3-4 people, watch what breaks, fix that, repeat. Everything below is in service of getting you to that loop fast, then letting *their* feedback — not this doc — decide what gets built next.

---

## The five things to actually do next, in order

1. **Version control.** `git init` + first commit, today, before anything else touches the project folder. Zero design risk, all upside.
2. **Package a build friends can actually open.** itch.io + HTML5/web export is the lowest-friction option for non-technical friends (no download/Gatekeeper/unzip, just a link) — worth doing even before every hazard/art item on the list is done. Native Win/Mac export as a backup for anyone the web build doesn't work for.
3. **Add a dead-simple "report a bug" button.** Screenshot + the track file + a text box, one click, saved somewhere you can retrieve it. You explicitly want to know *how* they broke it — without this, "it crashed" reports arrive with no way to reproduce them.
4. **Do NOT feature-freeze on "finish the whole hazard list" first.** Ship what you have now (see "what's already confirmed" below — it's a real, playable, fun build) rather than delaying for cannons/balloons/surface types. Let friend feedback tell you whether those are even the right next hazards.
5. **Send it to 3-5 people, including your niece and nephew**, and let their reactions set the next round of priorities instead of this document.

Everything past this point is reference material for *after* step 5, or things worth planning for so you don't get surprised later.

---

## What's already confirmed and playable (no action needed)

Recapping from the backlog review: core bike physics, the whole track editor (draw/smooth/autosmooth/undo), save/library system, laps with seamless stitching, ghost racing, drop-through platforms, mines, trampolines, the Garage (physics + visual customization), bunny hop (incl. the staged version), the wheelie mechanic, style boost, camera/zoom, background art, terrain look, start pad, crash explosion, and the jump-testing overlay are all built and you've been actively tuning them via `tune.gd` as you go. This is a real, complete arcade racer. The instinct that you're "not there yet" is about breadth of content and polish, not about having a broken foundation — the foundation is solid.

---

## Full backlog, triaged

Effort is about implementation complexity, not calendar time. Tier tells you *when*, not *if*.

**Tiers:** P0 = before/during the friends playtest · P1 = nice during that phase, not blocking · P2 = after friend feedback, before Steam · P3 = Steam-launch-adjacent (art/UI/audio) · P4 = post-launch / online-only · Mobile = don't touch until the mobile pass

| # | Item | Effort | Tier | Honest take |
|---|------|--------|------|-------------|
| 1 | Trampoline size + physics-margin fix | Medium | P2 | Real bug worth fixing (big-wheel Garage builds may barely trigger a 12px mat) but not urgent — nobody's hit it yet because nobody outside you has played with wild wheel sizes. Fix once friends start building weird bikes. |
| 2 | Mines: launch instead of teleport | Medium | P1 | Genuinely a simplification, not just more scope — reuses the trampoline impulse code and deletes a whole hide/relocate state machine. Cheap enough to squeeze in before shipping if you're enjoying it; otherwise fine to defer. |
| 3 | Tunnel path editing after placement | Hard | P2 | Needs a real data-model change (store original points, not just the baked result). Not needed for a first playtest — nobody's blocked by "can't re-edit a tunnel," they just delete and redraw. |
| 4 | Tunnel disconnect confirmation popup | Medium | P2 | Nice UX polish, purely editor-side. Safe to skip for v1 — the automatic severing already prevents anything actually broken from shipping. |
| 5 | Tunnel lighting/torch prop | Easy | P3 | Cosmetic, and cheap once any point-object prop system exists. Bundle with other visual polish, not urgent. |
| 6 | Wheelies: test and refine | — | Done | This was in the blanket-confirmed batch from your last session, but the *specific ask here* (an accessibility "physics vs. simplified assist" toggle if it turns out hard to learn) is still open — worth revisiting once outside players (not just you) try it, since you already know the mechanic and they won't. |
| 7 | Multiple ghost racers (top 3) | Medium-Hard | P2 | Works fine offline too (your own top-3 personal bests), not just an online feature. Real feature, not urgent — single ghost is enough for a bug-hunt playtest. |
| 8 | UI overhaul + wireframe | Hard | P3 | Correctly sequenced as its own phase, PC-first, right before Steam. Functional-but-plain UI is completely fine for a friends alpha — don't let this block step 5 above. |
| 9 | Custom bike/environment art | Hard | P3 | Big lift, gated on the hand-drawn art pipeline. Placeholder vector art is fine for playtesting; do this closer to Steam. |
| 10 | Ragdoll racer on crash | Small-Medium | P2 | Playtest the existing crash explosion first (it already separates rider from bike) — you may find it already reads fine and this becomes unnecessary. |
| 11 | Audio (SFX/music) | Hard (but low-risk) | P3 | The stub API means this is additive, not a rewrite, whenever you get to it. Silence is fine for a bug-hunt build; you'll want real audio before Steam — a silent game reads as unfinished to strangers in a way friends will forgive. |
| 12a | Hump/bump terrain tool | Medium | P1 | Already next in your own build queue, cheap, reuses existing "ink not points" patterns. Good candidate if you want one more content pass before shipping to friends. |
| 12b | Surface types (mud/ice/snow/grass) | Medium-Hard | P1/P2 | Physics half (12a companion) is the meatier part; paint-UI half is separate and can wait. Worth it, not urgent. |
| 12c | Cannons + balloons | Medium | P1 | Fully spec'd already from your brainstorm session — genuinely ready to build, and the kind of "wow" content that makes a friends playtest more fun. If you want one splashy feature before shipping, this is the one. |
| 12d | Switches, fans/turbines | Hard (needs design first) | P2 | Don't build a one-off fan — design the shared "kinetic surface" primitive first (springs/fans/boosters/treadmills) or you'll redo the work later. Not needed for v1. |
| 12e | Portals | — | Shelved | Correctly shelved — breaks the core forward-progress assumption used by respawn/laps. Cannons are your sanctioned version of this thrill. Leave it shelved. |
| 12f | Lava/fire pits, ice-melt interaction | Medium | P2/P3 | Fire pit alone is a clean standalone hazard; the ice-melt-tunnel combo is a stretch goal — build them separately, in that order. |
| 12g | Mario-Kart-style powerups | Needs design | P3 | Needs its own design pass since your game has no live opponents — powerups only affect your own run/ghost. Don't port Mario Kart's item list; think route/timing tools instead. Not urgent. |
| 12h | Spike pits, saw blades, speed boosts, drag-drop premade jumps | Easy-Medium | P1/P2 | All straightforward. Speed boosts especially cheap once surface types exist (just another grip value). Good backlog filler between bigger items. |
| 13 | Trophies and unlocks | Medium | P4 | Hold off entirely until you have career/progression content to attach it to. Cosmetics-only when it happens — don't gate anything performance-affecting (see design doc). |
| 14 | Tire types | Easy (as a follow-up) | P2 | Small add-on once surface types exist. Bundle them. |
| 15 | Weather | Medium | P3/P4 | Fun, reuses existing surface-grip/force systems, but purely a "more content" item — not needed for launch. |
| 16 | Day/night/evening lighting | Medium | P3 | Cosmetic layer on the existing sky system. Nice pre-Steam polish, not urgent. |
| 17 | Air particles (speed feel) | Easy | P1/P2 | Cheap, no gameplay risk, reuses existing dirt-kick particle pattern. Good "easy win" if you want quick juice before shipping. |
| 18 | Bike speed streaks | Easy | P1/P2 | Same category as 17 — cheap, low risk, can crib the trampoline mat's fade-decay technique. |
| 19 | More background themes (plains/city/mountains/tropical) | Medium (per theme) | P3 | Engine already supports this — each theme is just new art + tune knobs. Nice variety for Steam, not needed for a friends bug-hunt. |
| 20 | Procedural track vegetation/gags | Medium | P3 | New system, but rides the existing point-object pattern. Visual polish, defer. |
| 21 | Track color customization (expose to Edit Mode) | Easy | P2 | The knobs already exist in `tune.gd` — this is UI exposure, not new rendering. Cheap when you get to it. |
| 22 | Edit-mode simulation polish | — | Done | The onion-skin jump-testing overlay + its perf toggle were both in the blanket-confirmed batch. If the sequential "one at a time" reveal style is still wanted after using it more, that's a small follow-up, not a rebuild. |
| 23 | Online accounts, usernames, TOS | Hard | P4 | Correctly last. Don't touch until you actually have online track sharing ready to ship — see design doc for the full plan (managed auth, contextual signup, username moderation) when that day comes. |

### Concerns (from the "Thoughts & concerns" section)

| # | Concern | Tier | Honest take |
|---|---------|------|-------------|
| C1 | Freehand platform content moderation | P4 | Only matters once tracks can be uploaded publicly. Design's already settled (geometry cap + report/review + featured-list gating) — nothing to build now. |
| C2 | Track cloning / reupload | P4 | Same — matters at online-sharing time, not before. Remix-with-attribution system is designed, just not needed yet. |
| C3 | Progression / career mode | P4 (maybe P3 if you want it for Steam v1) | Good pattern (teach mechanics track-by-track), but it's genuinely optional for a first Steam release — plenty of shipped indie racers launch without a career mode and add it later. Don't let this block launch. |
| C4 | Version control | **P0 — do this now** | Covered above. The one item on this whole page I'd treat as non-negotiable before more work piles up. |

---

## Phases, start to finish

**Phase 0 — Get playtest-ready (now).** Version control, package an itch.io build, add the bug-report button. Optionally squeeze in cannons/balloons or the hump tool if you're having fun with them, but don't let them block shipping.

**Phase 1 — Friends & family PC playtest.** Send the itch.io link to 3-5 people plus your niece and nephew. Watch what breaks, what confuses people, what they build in the editor. This phase's job is to generate your *next* priority list — expect it to reorder a lot of what's above.

**Phase 2 — Fix what playtest surfaced + finish queued content.** Hump tool, surface types, remaining Tier-1 hazards (cannons/balloons/switches/fans), whatever bugs came back. This is where most of the "Medium/P1-P2" table rows above land.

**Phase 3 — UI overhaul + real art + audio, PC-first.** One shared visual system, then the hand-drawn art pipeline swap-in, then filling in the audio stub. This is the "make it look and sound like a real game" phase, right before Steam.

**Phase 4 — Steam prep.** Store page, capsule art, trailer, age-rating questionnaire, privacy policy, Steam Deck controller pass if you want Verified status. Only needed once Phase 3 content exists to show off.

**Phase 5 — Mobile pass.** Touch redesign for the mouse-Y throttle/pitch mechanic (your differentiator — preserve its spirit, don't flatten it), Android APK direct-to-tester distribution (easy, no dev account needed), iOS needs the $99/yr Apple Developer account regardless of testing scope. Runs in parallel with PC feedback once PC has shipped.

**Phase 6 — Online.** Accounts (managed auth, not hand-rolled), track upload/leaderboards, moderation, remixing, upvotes/top-20 browser. Only start this once there's an actual player base wanting to share tracks — building it earlier is pure risk with no one to validate it against.

---

## What to explicitly NOT worry about yet

Trophies/unlocks, weather, day/night lighting, online accounts, moderation, remixing, career mode, tunnel path editing, tunnel lighting, Mario-Kart-style powerups, and full ragdoll physics. All are real ideas worth keeping in `TODO.md`, none are blockers, and starting any of them now trades playtest momentum for content nobody's asked for yet.
