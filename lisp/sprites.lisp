;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Drawing things, the pistol and the status bar, after lisp/render.lisp
;;; and lisp/things.lisp: (sprites-load file) reads the outline pictures
;;; tools/wad2sprites made from Freedoom's sprites.
;;;
;;; Things are Doom's vissprites (r_things.c). The BSP walk calls
;;; ADD-SPRITES as it reaches each subsector (R_AddSprites), before that
;;; subsector's walls, and each thing standing there takes a copy of the
;;; open rows (*CEILING-CLIP*, *FLOOR-CLIP*) of its columns: what every
;;; nearer wall left open. After the walls, DRAW-SPRITES draws them far
;;; to near, each column inside its copy, so a thing never shows through
;;; a nearer wall. Doom clips a sprite against the drawsegs nearer than
;;; it instead (R_DrawSprite); the copy gives the same answer for a thing
;;; inside its subsector and costs a copy per column.
;;;
;;; A picture is drawn as its mask (black: it hides the lines behind)
;;; and then its outline (white), each a BITBLT per run of columns whose
;;; open rows are the same.

(defvar *scale-count*) (defvar *sprite-type*) (defvar *sprite-figure*) (defvar *sprite-dead*)
(defvar *weapon-figures*) (defvar *image-width*) (defvar *image-height*) (defvar *image-left*)
(defvar *image-top*) (defvar *image-start*) (defvar *image-bits*)
(defvar *st-width*) (defvar *st-height*) (defvar *st-left*) (defvar *st-top*)
(defvar *st-start*) (defvar *st-bits*)

(defconst *sprite-tables*
  '(*scale-count* *sprite-type* *sprite-figure* *sprite-dead* *weapon-figures*
    *image-width* *image-height* *image-left* *image-top* *image-start* *image-bits*
    *st-width* *st-height* *st-left* *st-top* *st-start* *st-bits*))

;;; The status bar's pictures (tools/sprites.rb STATUS_PICTURES), by
;;; index: the bar, the big digits 0 to 9, the percent sign, the small
;;; yellow digits 0 to 9, the grey digits 2 to 7 (STGNUMn is at
;;; *ST-GREY* + n), the arms panel, the face at pain levels 0 to 4, and
;;; dead. The bar is *BAR-WIDTH* by *BAR-HEIGHT* view pixels: Doom's 320
;;; by 32 scaled as the view.
(defconst *st-bar* 0) (defconst *st-big* 1) (defconst *st-percent* 11) (defconst *st-small* 12)
(defconst *st-grey* 20) (defconst *st-arms* 28) (defconst *st-face* 29) (defconst *st-dead-face* 34)
(defconst *status-count* 35)
(defconst *bar-width* 384) (defconst *bar-height* 46)
(defvar *status-image* nil "Per status picture, its outline as a bit array of screen pixels.")

;;; Per image (figure * *SCALE-COUNT* + size): its outline and mask as
;;; bit arrays of screen pixels, each view pixel *PIXEL* square.
(defvar *image-outline* nil)
(defvar *image-mask* nil)
;;; Per thing type below 4096, its figure standing and dead (-1: none).
(defvar *type-figure* nil)
(defvar *type-dead* nil)

