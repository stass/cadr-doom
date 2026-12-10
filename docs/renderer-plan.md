# Renderer plan: a cheaper frame

The start view of E1M1 with its things and the pistol costs 4 532 000
microinstructions a frame, 12.3 frames a second at 10 times a CADR. The
aim is 15 frames a second there, 3 700 000 a frame. This note says where
a frame goes, what each idea tried is worth, and in which order to build
the ones that pay.

In short: the renderer has the first three steps of the plan (the walk,
things on the view, the lean loop in `store-wall-range`), which take a
frame from 5 006 000 to 4 532 000 and draw the same views pixel for
pixel. Three more are estimated to bring a frame to about 4.15 million
(13.4 frames a second). No change that keeps the picture was found for
the rest: 15 frames a second needs a smaller view or wider columns,
which is a decision about the picture and is set out at the end.

## How the numbers were taken

As `README.md` says: the same form run for 10 frames and for none, each
ending in `(sys:%halt)` with the same keys typed, and the difference in
`lm`'s `steps` divided by 10. Two rules matter beyond that.

* A key typed takes 20 000 boundaries, so two runs compare only when
  their typed text has the same length. Micro-benchmarks therefore live
  in one file and are chosen by a two-digit argument, `(bench-run 07)`
  against `(bench-run 00)`; each body runs 100 000 times.
* The who-line's clock under the view changes between runs. Screens are
  compared over the view's rows only.

The same tree measured twice gave 4 940 821 and 4 939 059, so a
difference of a few thousand on the start view is noise. Two views that
face a wall (the start position turned 90 and 180 degrees) cost 1 734 000
and 1 786 000 a frame, and there 10 frames are too few: three prototypes
measured alone at 90 degrees gave -37 000, -118 000 and +31 000, and
together +31 000, while the macroinstruction count fell by 10 000. Ten
such frames last 0.6 s of machine time, and something the system does
about once a second (the who-line is the likely one) falls inside one
run's frames and outside another's. Measure cheap views over 40 frames or
more.

Steps 1 to 3 were measured over 40 frames with the frames inside
`without-interrupts`, `(without-interrupts (doom-view-frames 40 t))`
against the same with 0, so that no other process runs among them. That
way the start view before the steps costs 5 006 000 (218 900
macroinstructions); the figures in "Where a frame goes" and "What was
tried", taken the first way, start from 4 940 000.

## Where a frame goes

The start view, things and pistol on, 256 columns and 288 rows, on the
renderer before steps 1 to 3 (the profile the plan was made from):

| Part | Microinstructions |
| --- | --- |
| whole frame (218 000 macroinstructions, 22.7 microinstructions each) | 4 940 000 |
| clearing the buffer and the clip arrays | 124 000 |
| `clear-sprites`: listing each thing in its subsector | 127 000 |
| the BSP walk: 116 nodes, 116 box checks, 87 subsectors, 280 segs | about 1 400 000 |
| `add-sprites` and `project-sprite`, during the walk | about 290 000 |
| `store-wall-range`: 96 calls, 1 117 column visits | about 2 530 000 |
| `draw-sprites` | 219 000 |
| `draw-weapon` | 110 000 |
| `show-view` | 113 000 |

The walk, `store-wall-range` and the things projected come from the
profile on the `perf` branch (each stubbed out in turn, calls counted);
the other rows from running that part alone 10 times on this tree.
`render-view` as a whole is 4 542 000. The rows add up to 4 913 000.

### What an operation costs

Each line is a whole form in a compiled loop, store included; a push or
a pop of a local is about 10.

