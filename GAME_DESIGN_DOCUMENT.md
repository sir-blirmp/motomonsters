# Motomonsters — Game Design Document

Last updated: 2026-07-26

## What this document is

This is the standing design reference for Motomonsters, separate from `TODO.md` (the task backlog). Where the backlog tracks *what to build next*, this document tracks *why the game is the way it is* — the vision, the design principles that keep new ideas consistent with each other, and the fuller reasoning behind policy decisions (moderation, remixing, progression, online accounts) that the backlog only summarizes. When in doubt about whether a new feature idea fits the game, this is the document to check it against.

## Vision

Motomonsters is a 2D side-scrolling dirt bike racing game, in the spirit of the Mac Classic-era shareware game *Dirt Bike*, built around a simple promise: players draw their own tracks by hand and race against ghost recordings of the best times, never against other players live. The freehand track editor is the game's actual differentiator — not a side feature bolted onto a racing game, but the thing the whole game is built to support. A fully customizable bike (physics and looks) drives the competitive and creative spirit at once: players race for better times, and they also just build wacky, silly, physically-absurd contraptions because it's fun to do.

Online play is asynchronous by design: no live racing, ever. Players upload tracks, race for position on a leaderboard, and compete against the top ghost recordings on any given track. This keeps the core technical and design surface much simpler than a live-multiplayer game — no netcode, no rubber-banding, no "someone else affected my race" fairness problems — while still giving players something to chase.

## Design pillars

These are the standing filters new features get checked against, established during the 2026-07-17 feature brainstorm and worth keeping visible:

**The "always fun" filter.** Does a new hazard or mechanic create a decision — a risk/reward choice, a line pick — rather than a binary avoid-or-die? Is failure telegraphed and fair? Can it be placed optionally per-instance in the editor (serving both realistic-motocross builders and Wacky-Races joke-track builders without splitting the game into two modes)? Does it reuse an existing system (platforms, hop, force/velocity primitives) rather than inventing a new one from scratch? A feature that fails this test needs a second look before it's built, regardless of how fun it sounds in isolation.

**Freedom first, structure second.** The game's original pitch was complete creative freedom from the start. Progression systems (trophies, career mode, unlocks) are additions layered on top of that freedom, not a replacement for it — see "Progression" below for how that tension gets resolved in practice.

