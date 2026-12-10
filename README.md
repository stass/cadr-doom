# cadr-doom

PLAY LIVE at [webcadr](https://stass.github.io/webcadr/) website.

An outline Doom for the MIT CADR Lisp Machine: a Zetalisp program for
System 100 that draws Doom levels as white edges on black, with hidden
lines removed, run here inside the
[webcadr](https://github.com/stass/webcadr) emulator. The renderer is a
translation of id Software's Doom renderer (BSP walk, wall columns,
sprite clipping) into Lisp; the levels and the pictures of monsters,
items and the pistol come from [Freedoom](https://github.com/freedoom/freedoom).

![Animated play in Freedoom's E1M1: two zombiemen come down the corridor, the pistol fires and one of them falls](docs/images/play.gif)

![A fight in Freedoom's E1M1: two zombiemen in a corridor, the pistol, and the status bar](docs/images/e1m1-fight.avif)

![The title screen with Doom's main menu: New Game, Options, Read This!, Quit Game](docs/images/menu.avif)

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
| `lisp/plot-speed.lisp` | speed test: plotting a point or a short span by rectangle, `bitblt`, `aset` and line |
| `lisp/render.lisp` | the renderer: loads a map file and draws a view's edges on the play window |
| `lisp/world.lisp` | collision, the player's movement and height, using lines, doors and lifts |
| `lisp/things.lisp` | things: monsters and their AI, items, obstacles, the pistol, health and ammo |
| `lisp/sprites.lisp` | loads the outline pictures; draws things clipped by the walls, the pistol and the status bar |
| `lisp/play.lisp` | playing the map: keys, tics, `(doom-play)` |
| `lisp/menu.lisp` | the front end: the title screen, Doom's menus and its small font |
| `lisp/level.lisp` | the game: title, menu and play, map after map, with the intermission between |
| `lisp/doom.lisp` | the entry file: loads the renderer, the world, the things, the player and the front end, and shows the title |
| `tools/wad2map`, `tools/wad.rb` | converts a map of a Doom WAD to the map file the guest loads |
| `tools/wad2sprites`, `tools/sprites.rb` | converts the sprites a map uses, and the pistol, to outline pictures the guest loads |
| `tools/sprite-sheet`, `tools/sprite_sheet.rb` | draws a map's converted pictures at all sizes into a PNG contact sheet, to judge the conversion without the guest |
| `tools/wad2front`, `tools/front.rb` | converts the title, the menus' and the intermission's pictures and the small font to one-bit pictures the guest loads |
| `tools/status_bar.rb` | draws the status bar's pictures (frame, labels, digits) and dithers its faces, for the sprite file |
| `test/wad_test.rb`, `test/sprites_test.rb`, `test/sprite_sheet_test.rb`, `test/status_bar_test.rb`, `test/front_test.rb` | the converters' tests (`ruby test/wad_test.rb`, and so on) |
| `tools/run-on-lispm` | runs a Lisp file on the emulated machine, headless, and saves the screen |
| `tools/events.mjs` | writes the key-event log `run-on-lispm` replays |
| `tools/check-play` | plays E1M1 headless: a walk, a wall, a closed and an opened door, a fight; checks where the player stops, that a monster dies and that monsters hurt, and saves the views |
| `tools/check-front` | runs the title, the menus, a new game, a pickup message, E1M1's exit, the intermission and E1M2 headless; checks the map, skill and message each ends on, and saves the screens |
| `tools/compile-qfasl` | compiles the files `doom.lisp` loads to QFASL files on the emulated machine, headless, and saves the front pictures as they load to `front.qfasl` |
| `tools/front-digest.lisp` | digests of the front pictures' state, with which `compile-qfasl` checks that `front.qfasl` restores it |
| `tools/web-bundle` | gathers the files the webcadr page serves to play Doom with one click |
| `docs/front.md` | the title, the menus, skills, messages, exits and the intermission |
| `docs/stage1.md` | what the speed and input tests found |
| `docs/levels.md` | Freedoom, the converter, the renderer and what it costs |
| `docs/play.md` | collision, movement, doors and lifts, things, monsters and shooting, the game clock, and what they cost |
| `docs/renderer-plan.md` | where a frame goes, what was tried to make it cheaper, and the steps planned |

## Running

Needs a built webcadr checkout (`lm`, the Listener state image and the
release pack; `WEBCADR` names it, default
`../webcadr` beside this repository), Node 23.6 or later (it imports
webcadr's `web/cadet-keys.ts` directly, which needs type stripping) and macOS `sips` for the PNG.
The first run unpacks the release disk to
`$DOOM_SCRATCH/disk-sys-100-0.img` (default `scratch/` in this repository, ignored by git); set `DISK_GZ` to
System 100's `disk-sys-100-0.img.gz` (fetched by webcadr's `tools/fetch`) for that first run.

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
M=scratch/maps
tools/run-on-lispm -u $M/e1m1.map -o e1m1.png lisp/render.lisp \
  '(progn (doom-load "OZ: //upload//e1m1.map") (doom-setup) (doom-show 0 0) (sys:%halt))'
```

`(doom-show FORWARD TURN)` puts up the play window (black, over the
whole screen), draws the view from player 1's start moved FORWARD map
units ahead and turned TURN degrees to the left, and writes what it drew
to `download/view.text`. `(doom-frames N)` draws the start view N times,
for measuring; `(doom-frames-report N)` also writes the
macroinstructions they took to `download/frames.text`. The window stays
up; `(play-screen-off)` gives the screen back to the Listener.

## Playing

`lisp/doom.lisp` is the whole game in one form: it loads the renderer
(`lisp/render.lisp`), the world (`lisp/world.lisp`), the things
(`lisp/things.lisp`), the player (`lisp/play.lisp`), the front end
(`lisp/menu.lisp`, `lisp/level.lisp`) and its pictures `front.pic`
from `OZ: /upload/`, and shows Freedoom's title. A key opens Doom's
menu: New Game, then a skill, starts E1M1; Read This! lists the keys.
Each map's exit leads to the intermission (kills, items, secrets, time
and par) and the next map, loaded from `e1mN.map` and `e1mN.spr` on
`OZ: /upload/`. `docs/front.md` has the details.

| Key | |
| --- | --- |
| W, S | forward, back |
| A, D | turn left, right |
| `,` `.` | step left, right |
| E or Space | use: open the door ahead (within 64 units), or work a lift's switch; after death, start again |
| F | fire the pistol (hold to keep firing) |
| Tab | the menu, over the paused game (the page keeps Escape; Alt Mode works too) |
| Q | quit: the Listener comes back, cleared |

In the menus W and S (or I and K) move, Return (or Space or E) chooses,
Tab or Backspace goes back, and Y answers a question.

Walls block the player as in Doom (a 16-unit radius, steps up to 24
units, a 56-unit gap to pass), and the player slides along them.
Doors open with E and close again after about four seconds; lifts work
from their switch or by walking over their trigger line. Monsters wake
when they see the player, chase and attack; the pistol fires with F
(not Ctrl: the page does not promise Ctrl reaches the guest as a held
key, and a letter is polled like the movement keys). Doom's status
bar under the view shows ammo, health, arms, the face and the ammo
table, and a line centred under it the kills; the who-line at the
foot of the screen is blacked out during play and comes back on Q.
Walking over health and
bullets picks them up. At 0 health the view sinks and E starts the
level again. The player
moves at Doom's walking speed, with its acceleration and friction: the
game runs Doom's 35 tics a second by the guest clock, however long a
frame takes. On the webcadr page that clock is host time, so the walk
keeps Doom's pace and a slower machine shows fewer frames; in a
deterministic `lm` run (`run-on-lispm`) it counts macroinstructions.
`docs/play.md` has the details.

On the webcadr page (it starts at the Listener, logged in):

1. Make `e1m1.map` and `e1m1.spr` (and the next maps' pairs, as many
   as you want to play) as `docs/levels.md` says, and `front.pic` with
   `tools/wad2front --notice COPYING.txt freedoom1.wad front.pic`
   (Freedoom is not in this repository).
2. Upload `lisp/render.lisp`, `lisp/world.lisp`, `lisp/things.lisp`,
   `lisp/sprites.lisp`, `lisp/play.lisp`, `lisp/menu.lisp`,
   `lisp/level.lisp`, `lisp/doom.lisp`, `front.pic`, `e1m1.map`
   and `e1m1.spr` with the page's Upload command; uploaded files appear on
   the file server under `OZ: /upload/` (webcadr's
   `docs/things-to-try.md`, item 27).
3. Type `(load "OZ: //upload//doom.lisp")` and press Return. Loading and
   compiling the code and reading `front.pic` take about 132 million
   macroinstructions, so it takes a while; then the title covers the
   screen, and a key opens the menu.

`doom.lisp` loads each program file without a type, and System 100's
`load` opens `NAME.qfasl` when there is one and `NAME.lisp` otherwise.
`tools/compile-qfasl FRONT QFASLDIR` compiles the program once,
headless: the guest compiles each file in `doom.lisp`'s order with
`compiler:qc-file`, each in a run of its own that first loads the QFASL
files of those before it, so that each compiles against the macros the
page will load. Then it reads FRONT (a `front.pic`) with the compiled
program and saves the pictures as `front-load` leaves them, bit arrays
and all, to `front.qfasl` (`front-save`). A last run loads the game
from the QFASL files alone as the page does, checks that no file was
compiled with a different version of a macro and that `front.qfasl`
restores every bit, and prints the load's cost. The tool keeps the
QFASL files with `SOURCES.sha256`, the digests of the sources compiled
and of FRONT. Uploading the QFASL files beside the sources skips reading
and compiling the sources and reading `front.pic`: the program loads in
about 6 million macroinstructions instead of 74 million, and the
pictures in about 3 million instead of 58, so the whole load takes
about 8.5 million instead of 132. `doom.lisp` loads the pictures with
`front-restore`, from `front.qfasl` when it is uploaded and `front.pic`
otherwise.

`tools/web-bundle MAP SPR QFASLDIR OUTDIR` gathers the same files,
`doom.lisp`, the files it loads (each program file's QFASL file from
QFASLDIR, refused unless `SOURCES.sha256` matches the source in `lisp/`,
and its `.lisp` source; `front.pic` from beside MAP, and `front.qfasl`
from QFASLDIR, refused unless it was made from that `front.pic`), E1M1's
MAP and SPR, the later maps' `e1mN.map` and `e1mN.spr` found beside MAP,
`NOTICE` and `COPYING`, into OUTDIR; a webcadr
build given that directory as `LM_DOOM` offers Doom under Demos, where
one click uploads the files and types the `load`.

Headless, `tools/check-play MAP/e1m1.map` (with `e1m1.spr` beside it) plays seven key scripts under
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
