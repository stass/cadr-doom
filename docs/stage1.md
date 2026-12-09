# Stage 1: speed and input on System 100

What `lisp/speed.lisp` and `lisp/input.lisp` found on the emulated CADR
(webcadr `lm`, System 100.0, microcode 323), and what it means for a
wireframe renderer.

## Two clocks

The emulator's guest clock is deterministic: `time:microsecond-time`
advances 1 us per macroinstruction (and per clock read). It counts
macroinstructions, not time. A microcoded instruction counts once however
much work it does: `bitblt`, `sys:%draw-line`, bignum and flonum
arithmetic all run in microcode, so a bignum multiply loop and a fixnum
one both show 20 macroinstructions an iteration.

The cost that matters on a CADR is microinstructions. A CADR ran at most
5.56 million a second (180 ns nominal microcycle; webcadr's
`web/speed.ts` and `profiles/100/evidence/cycle-time.md`; long cycles
and memory waits made it slower). The webcadr page reports its speed as
a multiple of that rate. Microinstructions are measured from lm's `steps`:
`(speed-run MODE 5)`, compiled, looks up one workload function and calls
it five times, then the form halts; each mode's step count minus mode
10's (an empty workload) over the repeats is the cost. Every run types
the same keys and pays the same dispatch, so the runs agree up to the
workload. The deltas include the 60 Hz clock and other processes' share
of the time, as a real frame would. Macroinstruction counts come from the
guest's own report (`speed-report`).

## Arithmetic

Per loop iteration, net of the empty loop (72 microinstructions,
4 macroinstructions):

| Loop body | Macroinstructions | Microinstructions |
| --- | --- | --- |
| DDA step: two adds, two shifts, a three-way `logxor` | 16 | 271 |
| 2D rotation, fixnum, sin and cos scaled by 2^10 (4 multiplies) | 16 | 436 |
| the same scaled by 2^16: every product a bignum | 16 | 1181 |
| the same with `sys:%multiply-fractions`, scale 2^23 | 16 | 376 |
| the same in small flonums | 12 | 556 |
| the same in flonums (each result conses) | 12 | 812 |
| `(truncate 1000000 37)` | 4 | 117 |

Facts the report recorded:

* Fixnums are 25-bit two's complement: `most-positive-fixnum` is
  16777215 (2^24 - 1). `(* 4096 4096)` is already a bignum.
* An overflowing product silently becomes a bignum: correct, about 2.7
  times slower per transform, and it conses (garbage collection later).
* `sys:%24-bit-times` wraps: `(%24-bit-times 4096 4096)` is 0.
* `(sys:%multiply-fractions 1500 5931642)` is 265, that is the product
  shifted right 25 bits (a fixnum read as a fraction of 2^25). With sin
  and cos scaled by 2^23 the result is a quarter of the rotated value;
  2^24 is already out of fixnum range.
  This is one data point; confirm the rounding before relying on it.
* Small flonums (`(small-float x)`, printed `1500.0s0`) are immediate
  and do not cons, but they are slower than fixnums and have about 17
  bits of mantissa.

So: keep coordinates and products inside 25 bits. Doom's 16.16 fixed
point does not fit. Doom map coordinates are 16-bit (+-32768 units);
times a 2^8 fraction they stay below 2^24, so translate to view space
first (smaller values), then rotate with a 2^8 to 2^10 scale for sin,
cos and slopes, or use `%multiply-fractions` for full precision at a
slightly lower cost. The WAD converter stage should report the largest
coordinates the Freedoom levels use.

## Drawing

Lines (microinstructions per line, 100 lines each, XOR onto the Listener):

| Line | Microinstructions |
| --- | --- |
| `sys:%draw-line` inside `tv:prepare-sheet`, 10 px | 561 |
| `sys:%draw-line`, 100 px | 2230 |
| `sys:%draw-line`, 400 px | 7801 |
| `(send window :draw-line ...)`, 100 px | 5552 |

