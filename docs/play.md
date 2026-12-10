# Playing: collision, movement, doors, monsters and the game clock

`lisp/world.lisp` moves the player through the map as Doom does, and
`lisp/play.lisp` runs it from the keys and the clock. Both translate
linuxdoom-1.10:

| Doom (linuxdoom-1.10) | Here | |
| --- | --- | --- |
| `P_PointOnLineSide`, `P_BoxOnLineSide`, `P_LineOpening` (p_maputl.c) | `point-on-line-side`, `box-on-line-side`, `line-opening` | as is, in whole map units |
| `PIT_CheckLine`, `P_CheckPosition` (p_map.c) | `check-line`, `check-position` | the blockmap cells under the box, each line once (`validcount`); things through `check-things` (below) |
| `P_TryMove` (p_map.c) | `try-move` | lines, the 56-unit height, the 24-unit step; walking over a special line triggers it |
| `P_SlideMove` (p_map.c) | the slide in `xy-movement` | along an axis instead (below) |
| `P_ThingHeightClip` (p_map.c) | `height-clip` | for the player, after a floor or ceiling moves |
| `P_UseLines`, `PTR_UseTraverse` (p_map.c) | `use-lines`, `trace-crossing` | 64 units ahead, the nearest line first; a closed line stops it |
| `P_XYMovement`, `P_ZMovement` (p_mobj.c) | `xy-movement`, `z-movement` | speed capped at 30 units a tic, steps of at most 15, friction 29/32, gravity 1 unit a tic per tic |
| `P_Thrust`, `P_CalcHeight`, `P_MovePlayer` (p_user.c) | `thrust`, `calc-height`, `player-tic` | no bob |
| `G_BuildTiccmd` (g_game.c) | `play-loop` | walking speeds: forwardmove 25, sidemove 24, turns 20 then 40 (of 4096) a tic after 6 tics |
| `T_MovePlane` (p_floor.c) | `move-plane` | never crushes: a plane that would squeeze the player stays put |
| `EV_VerticalDoor`, `EV_DoDoor`, `T_VerticalDoor` (p_doors.c) | `vertical-door`, `do-door`, `door-tic` | 2 units a tic (8 for the fast ones), open 150 tics |
| `EV_DoPlat`, `T_PlatRaise` (p_plats.c) | `do-plat`, `plat-tic` | down-wait-up-stay lifts: 4 units a tic (8 fast), wait 105 tics |
| `P_UseSpecialLine`, `P_CrossSpecialLine`, `P_FindLowest...Surrounding` (p_spec.c) | `use-special-line`, `cross-special-line`, `lowest-around` | the door and lift specials below |

The specials handled: used doors 1, 26 to 28 and 117 (open, wait,
close; a second use turns them around) and 31 to 34 and 118 (open and
stay); walk-over doors 2 and 86 (open), 3 and 75 (close), 4 and 90
(open, wait, close); lifts 10, 88, 120, 121 (walk over) and 21, 62,
122, 123 (use). A door opens to the lowest ceiling around it less 4, a
lift lowers to the lowest floor around it. W1 and S1 lines lose their
special once used. Keyed doors open without keys. Every other special
does nothing.

## Units

Doom keeps positions in 16.16 fixed point, which does not fit the
CADR's 25-bit fixnums. The player's position, speed and height are in
1/256 map units (8.8): a map 32768 units across is 2^23, and the
products that update them (thrust, friction) stay under 2^24. Collision
tests take whole map units, as Doom's `P_PointOnLineSide` does already;
the side tests multiply a line's delta by a distance, which is a bignum
(correct, slower) only for lines and distances whose product passes
2^24. Floor and ceiling heights are whole map units, as in the WAD.

## What differs from Doom

* **Sliding.** `P_SlideMove` traces the box's leading corners to the
  nearest blocking line, moves up to it and slides along it. Here a
  blocked step is retried along x alone, then along y alone, and the
  speed along the blocked axis is dropped. The player stops short of a
  wall by up to one step, then creeps up to it over the next tics as
  speed builds again from zero; against a wall at an angle the slide
  follows the open axis. It costs one or two extra `try-move`s on a
  blocked tic and nothing otherwise.
* **Splitting.** `P_XYMovement` halves steps over 15 units only when
  they are positive; here in either direction.
