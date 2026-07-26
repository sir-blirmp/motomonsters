# Motomonsters — TODO / Backlog

Last updated: 2026-07-26

This is the working backlog for Motomonsters, organized around the items Ken raised on 2026-07-26, with Claude's input folded into each one: current implementation status (pulled from project memory and the actual `dirt-bike` Godot project), a recommendation, and any concerns. Companion doc: `docs/GAME_DESIGN_DOCUMENT.md`, which holds the standing design principles and policy decisions (moderation, remixing, progression) referenced below rather than repeated here.

## 1. Trampolines overhaul

Currently: a trampoline's *physics* mat sits at a fixed height of 12px (tuned specifically to stay under the stock 13px wheel radius so bikes don't roll clean underneath it), with speed-scaled bounce (restitution 0.35 at gentle impacts up to 1.30 at fast ones) and a chassis-kick share so the whole bike launches, not just the wheel. A 400px drop currently rebounds about 750px.

Two different things could be making it feel small, and they're worth separating: the *visual* mat can be resized independently of the physics (already flagged as an option — "raise the DRAWN frame only, keep the physics mat at 12"), and the *physics* itself has a real gap now that the Garage lets players build bikes with 6–30px wheels: a 12px mat was tuned around a 13px wheel, so big-wheel builds may barely trigger it at all, while tiny-wheel builds mount it more easily than intended. That's a likely root cause of "little impact" for anyone who's built a big-wheeled bike.

Recommendation: give trampolines a placement-time size setting (small/medium/large, or a slider), mirroring the strength setting proposed for mines below — this solves "too small" as a creative choice rather than a single global constant, and it's a small extension of the existing point-object pattern. Separately, fix the underlying wheel-radius interaction so mat height scales sensibly relative to whatever bike is riding it, or at least widen the physics margin so large-wheel builds still trigger reliably. Also worth just raising the bounce ceiling (`tramp_max_out`) and the top of the restitution curve if the goal is more "wow" per bounce, independent of the sizing fix.

## 2. Mines: launch instead of crash, and a strength setting

Worth knowing up front: mines already don't "crash" the player in the tumble sense — there's no CRASH banner, no ragdoll tumble. What happens today is a short hide-and-relocate: explosion effect, bike disappears for ~0.35s, then reappears nearby and drops back onto the surface. So the ask here isn't "stop crashing the player," it's "replace the invisible teleport-and-drop with an actual physical launch the player can see and (ideally) still influence in the air."

Recommendation: build this on the trampoline's impulse system rather than as a new mechanism — apply an upward/outward impulse to the chassis and wheels (same "wheel impulse alone dies in the suspension clamp, chassis needs its own kick" lesson trampolines already learned) instead of hiding the bike and repositioning it. This is a nice simplification, not just a bigger feature: it replaces a specialized hide/relocate/blink state machine with the same physics-launch approach already proven out. It also means a mine explosion becomes a real airborne moment — flippable, screenshot-able, consistent with the wheelie/flip-bonus system that already rewards air time.

One thing to decide: should a mine launch ever be strong enough to flip the bike into an actual crash on a bad landing? I'd lean yes — that's more interesting than a mine being risk-free — but it's your call on the "always fun" test.

The strength-at-placement idea is a straightforward data change (add a `power` field alongside the existing bare `{x, y}`) and scales the launch impulse per mine.

The "reset every lap" toggle is easy: mines already clear their detonated-list on every lap crossing by design (a deliberate 2026-07-20 decision, not a bug), so this just needs a per-track rule bool next to the existing ones (lap count, auto-shift, void-affects-platforms) that gates whether that clear happens.

## 3. Tunnel path editing after placement

Worth flagging before scoping this: tunnels don't currently save their original placement nodes. What gets stored per tunnel is the *baked result* — a floor-height array sampled per column — not the vector points you clicked while drawing it. So "select a tunnel and drag its points" isn't a small UI addition on top of existing data; it needs the tool to preserve the original control points (a new field alongside the baked floor) so there's something meaningful to grab and drag, and a rebake step that regenerates the floor curve from edited points the same way it's generated at creation time.