| Form | Microinstructions | Macroinstructions |
| --- | --- | --- |
| `(setq s x)` | 20.5 | 2 |
| `(setq s *v*)`, `(setq *v* x)` | 29.5, 32.5 | 2 |
| `(setq s (+ x y))`, `(- x y)` | 41.5 | 3 |
| `(setq s (1+ s))` | 25.0 | 1 |
| `(setq s (* x y))`; with a bignum product | 77.5; 129 | 3 |
| `(setq s (// x y))` | 84.5 | 3 |
| `(setq s (truncate x y))` | 118.5 | 4 |
| `(setq s (// big y))` | 341 | 4 |
| `(setq s (ash x -10))` | 70.5 | 4 |
| `(setq s (aref a i))`, `art-q`; `art-16b`; the array in a special | 65.5; 67.5; 74.5 | 4 |
| `(aset x a i)`, `art-q`; `art-16b` | 61.5; 68.5 | 4 |
| `(if (< x y) ...)` not taken; `(if (minusp x) ...)` | 41.5; 39.5 | 3 |
| `(setq s (logand x 1023))`; `(ldb ...)`; `(abs x)`; `(max x y)` | 48.5; 56.5; 41.5; 56.5 | 3 to 4 |
| a call and return, no arguments; 2; 5 | 141.5; 153.5; 181.5 | 3; 5; 8 |
| a call that defaults two `&optional` arguments | 216.5 | 4 |
| `(funcall f x y)` | 144.5 | 5 |
| `(multiple-value (s s2) (f x y))` | 452.6 | 10 |
| `(setq s (%24-bit-plus x y))` | 53.0 | 4 |
| `(setq s (%p-contents-offset a i))`, `(%p-store-contents-offset x a i)` | 51.0 | 4 |
| `copy-array-portion`, 12 elements, `art-q`; `art-string` | 389; 485 | 7 |
| `%string-equal`, 12 characters; `%string-search-char`, 12 | 492; 250 | 6; 5 |
| `copy-array-contents`, 258 characters | 8 080 | 3 |
| `%blt` of 12 words, with two `aloc` | 219 | 9 |

What follows from it:

* The fixnum path of generic arithmetic is already the cheap one.
  `%24-bit-plus` is a MISC instruction with two pushes and costs more
  than `+`. There are no fixnum declarations to give.
* `//` and `truncate` give the same quotient for integers, and `//` is
  34 cheaper: `truncate` with one value compiles to the MISC instruction
  `INTERNAL-FLOOR-1` behind an extra push.
* `ash` is a MISC instruction behind a pushed constant: 50 for the shift.
  A column that shifts two to four row sums spends 100 to 200 on it.
* `aref` and `aset` on a one-dimensional array compile to `AR-1` and
  `AS-1` behind their pushes. The element type does not matter. System
  100's compiler has no array registers; the microcode's `AR-1-CACHED-1`
  and `AR-1-CACHED-2` halt the machine on microcode 323. Reading through
  `%p-contents-offset` saves 14 and loses the bounds check: not worth it.
* A special variable costs 9 more to read and 12 more to write than a
  local. That is not where the time goes.
* A call is 120 plus 10 an argument. Multiple values cost 300 more, which
  is why second results go through a special. `(x 0)` in a `let` is one
  `SET-ZERO`.
* The microcoded array operations cost 26 to 40 an element plus 100 to
  150 to start. They beat a Lisp loop (130 an element for a store) but
  are not free.
* Nothing in the common path conses. A bignum appears only for an edge
  far off the view.

So there is no expensive operation to replace. A frame is 218 000
macroinstructions of about the same cost, and it gets cheaper only by
running fewer of them.

### `store-wall-range`

A frame makes 96 calls: 31 for solid segs over 256 columns, 65 for
two-sided segs over 861. By size: 8 calls of one column, 40 of 2 to 4,
25 of 5 to 16, 21 of 17 to 64, 2 longer. 17 calls (195 columns) have a
steep edge.

A column of a solid seg takes 44 macroinstructions when nothing changes
(two clip reads, two shifts, two comparisons and a run test for each
edge, three additions, the loop test); a two-sided seg's takes 60 to 84.
The columns are about 1.4 million of the 2.53. Drawing (`%draw-line`,
`%draw-rectangle`) is 385 000. The rest, about 7 000 a call, is setup:
`edge-rows` two to four times (a call, three divides and three multiplies
each, about 1 300), 46 locals, the sectors' heights, the posts at a
linedef's ends.

In 71 of the 96 calls (803 of the 1 117 columns) every column takes the
same decisions: each edge is open in all of them or closed in all of
them. That is what the lean loop below uses.

### The walk

`render-bsp-node` runs 203 times: 116 nodes and 87 subsectors. Counted
from the compiled code and the table above, a node's own work
(`point-on-side`, the child lookups, the call) is about 1 300;
`check-bbox` about 4 500 (twelve array reads, eight multiplies, two
divides, some twenty comparisons, and `project-clipped` with five
arguments for a box not wholly in view); a seg that faces away about
800, mostly the call to `add-line`; a seg projected and clipped about
3 300. That is 0.5 million for the boxes, 0.6 for the segs and 0.25 for
the nodes and subsectors. 30 of the 116 box checks cull a subtree.

## What was tried

