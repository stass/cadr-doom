# The front end: title, menus, messages and the levels

`lisp/menu.lisp` draws the title screen and Doom's menus (`m_menu.c`);
`lisp/level.lisp` plays Episode 1 map after map with Doom's
intermission (`wi_stuff.c`) between them. `(doom-main)`, which
`lisp/doom.lisp` calls, starts at the title.

## Pictures

`tools/wad2front WAD front.pic` converts Freedoom's own pictures
(`tools/front.rb`): the title `TITLEPIC`, the menus' words and skulls,
the intermission's words, digits and level names, and the small font
`STCFN033` to `STCFN095` (characters `!` to `_`; lower case is drawn as
upper case, as Doom does). Each is scaled as the view scales Doom's
320x200 screen, 2.4 across and 2.88 down, so a picture Doom puts at
(x, y) is drawn at the view's corner plus (12x/5, 72y/25).

* The title is an ordered dither (8x8 Bayer) of its brightness,
  stretched so its darkest 2 percent are black and its brightest 1
  percent white, then lifted by a gamma of 0.8: the picture is mostly
  dark and reads poorly without it.
* The words and letters are white where they are brighter than 22
  percent of the picture's brightest pixel: Freedoom's red letters keep
  their darker lower halves and lose only their shadows. A higher share
  cut the letters in half; a lower one merged them with their shadows.
  The small font's strokes are a pixel or two wide, and at that share
  its letters ran together; they are white above half the brightest.
* Every picture but the title has a halo: a mask of the pixels within
  2 of its letters' (a 5x5 square without its corners), on a box 2
  larger on each side. The guest draws the halo black (`ALU-IOR`) and
  then the letters white (`ALU-ANDCA`), so the words read on the title's
  dither and on the view, and the rest of their box shows what is
  under it.

`front.pic` has the map file's format (`DOOM-FRONT`, the tables
`*FR-WIDTH*`, `*FR-HEIGHT*`, `*FR-LEFT*`, `*FR-TOP*`, `*FR-HALO*` (the
halo's width, 0 for none), `*FR-START*`, `*FR-BITS*` (each picture's
letters' rows, then its halo's), a checksum) and carries Freedoom's
licence as comments. `FRONT-LOAD` checks every size, halo (at most 4)
and start before using any. Reading the file and building each
picture's bit array take most of the game's load, so
`tools/compile-qfasl` does it once, headless, and saves the result with
`FRONT-SAVE` (System 100's `COMPILER:DUMP-FORMS-TO-FILE`) to
`front.qfasl`: the variables of `*FRONT-STATE*`, the notice first.
`doom.lisp` loads the pictures with `FRONT-RESTORE`, from `front.qfasl`
when it is uploaded and `front.pic` otherwise. The saved bit arrays
take their subscripts in the order of the machine that saved them
(`ROWS-FIRST-P`, which follows the screen's array). The page runs the
same System 100 world as `compile-qfasl`, so the order is the same
there; on a machine where it differs `FRONT-RESTORE` reads `front.pic`
instead. `FRONT-RESTORE` does not compare `front.qfasl` with
`front.pic`: uploading a new `front.pic` by hand means uploading the
`front.qfasl` made from it too, or none. The
pictures are in a fixed order, `*FRONT-NAMES*` in `lisp/menu.lisp` and
`Front::NAMES` in `tools/front.rb`; a test checks that the two agree.

## Keys

The page has no arrow keys and keeps Escape for itself, so the menu
uses keys the Space Cadet keyboard and the page both have:

| Where | Key | |
| --- | --- | --- |
| title | any | the main menu |
| play | Tab (or Alt Mode) | the menu, over the paused game |
| menu | W or I, S or K | up, down |
| menu | Return, Space or E | choose |
| menu | Tab, Backspace (Rubout) or Alt Mode | back; in the main menu, close it |
| question | Y | yes; any other key is no |
| intermission | any | show all the counts; then go on |

The menus run between frames, never inside one: Tab ends `PLAY-LOOP`
(its loop test also checks `*MENU-TAPPED*` and `*EXIT-KIND*`) and play
starts again afresh after the menu, with the clock restarted so the
paused time does not count. Besides those two tests a frame pays only a
comparison for the message, and a tic one for the secrets (the
player's sector comes from the move's own check, `*P-SECTOR*`).

## The menus

Doom's main menu without Load Game and Save Game: New Game, Options,
Read This! and Quit Game, at Doom's places, with the skull blinking
every 8 tics beside the chosen item. The words' halos keep them
readable over the title and over a paused game's lines alike. Each
blink first draws the background again under both skulls' boxes (the
title's bits, or the paused game's view), so the skull never leaves a
black box behind.

* **New Game** opens the skill menu, Hurt me plenty chosen; Nightmare!
  asks first, as Doom does. There is one episode, so no episode menu.
* **Options**: End Game (in a game, after asking: back to the title)
  and Messages on or off.
* **Read This!** lists the keys.
* **Quit Game** asks, and Y gives the screen back to the Listener. Q
  during play still quits at once.

## Skills

The map file holds the things of every skill with their flags
(`tools/wad2map`); `THINGS-SETUP` spawns those for `*SKILL*` as
`P_SpawnMapThing` does: none marked multiplayer-only (16), and only
those carrying the skill's bit (1 for the two easiest, 2 for Hurt me
plenty, 4 for the two hardest). I'm too young to die halves the damage
the player takes, and it and Nightmare! double the bullets picked up.
Nightmare's fast and respawning monsters are not modeled.