* **Using.** `P_PathTraverse` walks the blockmap cells along the use
  line. Here every line in the cells under its box is tested, and the
  ones it crosses are taken nearest first; the same lines, in the same
  order.
* **Moving planes.** A moving floor or ceiling checks only the player,
  and no plane crushes; things on a lift keep their height until they
  move. No bob, sounds, switch textures, keys or running.

## Things

`tools/wad2map` writes the things `P_SpawnMapThing` (p_mobj.c) might
spawn in a single-player game: not the player and deathmatch starts
(types 1 to 4 and 11), not those flagged multiplayer-only (16), each
with its option bits. `THINGS-SETUP` spawns those whose bits include
the skill's (`*SKILL*`, the menu's choice; `docs/front.md`): at Doom's
third skill, "Hurt me plenty" (`sk_medium`), those with bit 2.
Freedoom's E1M1 then has 209: 29 monsters (4 zombiemen, 10 shotgun
guys, 10 imps, 5 demons), items and obstacles.
`lisp/things.lisp` translates:

| Doom (linuxdoom-1.10) | Here | |
| --- | --- | --- |
| `P_Random` (m_random.c) | `p-random` | the same table; each level starts at index 0, but the sequence drawn differs (below) |
| `mobjinfo`, `states` (info.c) | `*thing-classes*`, `*state-table*` | the classes below; run and stand frames, which differ only in sprite, are one state each |
| `P_SpawnMobj`, `P_SpawnMapThing` (p_mobj.c) | `spawn-thing`, `things-setup` | angle rounded down to 45 degrees, stand tics randomized |
| `P_SetMobjState`, `P_MobjThinker` (p_mobj.c) | `set-state`, `things-tic` | states and actions only: monsters have no momentum |
| `P_SetThingPosition`, `P_UnsetThingPosition` (p_maputl.c) | `link-thing`, `unlink-thing` | blocklinks as per-cell lists in arrays |
| `PIT_CheckThing` (p_map.c) | `check-things` | the cells under the box widened by 32; things as tall as the map, as in Doom |
| `P_TryMove` (p_map.c) for monsters | `monster-try-move` | height, 24-unit step, no drop of more than 24 |
| `P_CheckSight`, `P_CrossBSPNode`, `P_CrossSubsector` (p_sight.c) | `check-sight`, `cross-bsp-node`, `cross-subsector` | no REJECT table; a seg stands for its linedef |
| `A_Look`, `A_Chase`, `A_FaceTarget`, `P_LookForPlayers`, `P_CheckMeleeRange`, `P_CheckMissileRange` (p_enemy.c) | `a-look`, `a-chase`, `face-target`, `look-for-player`, `check-melee-range`, `check-missile-range` | as is, the player the only target |
| `P_Move`, `P_TryWalk`, `P_NewChaseDir` (p_enemy.c) | `p-move`, `try-walk`, `new-chase-dir` | whole units: a diagonal step of speed 8 is 5 |
| `A_PosAttack`, `A_SPosAttack`, `A_TroopAttack`, `A_SargAttack` (p_enemy.c) | `thing-action` with `bullet-attack`, `monster-shot` | imps: see below |
| `P_DamageMobj`, `P_KillMobj` (p_inter.c) | `damage-thing`, `kill-thing`, `damage-player` | pain chance, threshold, the zombieman's clip; the player is pushed back |
| `P_TouchSpecialThing`, `P_GiveBody`, `P_GiveAmmo` (p_inter.c) | `touch-special`, `give-body`, `give-ammo` | health bonus, stimpack, medikit, clip, box of bullets |
| `A_WeaponReady`, `A_FirePistol`, `A_ReFire`, `P_GunShot` (p_pspr.c) | `weapon-tic`, `fire-pistol` | 4 + 6 + 4 + 5 tics; held fire shoots every 14 |
| `P_DeathThink` (p_user.c) | `death-tic` | the view sinks; use restarts the level |

The classes, from mobjinfo:

