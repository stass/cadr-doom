;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Drawing things, the pistol and the status line, after lisp/render.lisp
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

(defconst *sprite-tables*
  '(*scale-count* *sprite-type* *sprite-figure* *sprite-dead* *weapon-figures*
    *image-width* *image-height* *image-left* *image-top* *image-start* *image-bits*))

;;; Per image (figure * *SCALE-COUNT* + size): its outline and mask as
;;; bit arrays of screen pixels, each view pixel *PIXEL* square.
(defvar *image-outline* nil)
(defvar *image-mask* nil)
;;; Per thing type below 4096, its figure standing and dead (-1: none).
(defvar *type-figure* nil)
(defvar *type-dead* nil)

;;; The sizes run from 1.2 view pixels a picture pixel down to 0.21
;;; (tools/sprites.rb SCALES); a thing at depth Z appears at scale
;;; *FOCAL-X* / Z and takes the size nearest that: the first whose depth
;;; bound here Z is under.
(defconst *size-depths* '(190 269 382 541 765))

(defun rows-first-p ()
  "True when a bit array takes its row first, (AREF ARRAY ROW COLUMN), as
the screen's does: BITBLT wants the column dimension a multiple of 32."
  (not (= (array-dimension-n 1 (tv:sheet-screen-array tv:main-screen))
          (tv:sheet-width tv:main-screen))))

(defcompiled expand-image (start width height rows-first)
  "The bit array of the picture whose WIDTH x HEIGHT rows of bits start at
START in *IMAGE-BITS*, each pixel *PIXEL* square; ROWS-FIRST says which
subscript comes first (ROWS-FIRST-P)."
  (let* ((words (truncate (+ width 15) 16))
         (columns (* 32 (truncate (+ (* 2 width) 31) 32)))
         (array (make-array (if rows-first (list (* 2 height) columns) (list columns (* 2 height)))
                            ':type 'art-1b))
         (bits *image-bits*))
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
          (ferror nil "Sprite file: type ~D out of range" i))))))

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
        (aset (expand-image start w h rows-first) *image-outline* i)
        (aset (expand-image (+ start (* h (truncate (+ w 15) 16))) w h rows-first) *image-mask* i))))
  (dotimes (i 4096) (aset -1 *type-figure* i) (aset -1 *type-dead* i))
  (dotimes (i (array-length *sprite-type*))
    (aset (aref *sprite-figure* i) *type-figure* (aref *sprite-type* i))
    (aset (aref *sprite-dead* i) *type-dead* (aref *sprite-type* i)))
  (setq *sprites* t))

;;; Per subsector, the things standing in it this frame: a list through
;;; *TH-SS-NEXT*, valid when *SS-THINGS-FRAME* is the frame's number.
(defvar *ss-things* nil) (defvar *ss-things-frame* nil) (defvar *th-ss-next* nil)

;;; The vissprites of this frame, and the open rows their columns had.
(defconst *max-vissprites* 64)
(defconst *clip-pool-size* 8192)
(defvar *vs-count* 0)
(defvar *vs-image* (make-array *max-vissprites*))
(defvar *vs-x1* (make-array *max-vissprites*) "First column drawn.")
(defvar *vs-x2* (make-array *max-vissprites*) "Last column drawn.")
(defvar *vs-left* (make-array *max-vissprites*) "The picture's first column, maybe off the view.")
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
      (let* ((image (+ (* figure *scale-count*) (size-index z)))
             (left (- (+ *center-x* (truncate (* (view-right dx dy) *focal-x*) z))
                      (aref *image-left* image)))
             (x1 (max left 0))
             (x2 (min (+ left (aref *image-width* image) -1) (1- *view-width*)))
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
            (setq *clip-used* (+ used (- x2 x1) 1) *vs-count* (1+ vs))))))))

(defcompiled add-sprites (ss)
  "R_AddSprites: the things standing in SS, which the walk has just
reached, become vissprites."
  (when (= (aref *ss-things-frame* ss) *frame-number*)
    (do ((th (aref *ss-things* ss) (aref *th-ss-next* th))) ((minusp th))
      (project-sprite th))))

(defcompiled blit-image (image x1 x2 left top r0 r1)
  "Draw columns X1 to X2, rows R0 to R1, of IMAGE placed with its first
column at LEFT and first row at TOP: its mask black, its outline white."
  (let ((w (* 2 (1+ (- x2 x1)))) (h (* 2 (1+ (- r1 r0))))
        (sx (* 2 (- x1 left))) (sy (* 2 (- r0 top))) (dx (* 2 x1)) (dy (* 2 r0))
        (buffer *buffer-array*))
    (bitblt tv:alu-ior w h (aref *image-mask* image) sx sy buffer dx dy)
    (bitblt tv:alu-andca w h (aref *image-outline* image) sx sy buffer dx dy)))

(defcompiled draw-vissprite (vs)
  "Draw vissprite VS inside the open rows its columns had, a BITBLT per
run of columns with the same open rows."
  (let* ((image (aref *vs-image* vs)) (left (aref *vs-left* vs)) (top (aref *vs-top* vs))
         (bottom (+ top (aref *image-height* image) -1))
         (x2 (aref *vs-x2* vs)) (base (- (aref *vs-clip* vs) (aref *vs-x1* vs)))
         (tops *clip-top*) (bottoms *clip-bottom*))
    (do ((x (aref *vs-x1* vs))) ((> x x2))
      (let ((ct (aref tops (+ base x))) (cb (aref bottoms (+ base x))) (end x))
        (do () ((or (>= end x2)
                    (not (= ct (aref tops (+ base end 1))))
                    (not (= cb (aref bottoms (+ base end 1))))))
          (setq end (1+ end)))
        (let ((r0 (max top ct)) (r1 (min bottom cb)))
          (if (<= r0 r1) (blit-image image x end left top r0 r1)))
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
           (left (- 1 (aref *image-left* image))) (top (- 22 (aref *image-top* image)))
           (x2 (min (+ left (aref *image-width* image) -1) (1- *view-width*)))
           (r1 (min (+ top (aref *image-height* image) -1) (1- *view-height*))))
      (if (and (<= (max left 0) x2) (<= (max top 0) r1))
          (blit-image image (max left 0) x2 left top (max top 0) r1)))))

(defcompiled draw-overlay ()
  "Draw the things and the weapon into the view buffer."
  (draw-sprites)
  (unless *p-dead* (draw-weapon)))

;;; The status line under the view, written only when it changes.
(defvar *hud-health* -1) (defvar *hud-ammo* -1) (defvar *hud-kills* -1) (defvar *hud-dead* nil)

(defcompiled show-hud ()
  "Write health, bullets and kills under the view, white on black, and on
death how to start again."
  (unless (and (= *hud-health* *p-health*) (= *hud-ammo* *p-ammo*) (= *hud-kills* *kills*)
               (eq *hud-dead* *p-dead*))
    (setq *hud-health* *p-health* *hud-ammo* *p-ammo* *hud-kills* *kills* *hud-dead* *p-dead*)
    (let ((w *play-window*))
      (send w ':set-cursorpos *view-left* (+ *view-top* (* *view-height* *pixel*) 16))
      (send w ':clear-eol)
      (format w "AMMO ~D    HEALTH ~D%    KILLS ~D OF ~D" *p-ammo* *p-health* *kills* *monster-total*)
      (when *p-dead* (format w "    YOU DIED: press E to start again")))))