Measured on the start view; each kept the view pixel for pixel.

| Change | A frame | Saved |
| --- | --- | --- |
| before these changes | 4 939 000 | |
| the walk: back child by iteration, `add-line` open coded behind the back-face test, `//` for `truncate` | 4 777 000 | 162 000 |
| and `check-bbox` picking its corners by comparing | 4 684 000 | 255 000 |
| things: a thing wholly behind one solid range skipped; clips copied by `copy-array-portion` | 4 744 000 | 195 000 |
| the copy alone | 4 899 000 | 40 000 |
| `store-wall-range`: the lean loop | 4 768 000 | 171 000 |
| the same, as a scan of the whole range first and then the work | 4 879 000 | 60 000 |
| the same, by a tag a column and `%string-equal` | 5 091 000 | -152 000 |
| walk, things and lean loop together | 4 363 000 | 576 000 |

The combination was also run turned 90 and 180 degrees: the same
pictures, and frame costs within the noise described above.

Tried or worked out, and not worth building:

* **Tags on columns.** A string holds a tag a column; a run of equal
  tags was last written by one call as straight lines, so comparing at
  the range's two ends decides every column. It saves the scan and loses
  to the two string operations a call (about 1 000) and to ranges that
  cross runs.
* **Clip arrays as lists of spans.** Counting runs of columns last
  written by the same call gives 131 visits of a run against 1 117 of a
  column, 101 of them uniform. But each two-sided call would edit two
  sorted lists (as `clip-solid-wall-segment` edits `solidsegs`, 100 to
  200 macroinstructions each), the 286 columns in runs that are not
  uniform still go column by column, and the things read clips a column.
  The gain worked out to a quarter of a million at most, for the
  renderer's central structure rewritten.
* **A mask bitmap and `bitblt`** in place of clip arithmetic: closing
  the rows above a sloping edge is still one rectangle a column, and an
  edge cut by the mask is not the line the column loop draws.
* **A table of what a subsector can see** (Doom's REJECT, or one made by
  the converter). The box check is conservative, so today's walk reaches
  subsectors that cannot be seen and draws their things where a sprite
  reaches past the wall. Culling them changes those pictures. Freedoom's
  E1M1 would also need the table built: a conservative one is a tool of
  its own.
* **Dropping segs that never draw.** 131 of E1M1's 2 057 segs have the
  same heights on both sides: 6%.
* **Keeping each vertex's view position for the frame.** A hit saves
  about 320 and a miss costs 200; at half hits that is 20 000 a frame.
* **Reusing the last frame.** A viewer standing still could keep the
  walls and redraw the things, but the things' clips are taken during
  the walk. Nothing is gained while moving.

## The plan

Each step is one change with one check. The check is the same for all
six: `doom-view-frames` at the start and at four more views of E1M1 (two
turned on the spot, two elsewhere on the map, one of them with a door
open), the view's rows compared pixel for pixel with the tree before the
step; then `tools/check-play`. The gain is measured as above, cheap views
over 40 frames.

Steps 1 to 3 are in the renderer; their sections say what it does.

### 1. The walk (built)

`render-bsp-node` loops into the back child instead of calling itself,
and `add-line` is a macro its subsector loop holds, with the back-face
test first, so a seg facing away costs no call. `check-bbox` reads the
box's four sides once and picks the two corners by comparing the viewer
with them, eight cases and the viewer inside, in place of Doom's
`checkcoord` table; the nine cases were checked against the table one
by one. `render.lisp` divides with `//` wherever its operands are
integers, which is everywhere but `doom-place`'s turn.

Measured: 223 000 (5 006 000 to 4 783 000), 3 500 macroinstructions.

### 2. Things on the view (built)

`project-sprite` skips a thing whose columns one solid range already
covers (`find-post` at its first column): it would have been listed and
then drawn nothing. The columns' clips are copied by two
`copy-array-portion` calls as they stand, and `draw-vissprite` adds and
takes the 1. Skipped things do not count against the 64 vissprites or
the clip pool, so a view that reaches a limit shows things Doom would
drop (`docs/play.md` says so).

Measured: 176 000 (to 4 607 000), 7 500 macroinstructions.

### 3. The lean loop in `store-wall-range` (built)