;;; The sizes run from 1.2 view pixels a picture pixel down to 0.21
;;; (tools/sprites.rb SCALES); a thing at depth Z appears at scale
;;; 192 / Z (the 384-column grid the pictures are sized for) and takes
;;; the size nearest that: the first whose depth
;;; bound here Z is under.
(defconst *size-depths* '(190 269 382 541 765))

(defun rows-first-p ()
  "True when a bit array takes its row first, (AREF ARRAY ROW COLUMN), as
the screen's does: BITBLT wants the column dimension a multiple of 32."
  (not (= (array-dimension-n 1 (tv:sheet-screen-array tv:main-screen))
          (tv:sheet-width tv:main-screen))))

(defcompiled expand-image (bits start width height rows-first)
  "The bit array of the picture whose WIDTH x HEIGHT rows of bits start at
START in BITS (*IMAGE-BITS* or *ST-BITS*), each pixel *PIXEL*
square; ROWS-FIRST says which subscript comes first (ROWS-FIRST-P)."
  (let* ((words (truncate (+ width 15) 16))
         (columns (* 32 (truncate (+ (* 2 width) 31) 32)))
         (array (make-array (if rows-first (list (* 2 height) columns) (list columns (* 2 height)))
                            ':type 'art-1b)))
    (dotimes (y height)
      (dotimes (x width)
        (unless (zerop (logand (aref bits (+ start (* y words) (ash x -4)))
                               (ash 1 (- 15 (logand x 15)))))
          (let ((h (* 2 x)) (v (* 2 y)))
            (if rows-first
                (progn (aset 1 array v h) (aset 1 array v (1+ h))
                       (aset 1 array (1+ v) h) (aset 1 array (1+ v) (1+ h)))
                (progn (aset 1 array h v) (aset 1 array (1+ h) v)
                       (aset 1 array h (1+ v)) (aset 1 array (1+ h) (1+ v))))))))
    array))

(defconst *max-images* 1024)
(defconst *max-image-area* 1000000 "Picture pixels in all, before doubling.")

(defun check-sprite-tables (tables)
  "Check the sprite file's TABLES (in *SPRITE-TABLES*' order) before any
is used: sizes and counts in bounds, each image's bits following the
last's to the end of *IMAGE-BITS*, and every figure a whole set of
sizes. Signal an error otherwise."
  (let* ((sizes (nth 0 tables)) (types (nth 1 tables)) (figures (nth 2 tables))
         (deads (nth 3 tables)) (weapon (nth 4 tables)) (widths (nth 5 tables))
         (heights (nth 6 tables)) (starts (nth 9 tables)) (bits (nth 10 tables))
         (n (array-length widths)) (scale (1+ (length *size-depths*))))
    (unless (and (= (array-length sizes) 1) (= (aref sizes 0) scale))
      (ferror nil "Sprite file: not ~D sizes" scale))
    (unless (and (<= n *max-images*) (zerop (remainder n scale))
                 (= (array-length heights) n) (= (array-length (nth 7 tables)) n)
                 (= (array-length (nth 8 tables)) n) (= (array-length starts) n))
      (ferror nil "Sprite file: bad image tables"))
    (do ((i 0 (1+ i)) (next 0) (area 0)) ((>= i n)
                                          (unless (= next (array-length bits))
                                            (ferror nil "Sprite file: image bits do not add up")))
      (let ((w (aref widths i)) (h (aref heights i)))
        (unless (and (> w 0) (<= w 512) (> h 0) (<= h 512) (= (aref starts i) next))
          (ferror nil "Sprite file: image ~D out of range" i))
        (setq next (+ next (* 2 h (truncate (+ w 15) 16))) area (+ area (* w h)))
        (if (> area *max-image-area*) (ferror nil "Sprite file: images too large"))))
    (let ((figure-count (truncate n scale)))
      (unless (and (= (array-length figures) (array-length types))
                   (= (array-length deads) (array-length types))
                   (= (array-length weapon) 2)
                   (>= (aref weapon 0) 0) (< (aref weapon 0) figure-count)
                   (>= (aref weapon 1) 0) (< (aref weapon 1) figure-count))
        (ferror nil "Sprite file: bad type or weapon tables"))
      (dotimes (i (array-length types))
        (unless (and (>= (aref types i) 0) (< (aref types i) 4096)
                     (>= (aref figures i) 0) (< (aref figures i) figure-count)
                     (>= (aref deads i) -1) (< (aref deads i) figure-count))
          (ferror nil "Sprite file: type ~D out of range" i)))))
  (check-status-tables (nthcdr 11 tables)))

(defun check-status-tables (tables)
  "Check the status bar's tables (*ST-WIDTH* to *ST-BITS*): a
picture each of *STATUS-COUNT*, the bar *BAR-WIDTH* by *BAR-HEIGHT*, the
others no larger, and each picture's bits following the last's to the
end. Signal an error otherwise."
  (let ((widths (nth 0 tables)) (heights (nth 1 tables)) (starts (nth 4 tables))
        (bits (nth 5 tables)))
    (unless (and (= (array-length widths) *status-count*)
                 (= (array-length heights) *status-count*) (= (array-length (nth 2 tables)) *status-count*)
                 (= (array-length (nth 3 tables)) *status-count*) (= (array-length starts) *status-count*)
                 (= (aref widths *st-bar*) *bar-width*) (= (aref heights *st-bar*) *bar-height*))
      (ferror nil "Sprite file: bad status bar tables"))
    (do ((i 0 (1+ i)) (next 0)) ((>= i *status-count*)
                                 (unless (= next (array-length bits))
                                   (ferror nil "Sprite file: status bar bits do not add up")))
      (let ((w (aref widths i)) (h (aref heights i)))
        (unless (and (> w 0) (<= w *bar-width*) (> h 0) (<= h *bar-height*) (= (aref starts i) next))
          (ferror nil "Sprite file: status picture ~D out of range" i))
        (setq next (+ next (* h (truncate (+ w 15) 16))))))))

(defun sprites-load (file)
  "Load the sprite FILE written by tools/wad2sprites: read every table,
check them and the file's sum, and only then replace the pictures
loaded before; the walk then draws things."
  (setq *load-sum* 0)
  (let ((tables nil))
    (with-open-file (s file)
      (let ((line (send s ':line-in)))
        (do () ((not (and (plusp (string-length line)) (= (aref line 0) 59)))) ; ;
          (setq line (send s ':line-in)))
        (if (not (string-equal line "DOOM-SPRITES"))
            (ferror nil "Sprite file: expected DOOM-SPRITES, found ~S" line))
        (setq tables (mapcar (function (lambda (var) (read-table s var))) *sprite-tables*))
        (let ((sum *load-sum*))
          (if (not (= (logand sum 131071) (aref (read-table s (quote *checksum*)) 0)))
              (ferror nil "Sprite file: numbers sum to ~D, not the file's checksum" sum)))))
    (check-sprite-tables tables)
    (setq *sprites* nil)
    (mapc (function set) *sprite-tables* tables))
  (setq *scale-count* (aref *scale-count* 0))
  (let ((n (array-length *image-width*)) (rows-first (rows-first-p)))
    (setq *image-outline* (make-array n) *image-mask* (make-array n)
          *type-figure* (make-array 4096) *type-dead* (make-array 4096))
    (dotimes (i n)
      (let* ((w (aref *image-width* i)) (h (aref *image-height* i)) (start (aref *image-start* i)))
        (aset (expand-image *image-bits* start w h rows-first) *image-outline* i)
        (aset (expand-image *image-bits* (+ start (* h (truncate (+ w 15) 16))) w h rows-first)
              *image-mask* i)))
    (setq *status-image* (make-array *status-count*))
    (dotimes (i *status-count*)
      (aset (expand-image *st-bits* (aref *st-start* i)
                          (aref *st-width* i) (aref *st-height* i) rows-first)
            *status-image* i)))
  (dotimes (i 4096) (aset -1 *type-figure* i) (aset -1 *type-dead* i))
  (dotimes (i (array-length *sprite-type*))
    (aset (aref *sprite-figure* i) *type-figure* (aref *sprite-type* i))
    (aset (aref *sprite-dead* i) *type-dead* (aref *sprite-type* i)))
  (setq *sprites* t))

;;; Per subsector, the things standing in it this frame: a list through
;;; *TH-SS-NEXT*, valid when *SS-THINGS-FRAME* is the frame's number.
(defvar *ss-things* nil) (defvar *th-ss-next* nil) ; and *SS-THINGS-FRAME* (lisp/render.lisp)

;;; The vissprites of this frame, and the open rows their columns had.
(defconst *max-vissprites* 64)
(defconst *clip-pool-size* 8192)
(defvar *vs-count* 0)
(defvar *vs-image* (make-array *max-vissprites*))
(defvar *vs-x1* (make-array *max-vissprites*) "First column drawn.")
(defvar *vs-x2* (make-array *max-vissprites*) "Last column drawn.")
(defvar *vs-left* (make-array *max-vissprites*) "The picture's first screen pixel across, maybe off the view.")
(defvar *vs-top* (make-array *max-vissprites*) "The picture's first row, maybe off the view.")
(defvar *vs-depth* (make-array *max-vissprites*))
(defvar *vs-clip* (make-array *max-vissprites*) "Where its columns start in the pools.")
(defvar *clip-used* 0)
(defvar *clip-top* (make-array *clip-pool-size*) "Per column, its first open row.")
(defvar *clip-bottom* (make-array *clip-pool-size*) "Per column, its last open row.")

(defcompiled clear-sprites ()
  "R_ClearSprites: no vissprites yet; list each thing in its subsector."
  (setq *vs-count* 0 *clip-used* 0)
  (let ((n (array-length *ssector-first*)) (frame *frame-number*))
    (when (or (null *ss-things*) (< (array-length *ss-things*) n)
              (< (array-length *th-ss-next*) (array-length *th-ss*)))
      (setq *ss-things* (make-array n) *ss-things-frame* (make-array n)
            *th-ss-next* (make-array (array-length *th-ss*)))
      (dotimes (i n) (aset -1 *ss-things-frame* i)))
    (dotimes (th *th-count*)
      (when (zerop (logand *mf-removed* (aref *th-flags* th)))
        (let ((ss (aref *th-ss* th)))
          (aset (if (= (aref *ss-things-frame* ss) frame) (aref *ss-things* ss) -1) *th-ss-next* th)
          (aset th *ss-things* ss)
          (aset frame *ss-things-frame* ss))))))

(defcompiled size-index (z)
  "The picture size for a thing at depth Z."
  (do ((bounds *size-depths* (cdr bounds)) (i 0 (1+ i)))
      ((or (null bounds) (< z (car bounds))) i)))

(defcompiled project-sprite (th)
  "R_ProjectSprite: make TH a vissprite if it stands ahead, has a picture
and some of it falls on the view; take a copy of its columns' open rows."
  (let* ((dx (- (aref *th-x* th) *view-x*)) (dy (- (aref *th-y* th) *view-y*))
         (z (view-depth dx dy))
         (type (aref *th-type* th))
         (figure (if (and (< type 4096) (>= type 0))
                     (if (or (plusp (aref *th-health* th)) (minusp (aref *type-dead* type)))
                         (aref *type-figure* type)
                         (aref *type-dead* type))
                     -1)))
    (when (and (>= z *min-thing-depth*) (>= figure 0) (< *vs-count* *max-vissprites*))
      ;; LEFT, the picture's first screen pixel across: pictures keep the
      ;; 384-column grid's size, *PIXEL* screen pixels a view pixel. X1
      ;; and X2 are the view columns it touches.
      (let* ((image (+ (* figure *scale-count*) (size-index z)))
             (left (- (+ (* *center-x* *column-width*)
                         (truncate (* (view-right dx dy) *focal-x* *column-width*) z))
                      (* *pixel* (aref *image-left* image))))
             (right (+ left (* *pixel* (aref *image-width* image)) -1))
             (x1 (if (minusp left) 0 (truncate left *column-width*)))
             (x2 (if (minusp right) -1 (min (truncate right *column-width*) (1- *view-width*))))
             (used *clip-used*))
        (when (and (<= x1 x2) (<= (+ used (- x2 x1) 1) *clip-pool-size*))
          (let ((vs *vs-count*) (cclip *ceiling-clip*) (fclip *floor-clip*)
                (tops *clip-top*) (bottoms *clip-bottom*))
            (aset image *vs-image* vs) (aset x1 *vs-x1* vs) (aset x2 *vs-x2* vs)
            (aset left *vs-left* vs) (aset z *vs-depth* vs) (aset used *vs-clip* vs)
            (aset (- (- *center-y* (truncate (* (- (aref *th-z* th) *view-z*) *focal-y*) z))
                     (aref *image-top* image))
                  *vs-top* vs)
            (do ((x x1 (1+ x)) (i used (1+ i))) ((> x x2))
              (aset (1+ (aref cclip x)) tops i)
              (aset (1- (aref fclip x)) bottoms i))
            ;; A solid wall drawn so far closes its columns: they are in
            ;; solidsegs, and their clip values were left as they were.
            ;; (The ranges end at *SOLID-END*: a wall reaching the right
            ;; edge absorbs the sentinel there, as in Doom.)
            (let ((sf *solid-first*) (sl *solid-last*) (closed-top (1+ *view-height*)))
              (do ((k (find-post x1) (1+ k))) ((or (>= k *solid-end*) (> (aref sf k) x2)))
                (do ((x (max x1 (aref sf k)) (1+ x)) (end (min x2 (aref sl k)))) ((> x end))
                  (aset closed-top tops (+ used (- x x1)))
                  (aset -2 bottoms (+ used (- x x1))))))
            (setq *clip-used* (+ used (- x2 x1) 1) *vs-count* (1+ vs))))))))

(defcompiled add-sprites (ss)
  "R_AddSprites: the things standing in SS, which the walk has just
reached and found things listed in this frame, become vissprites."
  (do ((th (aref *ss-things* ss) (aref *th-ss-next* th))) ((minusp th))
    (project-sprite th)))

(defcompiled blit-image (image h0 h1 left top r0 r1)
  "Draw screen pixels H0 to H1 across, rows R0 to R1, of IMAGE placed with
its first screen pixel across at LEFT and first row at TOP: its mask
black, its outline white."
  (let ((w (1+ (- h1 h0))) (h (* 2 (1+ (- r1 r0))))
        (sx (- h0 left)) (sy (* 2 (- r0 top))) (dy (* 2 r0))
        (buffer *buffer-array*))
    (bitblt tv:alu-ior w h (aref *image-mask* image) sx sy buffer h0 dy)
    (bitblt tv:alu-andca w h (aref *image-outline* image) sx sy buffer h0 dy)))

(defcompiled draw-vissprite (vs)
  "Draw vissprite VS inside the open rows its columns had, a BITBLT per
run of columns with the same open rows."
  (let* ((image (aref *vs-image* vs)) (left (aref *vs-left* vs)) (top (aref *vs-top* vs))
         (bottom (+ top (aref *image-height* image) -1))
         (right (+ left (* *pixel* (aref *image-width* image)) -1))
         (x2 (aref *vs-x2* vs)) (base (- (aref *vs-clip* vs) (aref *vs-x1* vs)))
         (tops *clip-top*) (bottoms *clip-bottom*))
    (do ((x (aref *vs-x1* vs))) ((> x x2))
      (let ((ct (aref tops (+ base x))) (cb (aref bottoms (+ base x))) (end x))
        (do () ((or (>= end x2)
                    (not (= ct (aref tops (+ base end 1))))
                    (not (= cb (aref bottoms (+ base end 1))))))
          (setq end (1+ end)))
        (let ((r0 (max top ct)) (r1 (min bottom cb)))
          (if (<= r0 r1)
              (blit-image image (max left (* x *column-width*))
                          (min right (+ (* end *column-width*) *column-width* -1))
                          left top r0 r1)))
        (setq x (1+ end))))))

(defcompiled draw-sprites ()
  "R_DrawMasked's sprites: the vissprites far to near."
  (let ((order nil))
    (dotimes (i *vs-count*) (setq order (cons i order)))
    (dolist (vs (sort order (function (lambda (a b) (> (aref *vs-depth* a) (aref *vs-depth* b))))))
      (draw-vissprite vs))))

(defcompiled draw-weapon ()
  "The pistol at the bottom of the view and, for 7 tics after a shot
(S_PISTOLFLASH), its muzzle flash, placed as R_DrawPSprite places them
on Doom's view (scaled 1.2 across, 1.43 down)."
  (dolist (figure (if (plusp *flash-tics*)
                      (list (aref *weapon-figures* 1) (aref *weapon-figures* 0))
                      (list (aref *weapon-figures* 0))))
    (let* ((image (* figure *scale-count*))
           (left (* *pixel* (- 1 (aref *image-left* image)))) (top (- 22 (aref *image-top* image)))
           (right (min (+ left (* *pixel* (aref *image-width* image)) -1) (1- *screen-width*)))
           (r1 (min (+ top (aref *image-height* image) -1) (1- *view-height*))))
      (if (and (<= (max left 0) right) (<= (max top 0) r1))
          (blit-image image (max left 0) right left top (max top 0) r1)))))

(defcompiled draw-overlay ()
  "Draw the things and the weapon into the view buffer."
  (draw-sprites)
  (unless *p-dead* (draw-weapon)))

;;; The status bar under the view, as Doom's (st_stuff.c): the bar's
;;; outline, AMMO, HEALTH, ARMS, the face, ARMOR and the ammo table, at
;;; Doom's places in its 320x200 screen (the bar is rows 168 to 199),
;;; scaled as the view. Only what changed is drawn again: a field's box
;;; is cleared to the bar's own outline and the field drawn over it.
;;; Kills, and on death how to start again, are a text line under it.
(defvar *status-drawn* nil "True while the whole bar is on the play window.")
(defvar *st-ammo* -1) (defvar *st-health* -1) (defvar *st-face-shown* -1)
(defvar *st-kills* -1) (defvar *st-dead* nil)

(defmacro status-x (x) `(truncate (+ (* ,x 12) 5) 10))
(defmacro status-y (y) `(truncate (+ (* (- ,y 168) 144) 50) 100))
(defmacro bar-top () `(+ *view-top* (* *view-height* *pixel*)))

(defun status-box (vx vy w h)
  "Clear the bar's box of W by H view pixels at view pixel VX, VY (both
inside the bar) to the bar's outline."
  (let* ((x0 (max vx 0)) (y0 (max vy 0))
         (x1 (min (+ vx w) *bar-width*)) (y1 (min (+ vy h) *bar-height*))
         (win *play-window*) (sx (+ *view-left* (* 2 x0))) (sy (+ (bar-top) (* 2 y0))))
    (when (and (< x0 x1) (< y0 y1))
      (tv:prepare-sheet (win)
        (sys:%draw-rectangle (* 2 (- x1 x0)) (* 2 (- y1 y0)) sx sy tv:alu-ior win))
      (send win ':bitblt tv:alu-andca (* 2 (- x1 x0)) (* 2 (- y1 y0))
            (aref *status-image* *st-bar*) (* 2 x0) (* 2 y0) sx sy))))

(defun status-picture (picture vx vy)
  "Draw status PICTURE white with its origin at view pixel VX, VY of the
bar (V_DrawPatch: less its offsets), clipped to the bar."
  (let* ((x (- vx (aref *st-left* picture))) (y (- vy (aref *st-top* picture)))
         (x0 (max x 0)) (y0 (max y 0))
         (x1 (min (+ x (aref *st-width* picture)) *bar-width*))
         (y1 (min (+ y (aref *st-height* picture)) *bar-height*)))
    (when (and (< x0 x1) (< y0 y1))
      (send *play-window* ':bitblt tv:alu-andca (* 2 (- x1 x0)) (* 2 (- y1 y0))
            (aref *status-image* picture) (* 2 (- x0 x)) (* 2 (- y0 y))
            (+ *view-left* (* 2 x0)) (+ (bar-top) (* 2 y0))))))

(defun status-picture-box (picture vx vy)
  "Clear the box status PICTURE covers at VX, VY (see STATUS-PICTURE)."
  (status-box (- vx (aref *st-left* picture)) (- vy (aref *st-top* picture))
              (aref *st-width* picture) (aref *st-height* picture)))

(defun status-number (n digits first right vy)
  "STlib_drawNum: N (0 for less) right-aligned to view column RIGHT at
row VY, in the digit pictures from FIRST, after clearing DIGITS places."
  (let ((w (aref *st-width* first)))
    (status-box (- right (* digits w)) vy (* digits w) (aref *st-height* first))
    (do ((n (max n 0) (truncate n 10)) (x (- right w) (- x w)) (k 0 (1+ k)))
        ((or (= k digits) (and (plusp k) (zerop n))))
      (status-picture (+ first (remainder n 10)) x vy))))

(defun status-draw-all ()
  "Draw the whole bar: its outline, the arms panel and the fields that do
not change here (only the pistol, no armor, no other ammo), and mark the
changing ones unknown so SHOW-STATUS draws them."
  (let ((win *play-window*) (top (bar-top)))
    (tv:prepare-sheet (win)
      (sys:%draw-rectangle (* 2 *bar-width*) (+ (* 2 *bar-height*) 32) *view-left* top tv:alu-ior win))
    (send win ':bitblt tv:alu-andca (* 2 *bar-width*) (* 2 *bar-height*)
          (aref *status-image* *st-bar*) 0 0 *view-left* top))
  (status-picture *st-arms* (status-x 104) (status-y 168))
  ;; Weapons 2 to 7: owned in yellow (the pistol), the rest grey.
  (dotimes (i 6)
    (status-picture (if (zerop i) (+ *st-small* 2) (+ *st-grey* i 2))
                    (status-x (+ 111 (* 12 (remainder i 3)))) (status-y (+ 172 (* 10 (truncate i 3))))))
  (status-picture *st-percent* (status-x 90) (status-y 171))
  (status-number 0 3 *st-big* (status-x 221) (status-y 171))
  (status-picture *st-percent* (status-x 221) (status-y 171))
  ;; The ammo table: bullets, shells, rockets, cells; current and most.
  (dolist (row '((173 200) (179 50) (185 50) (191 300)))
    (status-number 0 3 *st-small* (status-x 288) (status-y (first row)))
    (status-number (second row) 3 *st-small* (status-x 314) (status-y (first row))))
  (setq *status-drawn* t *st-ammo* -1 *st-health* -1 *st-face-shown* -1 *st-kills* -1 *st-dead* nil))

(defun status-face (health)
  "The face for HEALTH: ST_calcPainOffset's five levels, looking ahead,
or dead."
  (if *p-dead* *st-dead-face* (+ *st-face* (truncate (* (- 100 (min health 100)) 5) 101))))

(defcompiled show-status ()
  "Draw what changed on the status bar since the last frame, and the
kills line under it."
  (unless *status-drawn* (status-draw-all))
  (let ((ammo *p-ammo*) (health (max *p-health* 0)))
    (unless (= ammo *st-ammo*)
      (setq *st-ammo* ammo)
      (status-number ammo 3 *st-big* (status-x 44) (status-y 171))
      (status-number ammo 3 *st-small* (status-x 288) (status-y 173)))
    (unless (= health *st-health*)
      (setq *st-health* health)
      (status-number health 3 *st-big* (status-x 90) (status-y 171)))
    (let ((face (status-face health)))
      (unless (= face *st-face-shown*)
        (if (>= *st-face-shown* 0)
            (status-picture-box *st-face-shown* (status-x 143) (status-y 168)))
        (setq *st-face-shown* face)
        (status-picture face (status-x 143) (status-y 168)))))
  (unless (and (= *st-kills* *kills*) (eq *st-dead* *p-dead*))
    (setq *st-kills* *kills* *st-dead* *p-dead*)
    (let ((w *play-window*))
      (send w ':set-cursorpos *view-left* (+ (bar-top) (* 2 *bar-height*) 12))
      (send w ':clear-eol)
      (format w "KILLS ~D OF ~D" *kills* *monster-total*)
      (when *p-dead* (format w "    YOU DIED: press E to start again")))))