| Class | Types | Radius | Health | Speed | Pain chance | Attack |
| --- | --- | --- | --- | --- | --- | --- |
| zombieman | 3004 | 20 | 20 | 8 | 200 | a shot for 3 to 15, spread up to 1/16 turn each way |
| shotgun guy | 9 | 20 | 30 | 8 | 170 | three such shots |
| imp | 3001 | 20 | 60 | 8 | 200 | claw for 3 to 24 in melee range, else a shot for 3 to 24 at twice the spread |
| demon (and spectre) | 3002, 58 | 30 | 150 | 10 | 180 | bite for 4 to 40 in melee range |
| health, bullets, other items | 2014 2011 2012; 2007 2048; the rest | 20 | | | | picked up: health and bullets only |
| barrel, pillars and trees | 2035; 26 43 47 48 2028; 54 | 10; 16; 32 | | | | solid |

Other types are not spawned (in E1M1 the corpses, hanging bodies and
the like, which neither block nor act).

The player has 100 health and 50 bullets at the start, at most 200 of
each (health above 100 only from bonuses). The pistol (F) fires after 4
tics, for 5, 10 or 15; held, it fires again every 14 tics, the first
shot straight and the later ones off by up to 1/64 turn, as Doom's.

### Drawing

The view is drawn as Quandoom draws Doom: white edges on black, hidden
lines removed. `lisp/render.lisp` keeps Doom's renderer structure
(linuxdoom-1.10 r_bsp.c, r_segs.c, r_plane.c): the BSP walk goes front
to back, `solidsegs` keeps it out of columns a solid wall has covered,
and per column `*ceiling-clip*` and `*floor-clip*` (Doom's ceilingclip
and floorclip) hold the rows still open. `store-wall-range` steps a
seg's edges across its columns as `R_RenderSegLoop` steps its texture
rows: the front ceiling's and floor's edge where they meet the seg (on
a two-sided line only where the height changes), the bottom of an upper
wall and the top of a lower wall. Each edge is drawn only over the
columns where its row is open, as one line per run of such columns;
where it falls more than a row from one column to the next, that
column's rows are plotted inside its open rows instead, so a steep edge
cannot cross a nearer wall between columns. Vertical edges stand at the
linedef's ends. Then the seg narrows the open rows as Doom's does: a
solid wall closes its columns, a two-sided line closes the rows above
its front ceiling (or its upper wall) and below its front floor (or its
lower wall). Floors and ceilings stay black. Between two sectors open
to the sky the ceilings count as one (Doom's sky hack), so no upper wall
stands in the sky; the converter marks those sectors (`*sector-sky*`).

The view is Doom's full-screen 320 by 200 (its view with the status bar
hidden) scaled by 1.2 and drawn 2 screen pixels a view pixel: 768 by
576, the screen's width; the status bar goes under it rather than over
its last 32 rows. The projection is the same as for Doom's 320 by 168
view over the bar, so the taller view shows more above and below
(a vertical field of view of 64 degrees instead of 55), as Doom's full
screen does, and the pistol sits that much lower, showing more of
itself. The walls are worked out
in 256 columns of 3 screen pixels (rows stay 2 pixels high); a finer
384 columns of 2 pixels look much the same but cost a third more column
work (see "What drawing costs"). An edge is a line two screen pixels
thick; a column's vertical edge is 3 wide. Sprites keep the finer grid:
a thing is placed to the screen pixel and clipped by the columns it
touches. The view is drawn into a buffer and copied to the play window, a black window over
the whole screen that also takes the keys; Q puts it away and gives the
screen and the keys back to the Listener.

The screen is 768 by 963 pixels. The view and the bar, 668 rows
together, are centred on the main screen (the 939 rows above the
who-line), with a white rule 4 rows above the view and one 4 rows
under the bar, so they read as one framed picture; the kills are a text
line centred under the lower rule. Messages (an item picked up; on
death, how to start again) are written at the view's top left, where
Doom shows its messages (`docs/front.md`). During
play the who-line (the clock, the user and the process state at the
foot of the screen) is stopped with `TV:INHIBIT-WHO-LINE` and blacked
out; however play ends, `doom-play`'s `unwind-protect` puts the flag
back as it found it and redraws the who-line. Only a warm boot during
play skips that; `(setq tv:inhibit-who-line nil)` then starts it again. Two marks it does not control stay: the disk and
run lights, which the microcode and the scheduler write straight into
the screen memory at row 895 (each a 32-pixel dash, near the middle),
flash in the black under the kills line while the disk or a process
is busy.

