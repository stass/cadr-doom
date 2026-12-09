# lispm-doom

A wireframe Doom for the MIT CADR Lisp Machine: a Zetalisp program for
System 100 that draws Doom levels as lines, run here inside the
[webcadr](https://github.com/stass/webcadr) emulator. The renderer is a
translation of id Software's Doom renderer (BSP walk, wall segments)
into Lisp; the levels come from [Freedoom](https://github.com/freedoom/freedoom).

This is a guest program: it runs on the emulated machine and is not part
of the emulator.

Licence: GPL version 2 only (see `COPYING`, and `NOTICE` for why "only"
and for the Freedoom levels' BSD-3-Clause licence).

## Layout

| Path | What |
| --- | --- |
| `lisp/hello.lisp` | smoke test of the development loop |
| `lisp/speed.lisp` | speed test: arithmetic, line drawing, clear and blit, a model frame |
| `lisp/input.lisp` | input test: polling keys without blocking |
| `lisp/render.lisp` | the wireframe renderer: loads a map file and draws a view |
| `lisp/world.lisp` | collision, the player's movement and height, using lines, doors and lifts |
| `lisp/things.lisp` | things: monsters and their AI, items, obstacles, the pistol, health and ammo, and their drawing |
| `lisp/play.lisp` | playing the map: keys, tics, `(doom-play)` |
| `lisp/doom.lisp` | the entry file: loads the renderer, the world, the things, the player and E1M1, and starts play |
| `tools/wad2map`, `tools/wad.rb` | converts a map of a Doom WAD to the map file the guest loads |
| `test/wad_test.rb` | the converter's tests (`ruby test/wad_test.rb`) |
| `tools/run-on-lispm` | runs a Lisp file on the emulated machine, headless, and saves the screen |
| `tools/events.mjs` | writes the key-event log `run-on-lispm` replays |
| `tools/check-play` | plays E1M1 headless: a walk, a wall, a closed and an opened door, a fight; checks where the player stops, that a monster dies and that monsters hurt, and saves the views |
| `docs/stage1.md` | what the speed and input tests found |
| `docs/levels.md` | Freedoom, the converter, the renderer and what it costs |
| `docs/play.md` | collision, movement, doors and lifts, things, monsters and shooting, the game clock, and what they cost |

## Running

Needs a built webcadr checkout (`lm`, the Listener state image and the
release pack; `WEBCADR` names it, default
`/Users/stas/projects/lispm-unkernel`), Node 23.6 or later (it imports
webcadr's `web/cadet-keys.ts` directly, which needs type stripping) and macOS `sips` for the PNG.
The first run unpacks the release disk to
`$DOOM_SCRATCH/disk-sys-100-0.img` (default `/Volumes/Optaine/lispm/doom`).

```sh
tools/run-on-lispm lisp/hello.lisp "(progn (hello) (sys:%halt))"
```

This starts the machine from the idle-Listener state image, offers the
file to the guest as `OZ: /upload/hello.lisp`, types

```lisp
(login 'lispm)
(load "OZ: //upload//hello.lisp")
(progn (hello) (sys:%halt))
```

into the Listener (System 100's traditional readtable takes `/` as an
escape inside strings, so each `/` of a path is typed `//`), runs until
the machine halts or for `-b` boundaries (macroinstructions) after the
typing, and writes the screen. A form that ends in `(sys:%halt)` stops
the run as soon as it is done; without it the run takes the whole `-b`
budget. Each run gets its own directory under `$DOOM_SCRATCH/runs`,
printed last, with `screen.png`, `lm.out` (lm's report: `steps` are
microinstructions, `icount` macroinstructions), the event log and
`download/`, the files the guest wrote to `OZ: /download/NAME`:

```lisp
(with-open-file (s "OZ: //download//result.text" ':direction ':output)
  (print 'hello s))
```

Writing results to a download file and reading it on the host is more
reliable than reading the screen.

`-k` appends raw key directives after the form, for input tests:
`-k @wait=1000000 -k @hold=W,2000000` waits a million boundaries, then
holds W down for two million. See `tools/events.mjs`.

The emulator runs the microcode one microinstruction at a time, about
0.3 million macroinstructions (11 million microinstructions) a second on
the host, so a run that loads and compiles a file and does a few seconds
of guest work takes a minute or two. Compile hot functions in the guest
(`(compile 'name)` after the `defun`): the interpreter is far slower.

## Measuring speed

The emulator's clock is deterministic: it advances 1 microsecond per
macroinstruction and per clock read. Differences of
`(time:microsecond-time)` in the guest therefore count macroinstructions,
not host time and not CADR time. Work inside one microcoded instruction
(`bitblt`, `sys:%draw-line`) counts as one tick however long it runs, so
those are measured in microinstructions instead: run the same form with
and without the work, each ending in `(sys:%halt)` and typing the same
keys, and divide the difference in lm's `steps` by the repeats. Keep the
dispatch the same in both (compiled, chosen before the loop), as
`speed-run` does. A CADR ran about
5.56 million microinstructions a second (180 ns nominal microcycle; see
webcadr's `web/speed.ts`). `docs/stage1.md` has the numbers.

## Drawing a level

Fetch Freedoom and convert a map as `docs/levels.md` says (the WAD stays
out of the repository), then:

```sh
M=/Volumes/Optaine/lispm/doom/maps
tools/run-on-lispm -u $M/e1m1.map -o e1m1.png lisp/render.lisp \
  '(progn (doom-load "OZ: //upload//e1m1.map") (doom-setup) (doom-show 0 0) (sys:%halt))'
```

`(doom-show FORWARD TURN)` draws the view from player 1's start moved
FORWARD map units ahead and turned TURN degrees to the left, at the top
left of the Listener, and writes what it drew to `download/view.text`.
`(doom-frames N)` draws the start view N times, for measuring.

## Playing

`lisp/doom.lisp` is the whole game in one form: it loads the renderer
(`lisp/render.lisp`), the world (`lisp/world.lisp`), the things
(`lisp/things.lisp`), the player (`lisp/play.lisp`) and the map
`e1m1.map` from `OZ: /upload/` and starts from player 1's start, at
Doom's third skill, "Hurt me plenty".

| Key | |
| --- | --- |
| W, S | forward, back |
| A, D | turn left, right |
| `,` `.` | step left, right |
| E or Space | use: open the door ahead (within 64 units), or work a lift's switch; after death, start again |
| F | fire the pistol (hold to keep firing) |
| Q | quit: the Listener comes back, cleared |

Walls block the player as in Doom (a 16-unit radius, steps up to 24
units, a 56-unit gap to pass), and the player slides along them.
Doors open with E and close again after about four seconds; lifts work
from their switch or by walking over their trigger line. Monsters wake
when they see the player, chase and attack; the pistol fires with F
(not Ctrl: the page does not promise Ctrl reaches the guest as a held
key, and a letter is polled like the movement keys). The line under
the view shows health, bullets and kills; walking over health and
bullets picks them up. At 0 health the view sinks and E starts the
level again. The player
moves at Doom's walking speed, with its acceleration and friction: the
game runs Doom's 35 tics a second by the guest clock, however long a
frame takes. On the webcadr page that clock is host time, so the walk
keeps Doom's pace and a slower machine shows fewer frames; in a
deterministic `lm` run (`run-on-lispm`) it counts macroinstructions.
`docs/play.md` has the details.

On the webcadr page (it starts at the Listener, logged in):

1. Make `e1m1.map` as `docs/levels.md` says (Freedoom is not in this
   repository).
2. Upload `lisp/render.lisp`, `lisp/world.lisp`, `lisp/things.lisp`, `lisp/play.lisp`, `lisp/doom.lisp` and
   `e1m1.map` with the page's Upload command; uploaded files appear on
   the file server under `OZ: /upload/` (webcadr's
   `docs/things-to-try.md`, item 27).
3. Type `(load "OZ: //upload//doom.lisp")` and press Return. Loading the
   map, compiling the code and setting up play take about 39 million
   macroinstructions, so it takes a while; then the view appears at the
   top left.

Headless, `tools/check-play MAP/e1m1.map` plays seven key scripts under
`run-on-lispm`: a walk from the start (hold W, turn left with A, hold W
again), walking into the start room's north wall, walking into the
first closed door on the way, opening that door with E (and waiting,
then walking through), holding F at a zombieman until a monster dies,
and standing still before the zombiemen until they hurt the player. It checks where the player stopped and saves each view to
`$DOOM_SCRATCH/shots/`, with where the player stood (`play.text`:
frames, tics, position, eye height, angle, floor and ceiling, and the
doors and lifts still moving, the player's health, bullets and kills,
and each monster). `(doom-play X Y DEGREES)` starts
elsewhere than player 1's start.