**Authoring complexity vs. runtime complexity are different budgets.** A contraption made of ten interacting hazards is trivial to *ride through* (it's just riding), but can be very hard to *place and configure* on a small screen. Every editor tool should be scored on how simple its placement gesture is, independent of how complex the resulting gameplay is. This matters especially because freehand track drawing is already mobile-native (a finger draws a line) — richer tools shouldn't fight that.

**Physical rewards, not clock manipulation.** Style rewards (flips, wheelies) pay out as a speed boost — position on the track — never as time subtracted from the clock. The race clock has to stay pure riding time because ghost replay is indexed by it; anything that fiddles with the clock makes the ghost visually teleport. This is a hard constraint on any future reward system, not just a historical bug fix.

## Core systems (current state)

A brief map of what exists today, for context — see project memory for full implementation detail on any of these.

**Bike physics.** Custom rigid-chassis-plus-two-wheels model (spring/damper suspension per wheel), verbatim-ported from the original JS prototype rather than rebuilt on Godot's physics engine, specifically to preserve tuned feel exactly. Rear-wheel drive, gear-based acceleration with per-gear power falloff, always-on automatic transmission (manual shifting was retired from the front end as a deliberate arcade-feel decision). Bunny hop is treated as the game's general-purpose "skill gate" mechanic — used to reach alternate routes and to skip hazards like switches, not just as a single-purpose trick.

**Track editor (Edit Mode).** In-world, toggled directly on the race screen (no separate editor screen) — freehand pen drawing with a stroke-based smoothing stabilizer, an autosmooth pass, a smoothing brush, undo, and a hard rule that terrain is "ink," never vector points, so drawing always feels like freehand drawing rather than placing nodes. Floating platforms are a twin of the ground pen (one-way, top-surface-only collision). Tunnels are the one tool that's point-placed rather than freehand, specifically because they need to span multiple screens without requiring a continuously-held stroke.

**Placed objects.** Mines and trampolines both ride the same point-object foundation: a bare `{x, y}` anchor snapped to the nearest surface, shared save/undo/eraser/respawn-avoidance wiring. Every future placeable hazard (switches, fans, cannons, balloons, decorative props) should extend this pattern rather than inventing a new one.

**Save system.** A library of named tracks plus one working-in-progress slot, each with its own best time and ghost recording. Editing a track clears its session best/ghost (since the geometry that produced them no longer exists); explicit save/overwrite is the only thing that touches the permanent library record. Ghosts store the exact bike build that earned them, so a ghost's silhouette always matches the bike that actually raced it.

**Bike customization (Garage).** Physics customization (wheel size/reach, ride height, suspension, weight, engine power, top speed — 12 knobs) is entirely separate from visual customization (wheel/strut/bodywork/rider colors — 21 knobs); collision only ever reads the physics knobs. All physics knobs are fenced by simulation-swept stability limits so no combination of sliders can produce a broken or exploitable bike.

**Jump testing.** The editor keeps the last ride as a scrubbable ghost; pausing on any frame branches up to four color-coded headless physics simulations (full gas / partial throttle / coast) off that exact moment, with graded landing markers. Exists specifically to avoid the "race from the start line just to see one landing" loop.

## Online Community & Accounts

*(Referenced from TODO item 23.)*

**Auth approach.** Use a managed backend-as-a-service for authentication and data storage — Firebase, Supabase, or PlayFab are all reasonable — rather than building account/password infrastructure by hand. This is standard advice for a solo, non-professional-engineer developer: password storage, session tokens, and account recovery are exactly the kind of thing that's easy to get subtly wrong and expensive to get right, and all three options have a generous free tier for an indie project at prototype scale.

**Don't gate the game behind an account.** The core experience — riding, building tracks, personal bests, offline saves — should work fully with zero account, exactly as it does today. Only prompt for account creation at the moment a player actually tries to do something that requires the cloud: uploading a track, or viewing/comparing against online leaderboards. That's a contextual signup ("you're about to upload — pick a name and password") rather than a wall at boot, and it directly serves the stated goal of not making this feel like signing up for a AAA publisher account.

**Keep the account itself lightweight.** Username and password is enough; don't require an email or real name up front. The tradeoff to be upfront with players about: a username/password account (rather than a device-only "recovery code" scheme) is what makes true cross-device save-carrying possible, and it's the more standard, better-supported pattern — but it does mean asking for slightly more than a Nintendo-style friend code would. Given the choice, I'd take the standard username/password route over inventing a lighter-weight custom scheme, since the custom scheme adds real engineering risk for a marginal friction reduction.

**Username moderation.** No automated filter list catches everything, and the false-positive problem is the same one you already correctly flagged for track content. Recommended approach: a static reject-list check at signup time (catches the obvious cases immediately, no review latency), backed by the same report-and-review pipeline planned for track content — a reported username gets human eyes on it, same as a reported track. Don't try to solve this with detection alone.

**Terms of Service.** The checkbox-before-upload idea is exactly right and matches how other UGC platforms (Steam Workshop, for instance) handle this — a lightweight "I confirm this track follows the guidelines" checkbox linked to an actual TOS page. For the friends-and-family prototype phase, a placeholder TOS is fine; before any real public release, that page needs to be a real document (adapted from a template or reviewed by a lawyer) plus a published privacy policy, both of which are also required by app store listings regardless of moderation approach. *(Not legal advice — a factual note that these are standard requirements, not a substitute for legal review before shipping publicly.)*

**Monetization note for later:** if mobile IAP or a premium unlock happens eventually, it has to go through Apple's/Google's own payment systems — not an outside payment link. Worth remembering when that phase actually starts, not a concern now.

## Content Moderation

*(Referenced from Thoughts/Concerns item 1.)*

The core tension: the main track surface (the height-field) is naturally hard to draw anything recognizable with, but platforms are a full freehand twin of the ground pen — completely open, and therefore completely able to render profanity, symbols, or worse.

Two options were on the table: restrict platforms to straight lines with limited angling (removes the risk entirely, at the cost of a real chunk of the tool's expressiveness), or try to detect offensive content automatically (unreliable for line-art/silhouette content specifically — an image classifier trained on photos isn't built to recognize "a swastika made of straight platform segments," and the false-positive risk on harmless shapes is real, exactly as suspected).

Recommended middle path, in three layers:

1. **A mild geometric/complexity cap on freehand platforms**, not a straight-lines-only rule. The specific idea: cap point density or curvature so that the tool remains genuinely freehand (curves, ramps, whoops are all still expressive) while making it impractical to render a small, detailed, recognizable shape — most legitimate racing platforms are long, open, elongated strokes, while most offensive content needs to be compact and closed. A closed-loop or "path returns near its own start" detector could specifically flag suspiciously compact shapes for extra scrutiny without touching normal jump/ramp platforms at all.
2. **Report-and-review as the real backstop, not pre-upload detection.** This was already the direction settled on for track content generally (client-side report + block buttons, human review of reported tracks at small scale, automated pre-screening only once volume justifies it) — this is the right call, and it's the layer that actually catches things geometry restrictions can't, including content assembled from *multiple* placed objects (mines, trampolines, decorations) arranged into a shape or word rather than drawn as one platform stroke. A shape restriction on platforms alone doesn't fully close that door, which is one more reason not to rely on geometry restriction as the only defense.
3. **Editorial surfaces get an extra gate.** A "top 20" or "most upvoted" list is curated exposure, not just storage — anything that can appear there should have cleared review or a time/view threshold first, so a fresh upload can't reach the featured list before anyone's had a chance to report it.

## Remixing & Attribution

*(Referenced from Thoughts/Concerns item 2.)*

The concern: a player downloads someone else's track, makes a trivial change, and reuploads it as their own. The instinct to solve this with a per-track "others can edit and reupload" toggle is sound, but I'd build it as an explicit **remix system with attribution**, not a plain permission flag:

- Every remixed track stores a link back to its parent (`parent_track_id` or equivalent) and displays "Remix of [original]" on its page, crediting the original creator by construction rather than by honor system.
- Default the "allow remixing" toggle to **off**. A creator's track is protected unless they explicitly opt in — that matches normal expectations of authorship, and it's easy to add a one-line explanation in the UI when they toggle it on (your instinct to warn them here was right).
- Keep remixes **out of the main top-tracks / most-downloaded browser by default** — surface them under the original track's page instead, as a remix list/tree. This does two things at once: it keeps the top-level browser from filling up with near-duplicates, and it removes the incentive to reupload-for-karma, since a remix doesn't compete on the main leaderboard surfaces the same way an original does.
- As a cheap mechanical backstop underneath all of this: hash each track's underlying geometry/object data, and flag (or block) an upload that's near-identical to an existing track whose creator hasn't enabled remixing. Deterministic, cheap to compute, and it catches the "download, nudge one point, reupload" case even if someone ignores the remix system entirely.

## Progression

*(Referenced from TODO items 13, 14, and Thoughts/Concerns item 3.)*

Career mode — a set of premade tracks unlocked by completion — is a good fit and a well-worn pattern; two ideas worth building into it beyond the basic unlock structure:

**Use career tracks to teach mechanics progressively**, instead of a text-heavy tutorial. A mine can be introduced on track 3, a tunnel on track 5, a balloon cluster on track 7 — each new track quietly introduces one new toy in a low-stakes setting before it starts showing up in harder combinations. This is consistent with the "always fun" filter (learning by doing beats reading instructions) and gives career mode a clear identity beyond just being "more tracks."

**The hard rule for all unlocks, trophies included: never gate anything that affects a lap time.** This is the throughline connecting items 13 and 14 above. The Garage already stores a bike's exact build with every ghost recording specifically so ghosts stay honest — if trophies or career progress locked away a faster tire type or more power, a new player's times would become structurally incomparable to a veteran's for reasons that have nothing to do with skill, which cuts directly against both competitive integrity and the "complete freedom to experiment" pitch that's the stated soul of the game. Every performance-affecting knob (Garage physics, tire types once they exist) should be available to everyone from the start.

That leaves plenty of room for unlocks that *do* feel rewarding without that risk: cosmetics (paint, decals, rider gear) and track-editor content (decorative props, maybe eventually new hazard types) as career/trophy rewards. The editor-content reward in particular ties progression back into the sandbox/creation loop — which is the actual game — rather than treating racing and building as separate systems that only racing feeds.

## Appendix: status snapshot (2026-07-26)

A point-in-time summary of what's built vs. queued vs. awaiting playtest, for anyone picking this project up cold. Project memory is the source of truth as work continues; this snapshot will drift.

**Shipped and user-verified:** core bike physics (arcade pass), track editor core (draw/smooth/undo/autosmooth), save/library system, single-ghost racing, laps with seamless stitching, drop-through platforms, mines (point-object foundation), Garage physics customization.

**Built, awaiting playtest:** trampolines, bike-look visual customization, crash explosion (debris + dust), background art (3-layer parallax), terrain color/gradient look, start pad, tunnels (including path editing groundwork, rocky ceilings, severing), staged bunny hop, wheelie mechanic, style boost (flip/wheelie → speed boost), camera/zoom, jump-testing overlay + its FPS on/off toggle, respawn/crash-check refinements.

**Next in the build queue (as of 2026-07-20):** hump/bump terrain tool, then surface types (physics pass, then paint-UI pass).

**Designed but not yet built:** cannons, balloons, the unified "kinetic surface" force primitive (springs/fans/boosters/treadmills), track switches (depends on the kinetic-surface primitive and/or a general trigger system).

**Deliberately shelved:** portals (teleport breaks the x-monotonic respawn/lap assumption; cannons are the sanctioned stand-in for the same thrill).

**Not yet started:** UI overhaul, custom bike/environment art beyond the current placeholders, audio (SFX/music — the stub API is ready for it), trophies/progression, weather, day/night lighting, online accounts and track sharing, version control for the project itself.