Recommendation: build this as an editor-tool mode switch on the existing tunnel tool (T) rather than a new tool — select mode shows a tunnel's nodes as draggable handles (your "cursor becomes a pointer within edit range" idea is the right affordance), drag rebakes just that tunnel's span. Worth deciding whether dragging a node needs to re-run the same terrain-snap / depth-minimum checks that placement does, since an edited node could just as easily create an invalid tunnel (too shallow, crossing another bore) as a fresh one can.

## 4. Tunnel disconnection when terrain changes

This already has a safety net: tunnels automatically "sever" when a ground edit exposes or buries part of their span — exposed sections get trimmed or split, fragments too small to matter get dropped, and it silently self-heals stale saves on load. So the game currently never ships a tunnel that's broken or floating; it just quietly resolves itself.

What's missing is exactly what you're describing: a *choice*. Recommendation: keep the automatic severing as the invisible backstop (never let something genuinely broken reach the player), but add the confirmation popup only when an edit would meaningfully shrink or delete a tunnel — say, past some percentage of its span — rather than on every tiny terrain nudge near a tunnel, since minor edits already get silently "forgiven" by design. Trivial changes stay silent; a real conflict prompts your three-way choice (auto-regenerate to the new terrain / delete / jump into tunnel edit mode — which item 3 above would need to exist first for that third option).

## 5. Tunnel graphics/lighting polish

Agreed, this is genuinely low-priority — and there's more here already than you might realize: tunnels already have rocky hanging teeth on the ceiling, a soft Photoshop-style inner-shadow gradient under those teeth, and a dark tube-fill body. A "torch" or light prop is a natural, cheap addition once item 3 or the general prop system exists — it's just another point-object anchored to the tunnel floor, same pattern as mines and trampolines.

## 6. Wheelies: test and refine

The mechanic is built (2026-07-14) but never verified: entry via hop+pull or power-wheelie, then a genuinely physics-based balance once you're up — mouse-wiggle rate acts as pump torque against an inverted-pendulum tip point, not a simplified hold-a-button minigame. That's a deliberate design choice you made at the time ("not trigger-based"), but it also means it can be *hard* to feel out blind, especially for players who don't immediately understand "wiggle rate = pump." This is squarely a "needs a dedicated playtest" item, not a rebuild — I'd suggest doing this in its own short session focused only on wheelies, since it's exactly the kind of feel-tuning that needs your hands on the mouse rather than a design discussion.

If it turns out to feel bad even after tuning, worth having a fallback in your pocket: an accessibility-style toggle between "physics pump" (current) and a simplified assist mode, rather than replacing the mechanic outright.

## 7. Multiple ghost racers (top 3, configurable count)

Straightforward extension of the existing per-track best-time/ghost slot — it currently stores exactly one `{bestTime, ghost}` pair per track; this becomes an ordered list of up to N. Needs: updated save/comparison logic (a new run compares against and can displace any of the top N, not just first place), rendering multiple ghost silhouettes at once (distinct tint/alpha per rank so they're readable together), and a player setting for count (1–5, default 3) following the same pattern as the existing pitch-sensitivity slider.

One thing worth flagging: ghost recordings aren't free — each one is a 30Hz position trace capped around 10 minutes. Three ghosts per track triples what needs to be stored and, later, synced online. That's fine for local play; when online sharing arrives, it may be worth only syncing the #1 ghost (or top 3, but compressed) rather than assuming full parity with the local experience — a call to make in the online-infra phase, not now.

## 8. UI overhaul + wireframe

This is already sequenced in the release plan as its own phase (PC/mouse first, one shared visual system — palette, type, icons, HUD layout — established before any mobile touch redesign), and that sequencing still makes sense: nothing else on this list should get a final look-and-feel pass before the UI system it has to live inside exists. Recommendation: before jumping to visual design, produce an actual low-fidelity wireframe pass (every screen and its buttons, no art) as its own deliverable — happy to help build that as a first step once you're ready to start this phase, separate from the polish work elsewhere on this list.

## 9. Continued graphics / custom bike art

The current crash explosion depends on the bike being *vector polygon art* — each traced SVG panel is a separate colored polygon, and the explosion identifies which panel is which by matching its baked stock hex color against tune.gd's live color knobs. That coupling is fragile by design (it's explicitly noted that the four bodywork colors must stay distinct or the color-matching breaks) and it would NOT survive being replaced by hand-drawn raster art wholesale.

