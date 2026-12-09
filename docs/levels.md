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

`tools/wad.rb` reads the WAD directory and the eight lumps after the map
marker (THINGS, LINEDEFS, SIDEDEFS, VERTEXES, SEGS, SSECTORS, NODES,
SECTORS; the record layouts of linuxdoom-1.10 `doomdata.h`) and writes
a map file: Freedoom's licence as comment lines, then each table below
as a line `*NAME* count` and its numbers, three characters `0`..`o` a
number (six bits each of the number plus 2^17), 64 to a line, and last
`*CHECKSUM*`, the sum of all the numbers modulo 2^17. The guest's
`doom-load` reads it with `:line-in`, decodes it in compiled code,
checks the sum and only then replaces the loaded map; it reports the sum,
which `wad2map` prints as its checksum. Everything is checked before use, as the WAD is untrusted: the
directory and every lump lie inside the file, lump sizes are whole records, every seg, linedef, sidedef, sector
and subsector reference is in range, every subsector has segs, a node's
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
| `*bsp-root*` | | the last node, or -1 (subsector 0) for a map without nodes |
| `*player-start*` | | `(x y degrees)` of the last player 1 start |

Freedoom 0.13.0 E1M1: 1196 vertexes, 2057 segs, 682 subsectors, 681
nodes, 182 sectors; x from -704 to 3248, y from -1064 to 2336 (3952 by
3400 units); player 1 starts at (-416, 256) facing east. The data file
is 74 296 bytes, checksum 12087177. E1M2 to E1M9 convert too (61 to
234 kilobytes).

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
| `R_CheckBBox`, `checkcoord` (r_bsp.c) | `check-bbox`, `box-edge-visible` | same corners; columns by projection instead of view angles |
| `R_Subsector` (r_bsp.c) | `render-subsector` | segs only (no planes, no sprites) |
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
  The rest is generic arithmetic: a wall the near plane cuts beside the
  viewer projects far off screen, and its interpolation can make a
  bignum, correct but slower. Lines
  are clipped to a near plane 4 units ahead and projected to columns
  (`project-line`); a seg faces away when its ends project in the wrong
  order. For a node's box, an end clipped by the near plane counts as
  off its screen edge, and a box edge wholly inside the near plane counts
  as visible unless clearly behind, so the box check errs towards drawing.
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
  lower walls. No floors, ceilings, sprites, lighting or textures (a line
  whose sectors differ only in those is not drawn).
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

The start view, `(doom-frames 10)` against `(doom-frames 00)` (same
keys typed), per frame: 3 320 000 microinstructions and 126 000
macroinstructions. That includes clearing the buffer and blitting it
(228 000, `docs/stage1.md`) and 280 lines. At 5.56 million
microinstructions a second that is 1.7 frames a second on a CADR and 17
at ten times a CADR. By stage 1's line costs (about 375
plus 18.6 a pixel) the 280 lines are roughly 0.6 million, so about 2.5
million is the walk: node sides, box checks, projecting and clipping
segs. That split is an estimate, not a measurement.
