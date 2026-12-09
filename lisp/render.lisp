;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; A wireframe view of a Doom map.
;;;
;;; The walk is linuxdoom-1.10's renderer front end translated into
;;; Zetalisp: R_RenderBSPNode, R_PointOnSide, R_CheckBBox, R_Subsector,
;;; R_AddLine, R_ClipSolidWallSegment and R_ClipPassWallSegment (r_bsp.c,
;;; r_main.c). Where Doom fills wall columns (R_StoreWallRange, r_segs.c)
;;; this draws the edges where walls meet floors, ceilings and each other.
;;;
;;; Doom works in angles and 16.16 fixed point; a CADR fixnum has 25 bits.
;;; Here a point is translated to the viewer (map units, under 2^14 apart:
;;; tools/wad2map checks the map's extent) and rotated with sines scaled
;;; by 2^10, so the rotation stays in fixnums. Lines are clipped to a near
;;; plane and to the edges of the view in view space and projected to
;;; screen columns, which take the place of Doom's view angles.
;;;
;;; Every function call costs a CADR a good many microinstructions, so
;;; the small steps of the walk (POINT-ON-SIDE, FIND-POST, PROJECT-LINE's
;;; common case, a wall's rows) are macros.
;;;
;;; The map comes from a file written by tools/wad2map: (doom-load file),
;;; then (doom-setup) and (doom-show); lisp/play.lisp moves through it.

(defmacro defcompiled (name args &body body)
  "Define NAME and compile it at load time."
  `(progn (defun ,name ,args ,@body) (compile ',name)))

;;; The view: Doom's 320x200 screen scaled by 1.6, with its 90 degree
;;; field of view. Doom's pixels were 1.2 times taller than wide on a 4:3
;;; monitor; the CADR's are square, so heights scale by 1.2 more.
(defconst *view-width* 512)
(defconst *view-height* 320)
(defconst *center-x* 256)
(defconst *center-y* 160)
(defconst *focal-x* 256)
(defconst *focal-y* 307)
(defconst *near* 4 "Lines nearer than this (map units) in depth are clipped.")
(defconst *eye-height* 41 "VIEWHEIGHT: the eye above the floor.")

;;; The map (see tools/wad.rb for each table's meaning). A node child or
;;; *BSP-ROOT* that is negative names subsector (- -1 child).
(defvar *map-name*) (defvar *bsp-root*) (defvar *player-start*)
(defvar *vertex-x*) (defvar *vertex-y*)
(defvar *seg-v1*) (defvar *seg-v2*) (defvar *seg-front*) (defvar *seg-back*)
(defvar *seg-ends*)
(defvar *ssector-first*) (defvar *ssector-count*)
(defvar *node-x*) (defvar *node-y*) (defvar *node-dx*) (defvar *node-dy*)
(defvar *node-bbox*) (defvar *node-child*)
(defvar *sector-floor*) (defvar *sector-ceiling*) (defvar *sector-tag*)
(defvar *line-v1*) (defvar *line-v2*) (defvar *line-flags*) (defvar *line-special*)
(defvar *line-tag*) (defvar *line-front*) (defvar *line-back*) (defvar *blockmap*)
(defvar *thing-type*) (defvar *thing-x*) (defvar *thing-y*) (defvar *thing-angle*)
(defvar *thing-flags*)

;;; The frame being drawn, and per subsector the last frame whose walk
;;; reached it: lisp/things.lisp draws only things standing in a subsector
;;; of this frame (Doom's R_AddSprites runs per subsector too).
(defvar *frame-number* 0)
(defvar *ssector-seen* nil)

;;; Angles run 4096 to a turn, counterclockwise from east like Doom's.
;;; (aref *sine* a) is the sine scaled by 1024; the table runs a quarter
;;; turn past a full one so the cosine is (aref *sine* (+ a 1024)).
(defvar *sine* nil)

(defun round-flonum (x)
  (if (minusp x) (- (fix (+ (- x) 0.5))) (fix (+ x 0.5))))

(defun make-sine-table ()
  (let ((table (make-array 5120)))
    (dotimes (i 1025)
      (let ((s (round-flonum (* 1024.0 (sin (* i 0.0015339808))))))
        (aset s table i)
        (aset s table (- 2048 i))
        (aset (- s) table (+ 2048 i))
        (aset (- s) table (- 4096 i))))
    (do ((i 4096 (1+ i))) ((>= i 5120)) (aset (aref table (- i 4096)) table i))
    table))

;;; The viewer
(defvar *view-x* 0) (defvar *view-y* 0) (defvar *view-z* 0)
(defvar *view-angle* 0) (defvar *view-cos* 1024) (defvar *view-sin* 0)

;;; View space: depth ahead of the viewer and distance to its right, in
;;; map units, of a point (DX,DY) from the viewer. Each sum is at most the
;;; distance times 2^10, a fixnum for points under 2^14 apart (farther,
;;; possible on a map near the converter's limit, it is a bignum: correct,
;;; slower).
(defmacro view-depth (dx dy)
  `(ash (+ (* ,dx *view-cos*) (* ,dy *view-sin*)) -10))
(defmacro view-right (dx dy)
  `(ash (- (* ,dx *view-sin*) (* ,dy *view-cos*)) -10))

;;; PROJECT-LINE's results: the screen columns of the two ends, their
;;; depths after clipping to the view, and whether each end was clipped.
;;; ADD-LINE projects a seg and STORE-WALL-RANGE draws from these, so
;;; nothing may project another line in between.
(defvar *sx1* 0) (defvar *sx2* 0) (defvar *tz1* 0) (defvar *tz2* 0)
(defvar *clipped1* nil) (defvar *clipped2* nil)

;;; The field of view is 90 degrees (*FOCAL-X* = *CENTER-X*), so a point
;;; is in view when its distance to the right R is between -Z and Z.
;;; Clipping a line to those edges before projecting keeps every column
;;; on screen and the clipping products small: an end moves along the
;;; line by at most its length L, so they stay under 2L^2. (Rows can
;;; still fall off screen; DRAW-CLIPPED-LINE clips them.)
(defmacro project-line (z1 r1 z2 r2 box)
  "Clip the view-space line (Z1,R1)-(Z2,R2), depth and distance to the
right, to the near plane and the edges of the view. Return NIL when none
of it is in view; otherwise set *SX1* *SX2* *TZ1* *TZ2* *CLIPPED1*
*CLIPPED2* and return T. The line faces the viewer when *SX1* < *SX2*.
With BOX true an end the near plane cut projects past the screen edge on
its side, so the columns cover all the line could hide (R_CheckBBox's
conservative view). The common case, a line wholly in view, is open
coded; PROJECT-CLIPPED does the rest."
  `(let ((z1 ,z1) (r1 ,r1) (z2 ,z2) (r2 ,r2))
     (if (and (>= z1 *near*) (>= z2 *near*)
              (<= r1 z1) (>= r1 (- z1)) (<= r2 z2) (>= r2 (- z2)))
         (progn
           (setq *sx1* (+ *center-x* (truncate (* r1 *focal-x*) z1))
                 *sx2* (+ *center-x* (truncate (* r2 *focal-x*) z2))
                 *tz1* z1 *tz2* z2 *clipped1* nil *clipped2* nil)
           t)
         (project-clipped z1 r1 z2 r2 ,box))))

(defcompiled project-clipped (z1 r1 z2 r2 box)
  "PROJECT-LINE for a line not wholly in view."
  (let* ((near *near*) (cut1 (< z1 near)) (cut2 (< z2 near)))
    (cond ((and cut1 cut2))  ; wholly behind: culled below
          (cut1 (setq r1 (+ r1 (truncate (* (- r2 r1) (- near z1)) (- z2 z1))) z1 near))
          (cut2 (setq r2 (+ r2 (truncate (* (- r1 r2) (- near z2)) (- z1 z2))) z2 near)))
    ;; L and G: how far each end is inside the left and right edges.
    (let ((l1 (+ z1 r1)) (l2 (+ z2 r2)) (g1 (- z1 r1)) (g2 (- z2 r2))
          (side1 nil) (side2 nil) (cz1 z1) (cz2 z2))
      ;; Wholly behind the near plane, or wholly outside one edge. In box
      ;; mode an end the near plane cut stands off the screen edge on its
      ;; own side (column -1 or past the right edge), not where the cut
      ;; put it, so it cannot share an edge with the other end there.
      (if (or (and cut1 cut2)
              (and (minusp l1) (minusp l2) (not (and box cut2)))
              (and (minusp g1) (minusp g2) (not (and box cut1))))
          nil
          (progn
            ;; An end outside an edge moves along the line onto it. Box
            ;; mode needs only the columns, so it keeps the depth.
            (setq *sx1* (cond ((and box cut1) -1)
                              ((minusp l1) (setq side1 t cz1 (if box z1 (+ z1 (truncate (* (- z2 z1) l1) (- l1 l2))))) 0)
                              ((minusp g1) (setq side1 t cz1 (if box z1 (+ z1 (truncate (* (- z2 z1) g1) (- g1 g2)))))
                               *view-width*)
                              (t (+ *center-x* (truncate (* r1 *focal-x*) z1))))
                  *sx2* (cond ((and box cut2) (1+ *view-width*))
                              ((minusp l2) (setq side2 t cz2 (if box z2 (+ z2 (truncate (* (- z1 z2) l2) (- l2 l1))))) 0)
                              ((minusp g2) (setq side2 t cz2 (if box z2 (+ z2 (truncate (* (- z1 z2) g2) (- g2 g1)))))
                               *view-width*)
                              (t (+ *center-x* (truncate (* r2 *focal-x*) z2))))
                  *tz1* cz1 *tz2* cz2
                  *clipped1* (or cut1 side1) *clipped2* (or cut2 side2))
            t)))))

;;; The solid walls drawn so far, as Doom's solidsegs: closed column
;;; ranges in increasing order, with sentinels beyond both screen edges.
;;; Ranges never touch (Doom merges them), so there are at most half a
;;; screen of them.
(defvar *solid-first* (make-array (+ (// *view-width* 2) 3)))
(defvar *solid-last* (make-array (+ (// *view-width* 2) 3)))
(defvar *solid-end* 0 "Index after the last range.")

(defcompiled clear-clip-segs ()
  (aset -100000 *solid-first* 0) (aset -1 *solid-last* 0)
  (aset *view-width* *solid-first* 1) (aset 100000 *solid-last* 1)
  (setq *solid-end* 2))

(defmacro find-post (column)
  "The first solid range that ends at or after COLUMN."
  `(let ((last *solid-last*) (column ,column) (i 0))
     (do () ((>= (aref last i) column) i) (setq i (1+ i)))))

(defmacro screen-full ()
  "True when the solid walls cover every column: nothing more can show."
  `(>= (aref *solid-last* 0) (1- *view-width*)))

(defcompiled insert-post (at first last)
  (let ((sf *solid-first*) (sl *solid-last*))
    (do ((i *solid-end* (1- i))) ((= i at))
      (aset (aref sf (1- i)) sf i) (aset (aref sl (1- i)) sl i))
    (aset first sf at) (aset last sl at)
    (setq *solid-end* (1+ *solid-end*))))

(defcompiled remove-posts (from to)
  "Remove the ranges FROM to TO inclusive, if any."
  (when (<= from to)
    (let ((sf *solid-first*) (sl *solid-last*) (gone (1+ (- to from))))
      (do ((i (1+ to) (1+ i))) ((>= i *solid-end*))
        (aset (aref sf i) sf (- i gone)) (aset (aref sl i) sl (- i gone)))
      (setq *solid-end* (- *solid-end* gone)))))

(defcompiled clip-solid-wall-segment (first last)
  "R_ClipSolidWallSegment: draw the parts of columns FIRST to LAST not yet
covered, then mark them all solid."
  (let* ((sf *solid-first*) (sl *solid-last*)
         (start (find-post (1- first))))
    (if (and (< first (aref sf start)) (< last (1- (aref sf start))))
        (progn (store-wall-range first last)
               (insert-post start first last))
        (progn
          (when (< first (aref sf start))
            (store-wall-range first (1- (aref sf start)))
            (aset first sf start))
          (when (> last (aref sl start))
            (let ((next start))
              ;; Doom's loop over the posts LAST reaches. It ends in one
              ;; of two ways: LAST falls in the gap after NEXT (the end
              ;; test: draw the last fragment, extend START to LAST), or
              ;; LAST falls inside NEXT (RETURN: extend START over NEXT).
              (do () ((< last (1- (aref sf (1+ next))))
                      (store-wall-range (1+ (aref sl next)) last)
                      (aset last sl start))
                (store-wall-range (1+ (aref sl next)) (1- (aref sf (1+ next))))
                (setq next (1+ next))
                (when (<= last (aref sl next))
                  (aset (aref sl next) sl start)
                  (return nil)))
              ;; START now covers the ranges up to NEXT.
              (remove-posts (1+ start) next)))))))

(defcompiled clip-pass-wall-segment (first last)
  "R_ClipPassWallSegment: draw the parts of columns FIRST to LAST not yet
covered; a window does not hide what is behind it."
  (let* ((sf *solid-first*) (sl *solid-last*)
         (start (find-post (1- first))))
    (if (and (< first (aref sf start)) (< last (1- (aref sf start))))
        (store-wall-range first last)
        (progn
          (when (< first (aref sf start))
            (store-wall-range first (1- (aref sf start))))
          (do () ((<= last (aref sl start)))
            (cond ((>= last (1- (aref sf (1+ start))))
                   (store-wall-range (1+ (aref sl start)) (1- (aref sf (1+ start))))
                   (setq start (1+ start)))
                  (t (store-wall-range (1+ (aref sl start)) last)
                     (return nil))))))))

;;; Drawing. The current seg is *SEG*, projected by PROJECT-LINE.
(defvar *seg* 0)
(defvar *buffer* nil "An unexposed window whose bit array holds the view.")
(defvar *buffer-array* nil)
(defvar *lines-drawn* 0)

(defcompiled draw-clipped-line (x0 y0 x1 y1)
  "Draw (X0,Y0)-(X1,Y1), whose columns are on the view, clipped to its rows."
  (if (> y0 y1)  ; make (X0,Y0) the upper end
      (let ((x x0) (y y0)) (setq x0 x1 y0 y1 x1 x y1 y)))
  (let ((ymax (1- *view-height*)))
    (unless (or (< y1 0) (> y0 ymax))
      (when (< y0 0)
        (setq x0 (+ x0 (truncate (* (- x1 x0) (- y0)) (- y1 y0))) y0 0))
      (when (> y1 ymax)
        (setq x1 (+ x1 (truncate (* (- x0 x1) (- y1 ymax)) (- y1 y0))) y1 ymax))
      (setq *lines-drawn* (1+ *lines-drawn*))
      (sys:%draw-line x0 y0 x1 y1 tv:alu-ior t *buffer*))))

(defmacro draw-line (x0 y0 x1 y1)
  "DRAW-CLIPPED-LINE, with the common case of a line wholly inside the
view's rows open coded."
  `(let ((x0 ,x0) (y0 ,y0) (x1 ,x1) (y1 ,y1) (ymax (1- *view-height*)))
     (if (and (>= y0 0) (<= y0 ymax) (>= y1 0) (<= y1 ymax))
         (progn (setq *lines-drawn* (1+ *lines-drawn*))
                (sys:%draw-line x0 y0 x1 y1 tv:alu-ior t *buffer*))
         (draw-clipped-line x0 y0 x1 y1))))

;;; A projected wall edge is straight, so its row is linear in the column.
;;; STORE-WALL-RANGE finds each height's rows at the two ends of the
;;; column range it draws, once, and draws edges and posts between them.
(defmacro range-rows (ya yb height)
  "Set YA and YB to the rows of HEIGHT on the current seg at columns FIRST
and XB. Uses STORE-WALL-RANGE's locals FIRST, XB, VZ, SX1, SX2, SPAN, TZ1
and TZ2."
  `(let* ((dz (* (- ,height vz) *focal-y*))
          (y1 (- *center-y* (truncate dz tz1)))
          (y2 (- *center-y* (truncate dz tz2))))
     (setq ,ya (if (= first sx1) y1 (+ y1 (truncate (* (- y2 y1) (- first sx1)) span)))
           ,yb (if (= xb sx2) y2 (+ y1 (truncate (* (- y2 y1) (- xb sx1)) span))))))

(defcompiled store-wall-range (first last)
  "Draw the current seg over columns FIRST to LAST. A one-sided wall gets
its top and bottom edges; a two-sided line gets the edges where floor or
ceiling height changes across it. Vertical edges are drawn at the ends of
its linedef when those columns are in the range."
  (let* ((seg *seg*)
         (front (aref *seg-front* seg)) (back (aref *seg-back* seg))
         (fc (aref *sector-ceiling* front)) (ff (aref *sector-floor* front))
         (ends (aref *seg-ends* seg))
         (sx1 *sx1*) (sx2 *sx2*) (span (- sx2 sx1)) (tz1 *tz1*) (tz2 *tz2*)
         (vz *view-z*)
         (xb (min (1+ last) (1- *view-width*)))
         (left (and (= first sx1) (not *clipped1*) (not (zerop (logand ends 1)))))
         (right (and (= (1+ last) sx2) (< sx2 *view-width*) (not *clipped2*)
                     (not (zerop (logand ends 2)))))
         ;; Rows at FIRST and XB of the front ceiling, front floor, back
         ;; ceiling and back floor.
         (fca 0) (fcb 0) (ffa 0) (ffb 0) (bca 0) (bcb 0) (bfa 0) (bfb 0))
    (if (minusp back)
        (progn (range-rows fca fcb fc) (range-rows ffa ffb ff)
               (draw-line first fca xb fcb)
               (draw-line first ffa xb ffb)
               (when left (draw-line first fca first ffa))
               (when right (draw-line xb fcb xb ffb)))
        (let ((bc (aref *sector-ceiling* back)) (bf (aref *sector-floor* back)))
          ;; The upper wall, where the far ceiling is lower.
          (unless (= fc bc)
            (range-rows fca fcb fc)
            (draw-line first fca xb fcb))
          (when (< bc fc)
            (range-rows bca bcb bc)
            (draw-line first bca xb bcb)
            (when left (draw-line first fca first bca))
            (when right (draw-line xb fcb xb bcb)))
          ;; The lower wall, where the far floor is higher.
          (unless (= ff bf)
            (range-rows ffa ffb ff)
            (draw-line first ffa xb ffb))
          (when (> bf ff)
            (range-rows bfa bfb bf)
            (draw-line first bfa xb bfb)
            (when left (draw-line first bfa first ffa))
            (when right (draw-line xb bfb xb ffb)))))))

(defcompiled add-line (seg)
  "R_AddLine: cull SEG when it faces away or shows nothing, project it,
cull it when it misses the view, and clip it against the solid walls
drawn so far."
  (let* ((v1 (aref *seg-v1* seg)) (v2 (aref *seg-v2* seg))
         (x1 (aref *vertex-x* v1)) (y1 (aref *vertex-y* v1))
         (x2 (aref *vertex-x* v2)) (y2 (aref *vertex-y* v2))
         (vx *view-x*) (vy *view-y*))
    ;; A seg faces the viewer when the viewer is on its right (front)
    ;; side, as in POINT-ON-SIDE.
    (when (< (* (- x2 x1) (- vy y1)) (* (- y2 y1) (- vx x1)))
      (let* ((back (aref *seg-back* seg))
             (kind (if (minusp back)
                      'solid
                      (let* ((front (aref *seg-front* seg))
                             (fc (aref *sector-ceiling* front)) (ff (aref *sector-floor* front))
                             (bc (aref *sector-ceiling* back)) (bf (aref *sector-floor* back)))
                        (cond ((or (<= bc ff) (>= bf fc)) 'solid)  ; a closed door
                              ((and (= bc fc) (= bf ff)) nil)      ; nothing to draw
                              (t 'window))))))
        (when kind
          (let ((dx1 (- x1 vx)) (dy1 (- y1 vy)) (dx2 (- x2 vx)) (dy2 (- y2 vy)))
            (when (project-line (view-depth dx1 dy1) (view-right dx1 dy1)
                                (view-depth dx2 dy2) (view-right dx2 dy2) nil)
              (let ((x1 (max *sx1* 0)) (x2 (min *sx2* *view-width*)))
                (when (< x1 x2)
                  (setq *seg* seg)
                  (if (eq kind 'solid)
                      (clip-solid-wall-segment x1 (1- x2))
                      (clip-pass-wall-segment x1 (1- x2))))))))))))

(defmacro point-on-side (x y node)
  "R_PointOnSide: 0 if (X,Y) is on the front (right) of NODE's partition
line, 1 if on the back."
  `(let ((x ,x) (y ,y) (node ,node))
     (let ((nx (aref *node-x* node)) (ny (aref *node-y* node))
           (ndx (aref *node-dx* node)) (ndy (aref *node-dy* node)))
       (cond ((zerop ndx) (if (<= x nx) (if (> ndy 0) 1 0) (if (< ndy 0) 1 0)))
             ((zerop ndy) (if (<= y ny) (if (< ndx 0) 1 0) (if (> ndx 0) 1 0)))
             ;; Products of map-unit values: rarely past a fixnum, and
             ;; exact when they are.
             ((< (* (- y ny) ndx) (* ndy (- x nx))) 0)
             (t 1)))))

;;; R_CheckBBox's table: for the viewer's position against a box (left,
;;; inside or right by top, inside or bottom), the two corners that bound
;;; the box as seen, as indexes into top, bottom, left, right.
(defconst *checkcoord*
  (fillarray (make-array 48)
             '(3 0 2 1  3 0 2 0  3 1 2 0  0 0 0 0
               2 0 2 1  0 0 0 0  3 1 3 0  0 0 0 0
               2 0 3 1  2 1 3 1  2 1 3 0  0 0 0 0)))

(defcompiled check-bbox (node side)
  "R_CheckBBox: could any of the box of NODE's child SIDE show between
the solid walls drawn so far? The line between the two corners that
bound the box as seen stands for the box."
  (let* ((bbox *node-bbox*) (box (+ (ash node 3) (ash side 2)))
         (vx *view-x*) (vy *view-y*)
         (boxx (cond ((<= vx (aref bbox (+ box 2))) 0)
                     ((< vx (aref bbox (+ box 3))) 1)
                     (t 2)))
         (boxy (cond ((>= vy (aref bbox box)) 0)
                     ((> vy (aref bbox (+ box 1))) 1)
                     (t 2)))
         (k (ash (+ (ash boxy 2) boxx) 2))
         (cc *checkcoord*))
    (if (= k 20)  ; the viewer is inside the box
        t
        (let* ((dx1 (- (aref bbox (+ box (aref cc k))) vx))
               (dy1 (- (aref bbox (+ box (aref cc (+ k 1)))) vy))
               (dx2 (- (aref bbox (+ box (aref cc (+ k 2)))) vx))
               (dy2 (- (aref bbox (+ box (aref cc (+ k 3)))) vy))
               (z1 (view-depth dx1 dy1)) (z2 (view-depth dx2 dy2)))
          (if (and (< z1 *near*) (< z2 *near*))
              ;; Nearer than the near plane: visible unless clearly
              ;; behind. A viewer on the line facing across it sees
              ;; depths of 0 or, rounded down, -1 (Doom: span >= ANG180).
              (or (> z1 -2) (> z2 -2))
              (and (project-line z1 (view-right dx1 dy1) z2 (view-right dx2 dy2) t)
                   (or (> *sx1* *sx2*)  ; the viewer is on the line (Doom: span >= ANG180)
                       (let ((a (max *sx1* 0)) (b (1- (min *sx2* *view-width*))))
                         (and (<= a b)
                              (let ((post (find-post b)))
                                (not (and (>= a (aref *solid-first* post))
                                          (<= b (aref *solid-last* post))))))))))))))

(defcompiled render-bsp-node (bspnum)
  "R_RenderBSPNode: draw the subtree BSPNUM front to back, skipping a
back half whose box is hidden, and everything once the screen is full.
A subsector's segs go to ADD-LINE in turn (R_Subsector)."
  (cond ((screen-full))
        ((minusp bspnum)
         (aset *frame-number* *ssector-seen* (- -1 bspnum))
         (let ((first (aref *ssector-first* (- -1 bspnum))))
           (do ((seg first (1+ seg))
                (end (+ first (aref *ssector-count* (- -1 bspnum)))))
               ((>= seg end))
             (add-line seg))))
        (t (let ((side (point-on-side *view-x* *view-y* bspnum)))
             (render-bsp-node (aref *node-child* (+ bspnum bspnum side)))
             (when (check-bbox bspnum (- 1 side))
               (render-bsp-node (aref *node-child* (+ bspnum bspnum (- 1 side)))))))))

(defcompiled point-subsector (x y)
  "R_PointInSubsector: the subsector holding (X,Y)."
  (do ((n *bsp-root* (aref *node-child* (+ (* 2 n) (point-on-side x y n)))))
      ((minusp n) (- -1 n))))

(defcompiled point-sector (x y)
  "The sector of the subsector holding (X,Y)."
  (aref *seg-front* (aref *ssector-first* (point-subsector x y))))

(defcompiled render-view ()
  "Clear the view buffer and draw the map from the viewer into it."
  (let ((buffer *buffer*) (array *buffer-array*))
    (bitblt tv:alu-andca *view-width* *view-height* array 0 0 array 0 0)
    (clear-clip-segs)
    (setq *lines-drawn* 0 *frame-number* (1+ *frame-number*))
    (tv:prepare-sheet (buffer)
      (render-bsp-node *bsp-root*))))

(defcompiled show-view ()
  "Show the view buffer at the top left of the Listener."
  (send terminal-io ':bitblt tv:alu-seta *view-width* *view-height* *buffer-array* 0 0 0 0))

(defcompiled render-frame ()
  "Draw the map from the viewer and show it."
  (render-view)
  (show-view))

;;; Entry points

(defun set-view (x y angle)
  "Put the eye at (X,Y), eye height above the floor there, facing ANGLE."
  (setq angle (logand angle 4095))
  (setq *view-x* x *view-y* y *view-angle* angle
        *view-cos* (aref *sine* (+ angle 1024)) *view-sin* (aref *sine* angle)
        *view-z* (+ (aref *sector-floor* (point-sector x y)) *eye-height*)))

;;; Loading a map file written by tools/wad2map (its format is described
;;; at Wad.to_map in tools/wad.rb): comment lines, "DOOM-MAP name", then
;;; these tables in this order, each a line "*NAME* count" and its
;;; numbers, three characters each, 64 to a line. Reading lines and
;;; decoding them in compiled code is about 50 times faster than the Lisp
;;; reader on the same numbers.
(defconst *map-tables*
  '(*vertex-x* *vertex-y* *seg-v1* *seg-v2* *seg-front* *seg-back* *seg-ends*
    *ssector-first* *ssector-count* *node-x* *node-y* *node-dx* *node-dy*
    *node-bbox* *node-child* *sector-floor* *sector-ceiling* *sector-tag*
    *line-v1* *line-v2* *line-flags* *line-special* *line-tag* *line-front* *line-back*
    *blockmap* *bsp-root* *player-start*
    *thing-type* *thing-x* *thing-y* *thing-angle* *thing-flags*))

(defvar *load-sum* 0 "The sum of the numbers loaded; the file ends with *CHECKSUM*, that sum modulo 2^17.")

(defmacro decode-number (line j)
  "The number in characters J to J+2 of LINE: six bits each, high first,
of the number plus 2^17, each bit group plus the code of 0."
  `(- (+ (ash (- (aref ,line ,j) 48) 12)
         (ash (- (aref ,line (+ ,j 1)) 48) 6)
         (- (aref ,line (+ ,j 2)) 48))
      131072))

(defcompiled decode-line (line table start count)
  "Decode the COUNT numbers of LINE into TABLE from index START."
  (if (not (= (string-length line) (* 3 count)))
      (ferror nil "Map file: ~D numbers expected in ~S" count line))
  (let ((sum *load-sum*))
    (do ((i 0 (1+ i)) (j 0 (+ j 3))) ((>= i count))
      (let ((n (decode-number line j)))
        (aset n table (+ start i))
        (setq sum (+ sum n))))
    (setq *load-sum* sum)))

(defcompiled read-table (stream var)
  "Read the table for the variable VAR from STREAM; return it as an array."
  (let* ((header (send stream ':line-in))
         (space (string-search-char 32 header)))
    (if (not (and space (= (string-length header) (+ space 4))
                  (string-equal (substring header 0 space) (get-pname var))))
        (ferror nil "Map file: expected ~A, found ~S" var header))
    (let ((count (decode-number header (1+ space))))
      (if (minusp count) (ferror nil "Map file: ~A has ~D entries" var count))
      (let ((table (make-array count)))
        (do ((start 0 (+ start 64))) ((>= start count) table)
          (decode-line (send stream ':line-in) table start (min 64 (- count start))))))))

(defun doom-load (file &optional (report t))
  "Load the map FILE. With REPORT true, write the macroinstructions it
took and the sum of its numbers to OZ: //download//load.text."
  (let ((start (time:microsecond-time)))
    (setq *load-sum* 0)
    (with-open-file (s file)
      (let ((line (send s ':line-in)))
        (do () ((not (and (plusp (string-length line)) (= (aref line 0) 59)))) ; ;
          (setq line (send s ':line-in)))
        (if (not (and (> (string-length line) 9)
                      (string-equal (substring line 0 9) "DOOM-MAP ")))
            (ferror nil "Map file: expected DOOM-MAP, found ~S" line))
        ;; Read every table and check the sum before changing any, so a
        ;; bad file leaves the map loaded before it whole.
        (let ((tables (mapcar (function (lambda (var) (read-table s var))) *map-tables*))
              (sum *load-sum*))
          (if (not (= (logand sum 131071) (aref (read-table s (quote *checksum*)) 0)))
              (ferror nil "Map file: numbers sum to ~D, not the file's checksum" sum))
          (setq *load-sum* sum)
          (setq *map-name* (substring line 9))
          (mapc (function set) *map-tables* tables))))
    ;; The things' tables run in parallel, and the blockmap's grid sizes
    ;; the tables lisp/things.lisp makes from it (tools/wad2map writes at
    ;; most 256 cells each way).
    (let ((n (array-length *thing-type*)))
      (unless (and (= n (array-length *thing-x*)) (= n (array-length *thing-y*))
                   (= n (array-length *thing-angle*)) (= n (array-length *thing-flags*)))
        (ferror nil "Map file: the thing tables differ in length")))
    (unless (and (> (array-length *blockmap*) 4)
                 (plusp (aref *blockmap* 2)) (<= (aref *blockmap* 2) 256)
                 (plusp (aref *blockmap* 3)) (<= (aref *blockmap* 3) 256))
      (ferror nil "Map file: a blockmap grid outside 1 to 256 cells each way"))
    ;; Two tables stand for single values.
    (setq *bsp-root* (aref *bsp-root* 0)
          *player-start* (listarray *player-start*)
          *ssector-seen* (make-array (array-length *ssector-first*)))
    (dotimes (i (array-length *ssector-seen*)) (aset -1 *ssector-seen* i))
    (let ((took (- (time:microsecond-time) start)))
      (when report
        (with-open-file (s "OZ: //download//load.text" ':direction ':output)
          (format s "load ~A macroinstructions ~D checksum ~D~%" file took *load-sum*))))))

(defun doom-setup ()
  "Make the sine table and the view buffer; clear the Listener."
  (or *sine* (setq *sine* (make-sine-table)))
  (or *buffer*
      (setq *buffer* (tv:make-window 'tv:window ':superior tv:main-screen
                                     ':left 0 ':top 0
                                     ':width *view-width* ':height *view-height*
                                     ':borders nil ':label nil ':blinker-p nil
                                     ':save-bits t ':deexposed-typeout-action ':permit)))
  (setq *buffer-array* (tv:sheet-bit-array *buffer*))
  (send terminal-io ':clear-input)
  (send terminal-io ':clear-screen))

(defun doom-place (forward turn)
  "Put the viewer FORWARD map units ahead of player 1's start, turned
TURN degrees to the left."
  (let ((angle (logand (+ (truncate (* (third *player-start*) 4096) 360)
                          (truncate (* turn 4096) 360))
                       4095)))
    (set-view (+ (first *player-start*) (ash (* forward (aref *sine* (+ angle 1024))) -10))
              (+ (second *player-start*) (ash (* forward (aref *sine* angle)) -10))
              angle)))

(defun doom-show (&optional (forward 0) (turn 0))
  "Draw one view (see DOOM-PLACE) and report it in OZ: //download//view.text."
  (doom-place forward turn)
  (let ((start (time:microsecond-time)))
    (render-frame)
    (let ((took (- (time:microsecond-time) start)))
      (with-open-file (s "OZ: //download//view.text" ':direction ':output)
        (format s "map ~A view ~D ~D ~D angle ~D lines ~D macroinstructions ~D~%"
                *map-name* *view-x* *view-y* *view-z* *view-angle* *lines-drawn* took)))))

(defun doom-frames (n &optional (forward 0) (turn 0))
  "Draw N frames of one view, for measuring a frame's cost."
  (doom-place forward turn)
  (dotimes (i n) i (render-frame)))