When no edge of the call is steep and the range has two columns or more,
the first column's decisions are taken as the range's: each line is open
(its row strictly between the clips), or the ceiling's line is at or
above the ceiling clip, or the floor's at or below the floor clip. Any
other state goes to the column loop. From the lines' rows at the two
ends of the range this gives four bounds: the least and greatest row of
the open lines, the greatest row of a ceiling line above, the least row
of a floor line below. With an upper or lower wall the lines must also
keep their order at both ends by a whole row, so that the new clips are
the plain ones.

Then a column is: read its two clips, test them against the bounds,
write the new clips from the running row sums, step on. That is 14
macroinstructions for a solid seg and 32 for a two-sided one, against 44
and 60. If every column passes, each open edge is drawn as one line from
the first column to the last, as the column loop would have drawn it.
The first column that fails hands over to the column loop: the row sums
are stepped on to it and each open edge's run is marked as begun at the
first column. The column loop then finishes the range, so the result is
the column loop's by construction. Nothing is kept between calls.

Measured: 75 000 (to 4 532 000), 10 700 macroinstructions; the
prototype, measured alone the first way, gave 171 000. (In the
scan-first variant 54 of the 96 calls and 717 of the 1 117 columns took
the fast way.) The order conditions for upper and lower walls and the
hand-over are the delicate parts: `window-columns` and the lean loop's
entry conditions change together.

Steps 1 to 3 together: 4 532 000, 474 000 less, 12.3 frames a second.
Each step drew the six views of the check (the start, turned 90 and 180
degrees, the fight's view, and in front of the first door closed and
open) as the tree before it, and the same hash of the view at 109 views
(nine places, every 30 degrees).

### 4. Thing lists kept between frames

`clear-sprites` walks every thing each frame, 127 000. Keep each
subsector's list as Doom keeps a sector's: a thing is unlinked and
linked when it moves to another subsector, is spawned or is removed
(`lisp/things.lisp`), with a second link array so unlinking is one step.
The walk reads the lists as it does now.

Estimated: 110 000. Risk: medium. Every place that sets a thing's
subsector must go through the one function; a thing left on two lists or
none shows at once in `check-play`'s fight.

### 5. Clips in 1024ths of a row

Keep the clip arrays in the row sums' units, so a column compares a sum
with a clip and writes it without shifting. The `perf` branch did this
with two other changes and measured 105 000 for it, but that tree fails
`tools/check-play` ("wall did not quit"). Build this change alone, find
which of the three broke the walk, and take the other two (a steep
edge's rows plotted open coded, 36 000; a thing's runs merged by the
rows that show, 11 000) only if they pass. The lean loop writes clips
too, so it changes with this step.

Estimated: 100 000. Risk: medium. The things read the clips and need the
same units; a bignum row sum must round as a fixnum does.

### 6. A seg's setup, and the box check again

`edge-rows` runs again for every piece `solidsegs` cuts a seg into: keep
a seg's row sums and steps from its first piece. Open code it with
shared temporaries (a compiled function has 64 local slots). In
`check-bbox`, project the two corners in place: a box needs only the two
columns, not the depths, flags and six specials `project-clipped`
returns.

Estimated: 100 000 for the setup, 75 000 for the box. Risk: medium for
the box, which must cull exactly what it culls now (a thing in a
subsector reached today must still be reached).

| After step | A frame | Frames a second at 10 times a CADR |
| --- | --- | --- |
| before step 1 | 5 006 000 | 11.1 |
| 3 (as built) | 4 532 000 | 12.3 |
| 4 | about 4 420 000 | 12.6 |
| 5 | about 4 320 000 | 12.9 |
| 6 | about 4 150 000 | 13.4 |

## Reaching 15

What is left after step 6 is the work itself: about 1.1 million for the
walk, 2.2 for the walls, 0.3 for the things, 0.35 for clearing, showing
and the pistol. Two changes to the picture close the gap. They are
estimated from `docs/play.md`: the step from 384 to 256 columns saved
5 500 a column on the tree of that time (taken here as 4 500 to 5 500),
and a row costs 1 500.

* **Columns of 4 screen pixels.** 192 columns over the same view save
  about 300 000 to 350 000: 3.8 million, 14.6 frames a second, with
  coarser edges.
* **A screen size setting, as Doom has.** At seven eighths (224 columns,
  252 rows) about 200 000: 3.95 million, 14.1 frames a second. At three
  quarters (192 columns, 216 rows) about 400 000: 3.75 million, 14.8.
  The full view stays available.

Either alone falls just short of 15 after step 6; the two together, or
either with a part of the work left above, reach it.

Either is the owner's choice, not a step of this plan.