Good news: the hand-drawn art pipeline you already planned sidesteps this cleanly, because it was designed as separate PNG pieces from the start — wheel, chassis, swingarm, fork, and multiple rider pieces, not one flat sprite. That piece-based plan maps directly onto "things that fly apart in an explosion" almost for free. Recommendation: when real art lands, rewire the crash explosion to launch actual art pieces (each PNG as its own physics debris chunk) instead of colored polygons, and retire the hex-color-matching trick entirely rather than trying to preserve it — it was always a stopgap for placeholder art.

## 10. Ragdoll racer on crash

You may already have most of this: the current tumble-crash explosion already separates the rider from the bike — a helmet circle and torso quad already fly outward independently from the bike panels and wheels, landing and settling in the dirt like the rest of the debris. What's not there yet is anything that reads as *articulated* — right now the rider is two simple shapes, not a jointed ragdoll with limbs.

Recommendation: playtest the existing crash explosion first and see whether the rider pieces already read as "the racer flew off" before investing in a more complex ragdoll. If it still reads as "two shapes among the debris" rather than "a person," the cheapest next step is probably splitting the rider into a couple more pieces (arms/legs) with their own spin, not a full joint-constraint ragdoll system — consistent with how the rest of the debris system already works.

## 11. Audio

Agreed, this is a later-stage item — and there's a small thing worth knowing that makes it low-risk to defer: the current sound module is a stub that already matches the original game's sound-call API, so every place in the code that would trigger a sound effect is already wired up correctly. Adding real SFX and music later should mostly be a matter of filling in that stub, not touching gameplay code.

## 12. Continued hazards / "wacky races" elements

Going through this list against what's already designed or queued:

**Already next in the build queue:** the hump/bump terrain tool, and generalized surface types (mud/ice/snow/grass as paintable grip, replacing the discrete "mud pit" idea) — both already scoped as the next two items after trampolines/garage. Pavement fits naturally into the same surface-type system as just another grip value.

**Already fully designed, just not built:** cannons (aim via mouse-Y drag, either continuous-loop or player-aimed, adjustable strength — you were excited about this one) and balloons (player keeps control while floating but it feels floatier and less responsive, birds pop *some* of a cluster rather than an all-or-nothing pop, count/pull-strength/duration all creator-configurable). Both came out of the 2026-07-17 brainstorm session fully spec'd. Given they're ready to build, I'd suggest moving them up ahead of items still needing a design pass.

**Needs a design pass before building (Tier 2):** switches, and fans/turbines — both were flagged as candidates for a single unified "kinetic surface" primitive (one force/velocity system with presets for springs/fans/boosters/treadmills/moving platforms) rather than four separate bespoke systems. Building fans as a one-off now would mean redoing the work when switches and the others arrive; worth designing that shared primitive once, first.

**Portals: still shelved, and I'd leave them there.** The blocker is architectural, not just effort — a teleport breaks the game's core assumption that position only moves forward along the track (used by respawn logic and lap counting). Cannons were specifically designed as the "where will I land?!" thrill portals were chasing, without that teleport problem. I'd only revisit portals after the rest of the roadmap is further along, and only if cannons don't scratch that itch after all.

**Lava that hardens over time:** reasonable as a timed hazard state, no architectural blockers I'm aware of. The fire-pit idea that lets heat melt ice blocking a tunnel entrance is a fun stretch goal but it's really two hazards coupled together (a "temperature" state plus a tunnel-entrance obstruction system) — I'd build fire pits as a standalone hazard first and treat the ice-melting interaction as a follow-up once both pieces exist independently.