## Messages

Picking up an item says so at the view's top left for 4 seconds of play
(140 tics), in Doom's words: "Picked up a clip.", and so on. On death
the message says how to start again or open the menu. The Messages
option turns pickup messages off. With no front pictures loaded (the
headless `tools/check-play`), messages are written in the window's font.

## Levels and the intermission

An exit (switch 11, line 52 walked over; secret exits 51 and 124) sets
`*EXIT-KIND*` and play stops after that tic. The intermission shows the
map finished, then counts up, as `WI_updateStats` does, kills, items
and secrets as percentages (2 a tic) and the time beside Doom's par for
the map (3 seconds a tic); a key shows them all, the next key shows the
next map entered, and that map loads after 4 seconds or a key.

* **Items** counts the count items this game picks up: health bonuses,
  soul spheres and berserk packs. Armor and the other power-ups are not
  modeled, so they are left lying and not counted.
* **Secrets** counts the sectors of special 9 the player has stood on
  the floor of (`P_PlayerInSpecialSector`).
* **Time** is the tics played on the map since its last start, paused
  time not counted.

The next map is Doom's: E1M9 after a secret exit, E1M4 after E1M9, else
the one after. Each map is two files on `OZ: /upload/`, `e1mN.map` and
`e1mN.spr`, loaded when play reaches it; if they are not there, a
screen says so and the game goes back to the title. After E1M8 the
episode is over (Doom's finale text is not shown).

`(doom-game MAP X Y DEGREES)` plays from map MAP, at (X, Y) facing
DEGREES when given, without the title: scripted runs use it.

## Checks

`tools/check-front DIR` (with `front.pic`, `e1m1.map`, `e1m1.spr`,
`e1m2.map` and `e1m2.spr` in DIR) runs the front end headless: the
title; the main menu; New Game and the skill menu; Read This!; New
Game, Ultra-Violence and E1M1's start (46 monsters, against Hurt me
plenty's 29); a health bonus picked up with its message; E1M1's exit
switch used and the intermission; and on through it to E1M2. It checks
the map, the skill, the items and the message the runs end on, and
saves the screens to `$DOOM_SCRATCH/shots/front-*.png`. The keys run
on the deterministic clock, so the waits for loading are fixed counts
of boundaries (`LOAD`, `MAP`); keys typed while a map loads are thrown
away, so a wait too short shows as a check that did nothing.