Things are drawn from Freedoom's sprites. `tools/wad2sprites` reads the
picture each thing type of the map shows standing (the front view) and,
for a monster, its last death frame, and the pistol and its flash; it
smooths each (every pixel the median of its 3 by 3 neighbourhood, which
removes the texture), scales it to six sizes (1.2 to 0.21 view pixels a
picture pixel, heights 1.2 times more; a pixel is opaque where at least
half the pixels it covers are, with their mean brightness) and keeps an
outline, as Quandoom draws its monsters: the boundary of the opaque
pixels and a few lines inside. The picture's brightness is cut at its
median into a dark and a light band; a region of one band under 6
pixels, or under 1/72 of the scaled picture's box, is merged into the
band around it, and the line is drawn on the dark side of each
remaining boundary between bands, so a zombieman's legs and arm and
the hand on the pistol stand out without the speckle of the pictures'
shading. A lone opaque pixel is dropped. It also keeps the opaque
pixels as a mask. `tools/sprite-sheet` draws the converted pictures of
a map at all six sizes into a PNG contact sheet, as the guest draws
them, to judge a conversion without running the guest. `lisp/sprites.lisp`
loads them (`sprites-load`); a thing at depth Z takes the size nearest
its scale 192 / Z. Each is first drawn as its mask in black, so it hides
the edges behind it, then its outline in white.

Doom clips each sprite against the drawsegs nearer than it
(`R_DrawSprite`). Here a thing takes a copy of its columns' open rows
when the BSP walk reaches its subsector, before that subsector's walls:
those rows are what every nearer wall left open. After the walls the
things are drawn far to near, each column only inside its copy, a
`bitblt` per run of columns whose open rows are the same; so a thing
never shows through a nearer wall. A thing whose picture reaches past
its subsector into a nearer one is not clipped by the walls drawn
between them; and a thing in a subsector the walk does not reach is not
drawn.

At most 64 things are listed a frame, as Doom's 64 vissprites. A thing
whose columns all lie behind one solid wall drawn so far would draw
nothing; it is not listed, so unlike Doom it does not count toward the
64 nor take room in the pool of copied clips (8 192 columns), and a
view that reaches either limit shows things Doom would drop.

The pistol (and for 7 tics after a shot its flash) is drawn last, at
the bottom of the view where `R_DrawPSprite` puts it on Doom's view.
Under the view is Doom's status bar (`st_stuff.c`), 768 by 92 screen
pixels, drawn by `tools/status_bar.rb` rather than converted from
Freedoom's `STBAR` and digits, whose pixel art does not survive being
turned into outlines at this size: the edges come out lumpy, and the
small digits and the labels unreadable. The converter draws it at the
screen's own pixels, one bit each, and adds it to the sprite file:

* a background with what never changes: a 2-pixel rule along the top,
  dividers between the panels (AMMO, HEALTH, ARMS, the face, ARMOR,
  the keys and the ammo table, at Doom's places scaled to the width),
  the labels, the percent signs, the arms' boxes and key slots, and
  the ammo table's names and slashes;
* big digits, each the outline of a union of cells on an 8 by 12 grid
  of 4-pixel cells, 2 pixels wide, so every stroke is clean by
  construction (32 by 48 pixels, 35 apart);
* small digits and letters from a 5 by 7 font at twice size, and a dim
  copy of digits 2 to 7 (every other pixel) for the arms not owned;
* the faces, the only pictures taken from Freedoom (`STFST01` to
  `STFST41` and `STFDEAD0`): scaled 2.8 times to fill their panel,
  centred across and placed down by their top offsets, their brightness stretched over the faces'
  range and ordered-dithered (Bayer 4 by 4), their silhouette outlined.

It also writes where each field goes (`*ST-FIELD-X*`, `*ST-FIELD-Y*`),
so the guest's numbers land where the background leaves room for them.
The fields show AMMO, HEALTH, ARMS (the pistol owned, bright),
ARMOR, and the ammo table (bullets, shells, rockets, cells: current
and most). The face follows health in Doom's five steps
(`ST_calcPainOffset`), looking ahead; it does not look around, grin or
wince. Only what changed is drawn again: a field's box is cleared to the
background and the field drawn over it, so a frame where nothing
changes costs a few comparisons. The kills are a text line under the
bar, drawn when they change.

### What differs from Doom

* **No sound.** Monsters wake only on seeing the player, in front of
  them or within 64 units (`A_Look` without the sound target), so
  shooting does not wake the monsters around, and the ambush flag has
  nothing to do.
* **Imps** shoot a hitscan at twice a zombieman's spread instead of
  throwing a fireball the player could step aside from.
* **Shots are flattened to the map.** `P_AimLineAttack` and
  `P_LineAttack` trace the line through the blockmap; here a shot hits
  the nearest shootable thing whose box the line passes within 2048
  units, if the shooter can see it (`check-sight`, which takes heights
  into account), and nothing else. Barrels are solid but not shootable;
  bullet puffs and blood are not drawn.
* **Monsters** have no momentum, so the player's shots do not push them;
  they open plain doors (special 1) but do not trigger walk-over lines;
  they drop only the zombieman's clip. A moving floor or ceiling does
  not check them (no `P_ChangeSector`): a monster on a lift keeps its
  height until it moves, and a door closes on a monster standing in it
  instead of going back up, leaving it stuck there.
* **Aiming.** The shot goes to the nearest monster on its line and hits
  only if the player can see it; a nearer monster hidden by a height
  difference stops a shot that would have reached a visible one behind.
* **Random numbers.** Doom also draws from the table for each thing
  spawned (`lastlook`), for sounds (seeing, active, dying) and for the
  player's pain; none of those happen here, so the same play draws a
  different sequence than Doom's.
* **The player** picks up only health (with the soul sphere and the
  berserk pack's health) and bullets; no armor, keys or other weapons.
* **Sight** has no REJECT table, so every check walks the BSP along the
  line of sight; it is `P_CheckSight`'s own walk otherwise.

### What drawing costs

Microinstructions, measured as `README.md` says, 10 frames against
none with the same keys typed. A whole frame of play, the start view
with its things and the pistol (`doom-view-frames`, everything loaded):

| | Microinstructions | At 10 times a CADR |
| --- | --- | --- |
| the column work of 384 columns as first written | 7 129 000 | 7.8 frames a second |
| as below, 256 columns, 240 rows | 4 855 000 | 11.5 frames a second |
| 288 rows (Doom's full-screen view) | 4 925 000 | 11.3 frames a second |
| 300 rows, for comparison | 4 939 000 | 11.3 frames a second |
| 288 rows, measured over 40 frames without interrupts | 5 006 000 | 11.1 frames a second |
| the same with the walk, things and lean loop of `docs/renderer-plan.md` (steps 1 to 3) | 4 532 000 | 12.3 frames a second |

The two last rows were measured over 40 frames against none, the
frames inside `without-interrupts` so that no other process runs among
them, which is how `docs/renderer-plan.md` measures; the same view costs
more that way than over 10 frames. The three rows before them were
measured together, on the map and sprite
files of one conversion; an earlier conversion gave 4 949 000 for the
240 rows. A row more costs about 1 500 microinstructions: clearing and
copying the buffer grow with its area, and only the nearest floor and
ceiling edges reach the extra rows, so the column work hardly grows.
The 48 rows of Doom's full screen cost 1.4%.

That misses the 13 frames a second aimed at (4.3 million); at a CADR's
speed a frame takes 0.9 s. The steps, on the start view without things
(`render.lisp` alone, `(doom-frames-report 10)` against
`(doom-frames-report 00)`); each step up to the 256 columns draws the
same view pixel for pixel:

| Step | Microinstructions | Saved |
| --- | --- | --- |
| 384 columns as first written | 6 462 000 | |
| an edge's row kept biased so one shift gives the row and the new clip value; shallow edges (at most a row a column) without the steep edge's checks; a solid wall's columns left to solidsegs, which the sprites read, instead of closing them in the clip arrays | 5 561 000 | 901 000 |
| one divide for a row where the product fits a fixnum (the same quotient); each seg's ends kept at load, not looked up through the vertex tables | 5 341 000 | 220 000 |
| the column loop open coded for each kind of two-sided seg (ceiling edge or not, upper wall, floor edge or not, lower wall) | 5 100 000 | 241 000 |
| 256 columns of 3 screen pixels | 4 399 000 | 701 000 |
| loops for segs whose edges are all shallow without the steepness test; no test for a closed column (clip values only narrow) | 4 305 000 | 94 000 |
| the vertical edges at a linedef's ends without consing a list | 4 293 000 | 12 000 |

The walk alone (the same frames with `store-wall-range` doing nothing,
384 columns) is 1 828 000, of which clearing and showing the buffer are
about 0.26 million: the rest of the frame is the column work, about 1
100 column visits at 256 columns, each some 60 macroinstructions of
reading the clips, shifting the edges' rows, comparing and narrowing.
The things add about 0.66 million (listing each thing in its subsector,
projecting, copying the columns' clips, and two `bitblt`s a run of
columns). What is left would take fewer steps rather than cheaper ones,
for instance fewer column visits (Doom visits each column once per wall
in front of it, about four times here).

The 256 columns look much as 384 did: edges are still two screen
pixels thick and stepped a row at a time; a vertical edge is three
pixels wide, and a steep edge's steps are three pixels apart instead of
two. `lisp/plot-speed.lisp` measured the drawing primitives: a 2 by 2
`sys:%draw-rectangle` costs about 320 microinstructions and 9 more a
screen row, a `bitblt` of the same 760, a short `sys:%draw-line` 400.

Loading the sprite file (94 kilobytes) and expanding its pictures takes
a few seconds of guest time at a CADR's speed; it is done once.

## The game clock

Each frame draws the view, then runs the tics that have passed by the
clock since the last frame, at Doom's 35 a second, each with the keys
held now. At most 8 tics run a frame; a longer frame loses the rest, so
a very slow frame slows the game rather than making it jump.

The clock is `time:microsecond-time`. The webcadr emulator gives it two
behaviours (webcadr `design.md` sections 8.1 and 8.2):

* **Interactive** (the web page, and `lm --interactive`): the
  microsecond clock follows host monotonic time, and so does the 60 Hz
  tick. The game then keeps Doom's pace in real time, whatever a frame
  costs.
* **Deterministic** (`lm`'s default, so `run-on-lispm` and
  `check-play`): it advances 1 microsecond per macroinstruction and per
  read. Tics then follow the macroinstructions run, not time, which
  keeps headless runs repeatable: a key held for N boundaries is N
  microseconds of game time, however many frames are drawn in it.

The page runs the emulator as fast as the host allows (no throttle), so
the real CADR speed it reaches varies with the host. Nothing else gives
the guest host time finer than seconds (the Chaosnet TIME server
answers in seconds since 1900).

## What it costs

Microinstructions, measured as `README.md` says (the difference between
runs with and without the work):

| | Microinstructions |
| --- | --- |
| a tic walking east from the start through the start room | 35 100 |
| a tic walking into the start room's north wall (mostly blocked) | 25 300 |
| a frame of the start view (`doom-frames`; the renderer is unchanged) | 2 467 000 |

Stage 2b measured that frame at 2 414 000 with the same renderer; the
difference has not been traced. A tic is about 1.5% of a frame. At ten
times a CADR a frame takes about 45 ms, 1.6 tics, so movement adds
about 2%; at a CADR's speed a frame takes 0.45 s, the 8-tic cap
applies (0.28 million, 11%) and the game runs at about half Doom's pace.

Loading E1M1 takes 1 927 000 macroinstructions (stage 2's 74 kilobyte
map file took 1 232 000); the linedefs and blockmap make the file 111
kilobytes.

## Checks

`tools/check-play` (README.md) plays seven key scripts. The last run:

| Check | Player ended at | |
| --- | --- | --- |
| walk: W, A, W from the start | (54, 284) | |
| wall: W from (-416, 256) facing north | (-416, 432) | stopped by the wall at y = 448 (16 units of radius); stepped up onto a 16-unit ledge on the way |
| closed: W from (496, 712) facing the door at x = 544 | (528, 712) | stopped by the closed door |
| open: E, then wait, from there | (496, 712) | the door's ceiling up at -12 |
| door: E, wait, W | (622, 712) | through the door into the room beyond |
| fight: F held 6 million boundaries from (560, 240) facing 27 degrees | (523, 234) | a zombieman dead (40 bullets left); the player, shot, at 74 health |
| hurt: stand 10 million boundaries there | (477, 227) | the zombiemen woke, came and shot: 35 health left after 344 tics |

A frame takes more than the 8 tics a frame may run, so in these
deterministic runs the game goes at about half the clock's pace; the
scripts hold keys long enough for that.