**Mario Kart-style powerups:** worth naming a real difference from Mario Kart up front — Motomonsters has no live opponents, only ghosts. That means powerups can't be used *against* anyone; they only affect your own run, and whatever you do with one gets baked into your own ghost recording the way everything else does. That's actually a simpler design space than Mario Kart's (no rubber-banding, no "someone else used a blue shell on me" fairness problem) but it also means the fun has to come entirely from route/timing decisions on your own track, not from chaos between racers. Worth defining these with that in mind rather than porting Mario Kart's item list directly.

**Spike pits/saw blades, track speed boosts, drag-and-drop premade jump shapes:** all straightforward, no notes beyond what's already in the design — speed boosts in particular are close enough to a "surface type" that they might just be one more entry in that system rather than a separate object.

## 13. Trophies and unlocks

This is where I'd push back a little, specifically on one part of the idea. Unlocking *cosmetics* via trophies is exactly the kind of unlock system that works well and costs nothing — no notes there. Unlocking *performance* — max speed, tire type/grip, anything that changes lap times — is the part I'd recommend against, and here's the concrete failure mode: the Garage's physics knobs already get stored with every ghost recording specifically so a ghost's bike matches what actually raced. If some of those knobs are locked behind a trophy grind, then a new player's ghost times become structurally incomparable to a veteran's for reasons that have nothing to do with skill — exactly the "unfair" feeling this genre lives and dies on, and it directly undercuts the "complete freedom to experiment" pitch that's the stated soul of the game.

Recommendation: keep every performance-affecting Garage knob available to everyone from the start — this is a skill-and-creativity game, not an RPG stat-grind — and spend trophies exclusively on cosmetics (paint jobs, decals, rider gear) and on track-editor content (new decorative props, maybe eventually new hazard types as a reward for engaging with the online community). That keeps trophies feeling rewarding without ever touching competitive integrity.

## 14. Tire types

This pairs naturally with the surface-types system already in the build queue rather than being a separate feature — once ground has a surface identity (mud/ice/snow/grip value) and tires have a type, the mechanic is just a friction-multiplier lookup between the two. Worth building tire types as a small follow-up to surface types A/B rather than its own project, and worth reading it against item 13 above: if tire types become Garage knobs (which fits how Garage already works), they should stay freely available like the rest of Garage, not trophy-gated.

## 15. Weather

Fun, and I'd design it the same way as tire types: as a modifier on systems that already exist rather than new bespoke physics. Rain temporarily acting like a mud surface, wind interacting with the already-planned fans/balloons — reusing the surface-grip and force-primitive infrastructure means weather is mostly a matter of animating existing knobs over time, not inventing new physics.

## 16. Day/night/evening lighting

Cosmetic layer on the existing three-layer parallax sky system, plus a headlamp cone and (for night) a limited view radius. One design call worth making explicitly: I'd set time-of-day as a *track-creator* setting (like lap count or auto-shift already are) rather than a player preference, specifically so everyone racing a given track's leaderboard faces the same visibility conditions — a player-side toggle would be fine cosmetically but shouldn't be allowed to change how much of the track you can see if it affects competitive integrity at all.

## 17. Air particles (speed feel)

Cheap, no gameplay impact, easy win — this can likely reuse the existing fleck-particle simulation pattern already used for dirt kick-up and mine explosions rather than needing a new particle system.

## 18. Bike speed streaks

Same category as 17 — a fading trail effect, and there's already a similar "fade over time" technique in the trampoline mat's sag-decay rendering that this could crib from directly.

## 19. Background art settings (desert/plains/city/mountains/tropical)

The engine for this already exists — the three-layer parallax background (gradient/hills/arid) built 2026-07-21 is one theme through a system built to hold more. Each additional setting is new layer art plus a new set of tune.gd color/shape knobs following the same pattern already established, not new engine work.

## 20. Track artwork (procedural vegetation, underground gags)