(Each figure includes its share of the measuring loop.) `%draw-line`
costs about 375 plus 18.6 per pixel of the longer axis. The
`:draw-line` message adds about 3300 a line (method call, clipping,
preparing the sheet each time), so draw a frame's lines with
`%draw-line` inside one `tv:prepare-sheet` and clip them in Lisp. Every
line costs about 17 macroinstructions with `%draw-line` and 126 with
`:draw-line`, whatever its length.

The offscreen buffer is a `tv:window` that is never exposed, made with
`:save-bits t :deexposed-typeout-action :permit`: output to it goes to
its bit array (`tv:sheet-bit-array`), which `%draw-line` draws into.
Its bit array is 768 pixels wide (the screen's width) whatever the
window's width. Clearing it is `bitblt` with `tv:alu-andca` from itself
to itself; showing it is `(send window :bitblt tv:alu-seta w h array 0 0
x y)`. For a 512 by 320 view:

| Step | Microinstructions | Macroinstructions |
| --- | --- | --- |
| clear the buffer | 74 000 | 17 |
| blit it to the Listener | 154 000 | 188 |

The bitblt costs scale with the area: the Listener's whole inside
(764 by 923) is about 4.3 times that, roughly 1 million for clear plus
blit, a fifth of a second on a CADR. A smaller view pays.

## A model frame

`frame` clears the 512 by 320 buffer, rotates 150 vertices, near-clips
and projects 150 segments (up to two clip divides and six projection
divides each), draws 400 lines 10 to 150 pixels long into the buffer and
blits it:

| Part | Microinstructions | Macroinstructions |
| --- | --- | --- |
| transform and project | 436 000 | 17 900 |
| 400 lines | 812 000 | 8 100 |
| clear and blit | 228 000 | 200 |
| whole frame | 1 490 000 | 26 500 |

The frame pieces read their arrays from special variables; a renderer
that binds them to locals saves a little.

At 5.56 million microinstructions a second that is 3.7 frames a second
on a real CADR (at best) and about 37 at ten times a CADR, the page's
speed. The guest clock (1 us per macroinstruction) would claim 37 frames
a second at 1x; it is not a measure of speed. The compiled arithmetic
loops here run 17 to 25 microinstructions per macroinstruction (a real
CADR: roughly 220 000 to 330 000 macroinstructions a second, so the
guest clock runs 3 to 5 times fast); the frame, with its line drawing
and bitblt in microcode, runs 56 (about 100 000 a second, so the guest
clock runs about 10 times fast).

The host: native `lm` runs about 0.3 million macroinstructions (9 to 12
million microinstructions) a second, about 1.6 to 2 times a CADR; the
page with its compiled microload is faster.

## Input

`lisp/input.lisp` polled once per 60th of a second while the event log
held W down for 2 million boundaries, then tapped A:

```
CHAR 141 3 ...            the Return left over from typing the form
CHAR 119 98 231247142     W pressed: one #/w in the input buffer
KEY-W DOWN 98 231248803   (tv:key-state #/w) true from the same poll
KEY-W UP 220 233246572    and false once W is released, 122 polls later
CHAR 97 283 234278141     the tap of A: one #/a
```

* `(send terminal-io :tyi-no-hang)` returns the next character or NIL
  without waiting.
* Holding a key gives one character: System 100 does not auto-repeat.
  `(tv:key-state #/w)` (the unshifted character of the key) is true
  while the key is down, from the first poll after the press to the
  first after the release. A game polls `tv:key-state` for each control
  every frame and drains the input buffer with `:tyi-no-hang` (or
  `:clear-input`) so it never fills; drain it once at start too, as the
  Listener leaves the Return of the form that started the game.
* The webcadr page drops browser auto-repeat and passes only the
  physical press and release (`web/input.ts:133`,
  `if (!event.repeat) this.keyboard.press(...)`, and the comment at
  `web/input.ts:105`; the text-entry path does the same at
  `web/input.ts:416`). So a held browser key is one press until it is
  let go, which is what `tv:key-state` needs.
* The page's key map (`web/keymap.ts:107`, `DEFAULT_KEY_MAP`) has no
  entries for the browser's arrow keys, so a game on the page should use
  letter keys (W A S D and the like) and Space. On macOS a key held
  while Command goes down is released by the page (`web/input.ts:108`),
  which a game sees as a release.
