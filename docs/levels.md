# Levels: from a WAD to a wireframe view

## Freedoom

The levels are Freedoom's, under its BSD-3-Clause licence (the text is
at the end of `NOTICE`). The WAD is not in this repository; fetch it into
its own directory (it is untrusted data):

| | |
| --- | --- |
| Release | Freedoom 0.13.0 (2024-01-29) |
| URL | https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip |
| SHA-256 of the zip | `3f9b264f3e3ce503b4fb7f6bdcb1f419d93c7b546f4df3e874dd878db9688f59` (matches the release's `freedoom-0.13.0-CHECKSUM`) |
| SHA-256 of `freedoom1.wad` | `7323bcc168c5a45ff10749b339960e98314740a734c30d4b9f3337001f9e703d` |
| Licence | `COPYING.txt` in the zip |

```sh
mkdir -p /Volumes/Optaine/lispm/doom/freedoom && cd /Volumes/Optaine/lispm/doom/freedoom
curl -LO https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip
shasum -a 256 freedoom-0.13.0.zip
unzip freedoom-0.13.0.zip
```

## Converting a map

```sh
F=/Volumes/Optaine/lispm/doom/freedoom/freedoom-0.13.0
tools/wad2map --notice $F/COPYING.txt $F/freedoom1.wad E1M1 /Volumes/Optaine/lispm/doom/maps/e1m1.map
ruby test/wad_test.rb
```

`tools/wad.rb` reads the WAD directory, the eight lumps after the map
marker (THINGS, LINEDEFS, SIDEDEFS, VERTEXES, SEGS, SSECTORS, NODES,
SECTORS; the record layouts of linuxdoom-1.10 `doomdata.h`) and the
BLOCKMAP after REJECT, and writes
a map file: Freedoom's licence as comment lines, then each table below
as a line `*NAME* count` and its numbers, three characters `0`..`o` a
number (six bits each of the number plus 2^17), 64 to a line, and last
`*CHECKSUM*`, the sum of all the numbers modulo 2^17. The guest's
`doom-load` reads it with `:line-in`, decodes it in compiled code,
checks the sum and only then replaces the loaded map; it reports the sum,
which `wad2map` prints as its checksum. Everything is checked before use, as the WAD is untrusted: the
directory and every lump lie inside the file, lump sizes are whole records, every seg, linedef, sidedef, sector
and subsector reference is in range, every linedef has a right side, the blockmap's grid fits its lump (at most 256 cells each way) and each of its lists ends inside the lump and names only linedefs of the map, every subsector has segs, a node's
child node comes before it (so the renderer's descent always ends), the
node tree is at most 128 deep (the descent is recursive; Freedoom's
maps are 19 to 43), and the map is less than 16384 units across (see below). A map that fails a
check is refused with the reason.

What the guest gets, per table:

| Table | Per | Contents |
| --- | --- | --- |
| `*vertex-x*`, `*vertex-y*` | vertex | map coordinates |
| `*seg-v1*`, `*seg-v2*` | seg | vertexes |
| `*seg-front*`, `*seg-back*` | seg | sector on the seg's side, and on the other side if the linedef is two-sided, else -1 (as `P_LoadSegs`) |
| `*seg-ends*` | seg | bit 0: the first vertex is an end of the linedef; bit 1: the second |
| `*ssector-first*`, `*ssector-count*` | subsector | its segs |
| `*node-x*`, `-y`, `-dx`, `-dy` | node | partition line |
| `*node-bbox*` | node | 8: the right child's box (top, bottom, left, right), then the left's |
| `*node-child*` | node | 2: right, left; a node index, or `(- -1 subsector)` |
| `*sector-floor*`, `*sector-ceiling*` | sector | heights |
| `*sector-tag*` | sector | tag, for the lines that move tagged sectors |
| `*line-v1*`, `*line-v2*` | linedef | vertexes |
| `*line-flags*`, `*line-special*`, `*line-tag*` | linedef | as in the WAD (flag 1 blocks the player, 4 two-sided) |
| `*line-front*`, `*line-back*` | linedef | the right side's sector, and the left side's or -1 (`P_LoadLineDefs`: the left side counts whatever the two-sided flag says) |
| `*blockmap*` | | the BLOCKMAP as 16-bit words: origin x and y, columns, rows, a list start per 128-unit cell (row by row from the bottom left), and the lists of linedefs each ended by -1; lists keep the linedef 0 node builders put first, which Doom reads too |
| `*bsp-root*` | | the last node, or -1 (subsector 0) for a map without nodes |
| `*player-start*` | | `(x y degrees)` of the last player 1 start |

Freedoom 0.13.0 E1M1: 1196 vertexes, 2057 segs, 682 subsectors, 681
nodes, 182 sectors; x from -704 to 3248, y from -1064 to 2336 (3952 by
3400 units); player 1 starts at (-416, 256) facing east; 1175 linedefs
and a blockmap of 32 by 27 cells (3764 words). The data file is
111 148 bytes, checksum 16011082. E1M2 to E1M9 convert too (96 to 360
kilobytes).

### Loading

Loading E1M1, net of loading a tiny map (equal-length forms):

| Format | Macroinstructions | Microinstructions | At 1x / 10x |
| --- | --- | --- | --- |
| one `(setq *t* (fillarray (make-array n) '(...)))` per table, read by `load` | 19 550 000 | 493 000 000 | 89 s / 8.9 s |
| the map file, `:line-in` and compiled decoding | 1 232 000 | 38 700 000 | 7.0 s / 0.7 s |

The Lisp reader costs about 1100 macroinstructions a number, which is
why the map file is not Lisp.

## The renderer

`lisp/render.lisp` translates the front end of linuxdoom-1.10's renderer:

| Doom (linuxdoom-1.10) | Here | |
| --- | --- | --- |
| `R_RenderBSPNode` (r_bsp.c) | `render-bsp-node` | as is: near child first, far child if its box may show |
| `R_PointOnSide` (r_main.c) | `point-on-side` | as is, in map units |
| `R_CheckBBox`, `checkcoord` (r_bsp.c) | `check-bbox` | same corners; columns by projection instead of view angles |
| `R_Subsector` (r_bsp.c) | the subsector case of `render-bsp-node` | segs only (no planes, no sprites) |
| `R_AddLine` (r_bsp.c) | `add-line` | same cases: solid wall, closed door, window, invisible line |
| `R_ClipSolidWallSegment`, `R_ClipPassWallSegment` (r_bsp.c) | the same names | the `solidsegs` list as two arrays |
| `R_StoreWallRange` (r_segs.c) | `store-wall-range` | edges instead of textured columns |
| `R_PointInSubsector` (r_main.c) | `point-sector` | for the eye's floor |
| `VIEWHEIGHT` (p_local.h) | `*eye-height*` | 41 |

What differs:

* **Projection.** Doom turns each seg end into a view angle
  (`R_PointToAngle`, `viewangletox`) with 16.16 fixed point. Here a point
  is translated to the viewer and rotated with sines scaled by 2^10 (a
  table of 4096 angles made at setup), all in map units; the converter
  keeps maps under 16384 units across so the rotation stays in fixnums.
  A seg that faces away is culled first, in map space, by the side of it
  the viewer stands on (Doom culls it by its angle span). Lines are then
  clipped in view space to a near plane 4 units ahead and to the two
  edges of the 90 degree view (`project-line`), and only then projected
  to columns, so every column is on screen and the clipping products
  small: an end moves along its line by at most the line's length L, so
  they stay under 2L^2, a fixnum for lines under about 2900 units (a
  long box edge near the root can pass that: correct, slower). Rows can
  still fall off screen and are clipped when drawn. For a node's box, an end clipped by the near plane counts
  as off its screen edge, and a box edge wholly inside the near plane
  counts as visible unless clearly behind, so the box check errs towards
  drawing.
* **Drawing.** A one-sided wall gets its top and bottom edges and, at
  the ends of its linedef, its vertical edges. A two-sided line gets an
  edge at each floor or ceiling height that changes across it: the near
  sector's height always, the far one's where it closes off part of the
  opening (an upper or lower wall), with vertical edges for those parts.
  A projected wall edge is straight, so each visible column range gets
  one `%draw-line` per edge, from rows computed at its ends; lines are
  clipped to the view's rows in Lisp.
* **Not done.** No floor and ceiling clipping (Doom's `floorclip` and
  `ceilingclip`): edges behind a window are drawn over its upper and
  lower walls. Doom clips column by column as it fills them; here an
  edge is one `%draw-line`, and clipping it against per-column limits
  means stepping along it in Lisp, column by column. An estimate, not a
  measurement: a compiled step costs of the order of 100
  microinstructions, and the start view's 324 edges run tens to hundreds
  of columns each, so that adds one to a few million a frame, as much as
  the whole frame costs now. Sampling only some columns
  costs less but cuts edges in the wrong places. So it is left out
  until a cheaper form turns up. No floors, ceilings, sprites, lighting
  or textures (a line whose sectors differ only in those is not drawn).
* **Aspect.** The view is 512 by 320 (Doom's 320 by 200 times 1.6), with
  Doom's 90 degree field of view; heights are scaled by 1.2 more, as
  Doom's pixels were 1.2 times taller than wide on a 4:3 monitor.

### Views

From player 1's start in E1M1 (`(doom-show FORWARD TURN)`), in
`$DOOM_SCRATCH/shots/` (not committed):

| View | Lines drawn | Picture |
| --- | --- | --- |
| start, facing east (`v0.png`) | 280 | the start room's opening and the pillared hall beyond |
| turned 90 degrees left (`v1.png`) | 57 | the start room's north wall: panels and ledges |
| turned 90 degrees right (`v2.png`) | 56 | its south wall, the mirror image |
| 384 units ahead (`v3.png`) | 219 | the raised floor and pillars of the hall |

### Cost of a frame

The start view, `(doom-frames 10)` against `(doom-frames 00)` (same keys
typed), per frame, measured as `README.md` says. Each step keeps the
ones before it; every step draws the same 280 lines, pixel for pixel.

| Step | Microinstructions | Saved |
| --- | --- | --- |
| stage 2a's renderer | 3 324 000 | |
| a wall's rows found once per column range (`range-rows`), not twice per edge with three divides each (`column-y`) | 2 875 000 | 449 000 |
| segs facing away culled in map space before rotating; lines clipped to the view's edges before projecting | 2 702 000 | 172 000 |
| each vertex rotated once a frame (a cache; dropped again, it gained nothing once back faces are culled first) | 2 707 000 | -5 000 |
| `point-on-side` a macro | 2 701 000 | 6 000 |
| the walk stops when the screen is full; the subsector loop inside `render-bsp-node` | 2 715 000 | -14 000 |
| `project-line`'s common case (a line wholly in view) without clipping; `draw-clipped-line` swaps ends instead of calling itself | 2 623 000 | 92 000 |
| macros for `find-post` and `project-line`'s common case; the box check in one function; one shift per rotated coordinate; two-sided lines with nothing to draw culled before projecting | 2 474 000 | 149 000 |
| shifts for the box check's small products; lines wholly inside the rows drawn without a call | 2 418 000 | 56 000 |
| box mode: a near-cut end kept out of the off-screen test (a review fix; no change on this view) | 2 414 000 | 4 000 |

So the frame went from 3.32 to 2.41 million microinstructions: 2.3
frames a second on a CADR, 23 at ten times a CADR. The view does not
always fill the screen, so the early stop gains nothing on the start
view; it pays when a wall fills the view.

Where it goes, from the same kind of runs with parts of the frame
removed (stage 2a's renderer; the shares are similar now): clearing and
showing the buffer 0.26 million, the 280 lines about 0.3 million, the
rest is the walk. Counting calls on the start view: 203 nodes, 116 box
checks, 280 segs offered to `add-line`, of which 122 face away, 158 are
projected and 113 reach the solid-wall lists; 102 wall ranges, 324 edges.
The cost is spread over that work rather than held in one place: a
CADR pays roughly 20 to 30 microinstructions a macroinstruction here,
and each step of the walk is tens of macroinstructions of array
references, multiplies, divides and calls. Getting under 2 million
would take fewer steps, not cheaper ones: for instance a coarser walk
that skips subsectors whose segs all face away, or precomputed per-seg
data that saves the vertex lookups.