New system, but I'd build it on the existing point-object pattern (mines, trampolines) rather than inventing a new one: auto-placement based on terrain shape and the chosen theme, with the same manual eraser/override tools the other placed objects already have. Worth adding manual hand-placement too (in the spirit of the drag-and-drop premade-elements idea) so players aren't stuck with whatever the algorithm picked if they want a specific look.

## 21. Track color customization

Partially exists already — there are already tune.gd knobs for ground color-stepping and gradient behavior, they're just global engine constants right now rather than something exposed in Edit Mode. This is UI exposure work on top of existing systems, not new rendering.

## 22. Edit-mode simulation polish

Worth knowing this is much closer to done than the ask suggests: an "onion-skin" jump-testing system already exists — pause the scrubber on any past frame and up to four colored trajectory arcs (full gas / partial throttle / coast, in distinct colors) branch off it live, with graded landing markers. There's also already a session-only ON/OFF toggle (added 2026-07-21, specifically to fix the FPS-during-editing complaint) that fully suspends the overlay and its background simulation when off — that toggle hasn't been playtested yet.

Recommendation: playtest the existing ON/OFF toggle before building anything new here — there's a real chance it already solves the FPS problem. If the GolfTopia-style "one at a time, sequential reveal" feel is still wanted on top of that (versus the current all-four-at-once), that's a smaller follow-up (a display-mode toggle) rather than a rebuild.

## 23. Online accounts, usernames, and TOS

This deserves its own section rather than a short note — see **"Online Community & Accounts"** in `docs/GAME_DESIGN_DOCUMENT.md` for the full writeup (auth approach, the "don't gate at boot" account flow, username moderation, and the TOS checkbox flow). Short version: use a managed auth provider (Firebase Auth or similar) rather than building your own, let players do everything offline with zero account until the moment they try to upload a track or view leaderboards, and treat username moderation with the same report-and-review approach already decided for track content rather than trying to solve it with a filter list alone.

---

# Thoughts & concerns — responses

See `docs/GAME_DESIGN_DOCUMENT.md` for the full reasoning behind each of these; short versions below with a link into the doc.

**1. Freehand platform content moderation** — I'd recommend against the pure straight-lines-only restriction as your only line of defense; it solves the problem completely but costs a real chunk of the platform tool's expressiveness (platforms are currently a full freehand twin of the ground pen). See **"Content Moderation"** in the design doc for a hybrid I'd suggest instead: a mild shape/complexity cap that makes recognizable obscene shapes impractical without banning curves and ramps outright, combined with the report-and-review system already decided for track uploads, plus keeping new uploads out of featured/top lists until they've cleared review or a time/view threshold.

**2. Track cloning / reupload concerns** — See **"Remixing & Attribution"** in the design doc. Short version: I'd build this as an explicit remix-and-credit system (a stored parent-track link, "Remix of X" shown on the page) rather than a plain edit toggle, default the toggle to OFF, and keep remixes out of the main top-tracks lists by default so the browser doesn't fill up with near-duplicates.

**3. Progression / career mode** — See **"Progression"** in the design doc. Short version: agreed on a career mode of premade tracks: I'd also use it to teach mechanics progressively (a mine on track 3, a tunnel on track 5, etc.) instead of a tutorial wall of text, and reward completion with cosmetics/track-editor content rather than anything that touches competitive stats — same reasoning as item 13 above.

**4. Overall thoughts** — Two practical notes, not tied to a specific feature: this project still isn't in version control (flagged back on 2026-07-19, still true) — worth doing before the UI overhaul and multi-platform work pile more changes into a single Google Drive folder with no history. And given how much of this list already has existing infrastructure to build on (surface types, cannons, balloons, the hump tool) versus genuinely new systems (trophies, weather, online accounts) versus pure polish (particles, streaks, lighting), I'd sequence roughly: finish what's already queued → the overdue playtest pass on everything "awaiting playtest" → UI/art pass → progression/career → online. That's consistent with the release-pipeline plan already agreed on 2026-07-19, not a change to it.
