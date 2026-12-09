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
;;; plane in view space and projected to screen columns, which take the
;;; place of Doom's view angles. The arithmetic is generic: a wall cut by
;;; the near plane beside the viewer projects far off screen, and its
;;; products can become bignums, correct but slower.
;;;
;;; The map comes from a file written by tools/wad2map: (doom-load file),
;;; then (doom-setup) and (doom-show).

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
(defvar *sector-floor*) (defvar *sector-ceiling*)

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
;;; map units, of a point (DX,DY) from the viewer.
(defmacro view-depth (dx dy)
  `(+ (ash (* ,dx *view-cos*) -10) (ash (* ,dy *view-sin*) -10)))
(defmacro view-right (dx dy)
  `(- (ash (* ,dx *view-sin*) -10) (ash (* ,dy *view-cos*) -10)))

;;; PROJECT-LINE's results: the screen columns of the two ends, their
;;; depths after clipping to the near plane, and whether each end was
;;; clipped. ADD-LINE projects a seg and STORE-WALL-RANGE draws from these,
;;; so nothing may project another line in between.
(defvar *sx1* 0) (defvar *sx2* 0) (defvar *tz1* 0) (defvar *tz2* 0)
(defvar *clipped1* nil) (defvar *clipped2* nil)

(defcompiled project-line (x1 y1 x2 y2 box)
  "Project the map line (X1,Y1)-(X2,Y2). Return NIL when all of it is
behind the near plane, leaving its two depths in *TZ1* and *TZ2*.
Otherwise clip it to the near plane, set *SX1* *SX2* *TZ1* *TZ2* and
return T. The line faces the viewer when *SX1* < *SX2*. With BOX true an
end that was clipped projects past the screen edge on its side, so the
columns cover all the line could hide (R_CheckBBox's conservative view)."
  (let* ((dx1 (- x1 *view-x*)) (dy1 (- y1 *view-y*))
         (dx2 (- x2 *view-x*)) (dy2 (- y2 *view-y*))
         (z1 (view-depth dx1 dy1)) (z2 (view-depth dx2 dy2))
         (near *near*))
    (setq *tz1* z1 *tz2* z2)
    (if (and (< z1 near) (< z2 near))
        nil
        (let ((r1 (view-right dx1 dy1)) (r2 (view-right dx2 dy2))
              (clipped1 (< z1 near)) (clipped2 (< z2 near)))
          (cond (clipped1
                 (setq r1 (+ r1 (truncate (* (- r2 r1) (- near z1)) (- z2 z1))) z1 near))
                (clipped2
                 (setq r2 (+ r2 (truncate (* (- r1 r2) (- near z2)) (- z1 z2))) z2 near)))
          (setq *sx1* (if (and box clipped1) -1
                          (+ *center-x* (truncate (* r1 *focal-x*) z1)))
                *sx2* (if (and box clipped2) (1+ *view-width*)
                          (+ *center-x* (truncate (* r2 *focal-x*) z2)))
                *tz1* z1 *tz2* z2 *clipped1* clipped1 *clipped2* clipped2)
          t))))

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

(defcompiled find-post (column)
  "The first solid range that ends at or after COLUMN."
  (let ((last *solid-last*) (i 0))
    (do () ((>= (aref last i) column) i) (setq i (1+ i)))))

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
  (if (> y0 y1)
      (draw-clipped-line x1 y1 x0 y0)
      (let ((ymax (1- *view-height*)))
        (unless (or (< y1 0) (> y0 ymax))
          (when (< y0 0)
            (setq x0 (+ x0 (truncate (* (- x1 x0) (- y0)) (- y1 y0))) y0 0))
          (when (> y1 ymax)
            (setq x1 (+ x1 (truncate (* (- x0 x1) (- y1 ymax)) (- y1 y0))) y1 ymax))
          (setq *lines-drawn* (1+ *lines-drawn*))
          (sys:%draw-line x0 y0 x1 y1 tv:alu-ior t *buffer*)))))

(defcompiled column-y (height x)
  "The screen row of HEIGHT on the current seg's line at column X. The
line projects to a straight line, so the row is linear in the column."
  (let* ((dz (- height *view-z*))
         (y1 (- *center-y* (truncate (* dz *focal-y*) *tz1*)))
         (y2 (- *center-y* (truncate (* dz *focal-y*) *tz2*))))
    (+ y1 (truncate (* (- y2 y1) (- x *sx1*)) (- *sx2* *sx1*)))))

(defcompiled draw-edge (height xa xb)
  "The horizontal edge at HEIGHT along the current seg, columns XA to XB."
  (draw-clipped-line xa (column-y height xa) xb (column-y height xb)))

(defcompiled draw-post (top bottom x)
  "The vertical edge from TOP down to BOTTOM at column X."
  (draw-clipped-line x (column-y top x) x (column-y bottom x)))

(defcompiled store-wall-range (first last)
  "Draw the current seg over columns FIRST to LAST. A one-sided wall gets
its top and bottom edges; a two-sided line gets the edges where floor or
ceiling height changes across it. Vertical edges are drawn at the ends of
its linedef when those columns are in the range."
  (let* ((seg *seg*)
         (front (aref *seg-front* seg)) (back (aref *seg-back* seg))
         (fc (aref *sector-ceiling* front)) (ff (aref *sector-floor* front))
         (ends (aref *seg-ends* seg))
         (xb (min (1+ last) (1- *view-width*)))
         (left (and (= first *sx1*) (not *clipped1*) (not (zerop (logand ends 1)))))
         (right (and (= (1+ last) *sx2*) (< *sx2* *view-width*) (not *clipped2*)
                     (not (zerop (logand ends 2))))))
    (if (minusp back)
        (progn (draw-edge fc first xb) (draw-edge ff first xb)
               (when left (draw-post fc ff first))
               (when right (draw-post fc ff xb)))
        (let ((bc (aref *sector-ceiling* back)) (bf (aref *sector-floor* back)))
          ;; The upper wall, where the far ceiling is lower.
          (unless (= fc bc) (draw-edge fc first xb))
          (when (< bc fc)
            (draw-edge bc first xb)
            (when left (draw-post fc bc first))
            (when right (draw-post fc bc xb)))
          ;; The lower wall, where the far floor is higher.
          (unless (= ff bf) (draw-edge ff first xb))
          (when (> bf ff)
            (draw-edge bf first xb)
            (when left (draw-post bf ff first))
            (when right (draw-post bf ff xb)))))))

(defcompiled add-line (seg)
  "R_AddLine: project SEG, cull it when it faces away or misses the view,
and clip it against the solid walls drawn so far."
  (let ((v1 (aref *seg-v1* seg)) (v2 (aref *seg-v2* seg)))
    (when (project-line (aref *vertex-x* v1) (aref *vertex-y* v1)
                        (aref *vertex-x* v2) (aref *vertex-y* v2) nil)
      (let ((x1 (max *sx1* 0)) (x2 (min *sx2* *view-width*))
            (back (aref *seg-back* seg)))
        (when (< x1 x2)
          (setq *seg* seg)
          (if (minusp back)
              (clip-solid-wall-segment x1 (1- x2))
              (let* ((front (aref *seg-front* seg))
                     (fc (aref *sector-ceiling* front)) (ff (aref *sector-floor* front))
                     (bc (aref *sector-ceiling* back)) (bf (aref *sector-floor* back)))
                (cond ((or (<= bc ff) (>= bf fc))  ; a closed door
                       (clip-solid-wall-segment x1 (1- x2)))
                      ((not (and (= bc fc) (= bf ff)))  ; a window
                       (clip-pass-wall-segment x1 (1- x2)))))))))))

(defcompiled render-subsector (ss)
  "R_Subsector: add each seg of subsector SS."
  (let ((first (aref *ssector-first* ss)))
    (do ((seg first (1+ seg))
         (end (+ first (aref *ssector-count* ss))))
        ((>= seg end))
      (add-line seg))))

(defcompiled point-on-side (x y node)
  "R_PointOnSide: 0 if (X,Y) is on the front (right) of NODE's partition
line, 1 if on the back."
  (let ((nx (aref *node-x* node)) (ny (aref *node-y* node))
        (ndx (aref *node-dx* node)) (ndy (aref *node-dy* node)))
    (cond ((zerop ndx) (if (<= x nx) (if (> ndy 0) 1 0) (if (< ndy 0) 1 0)))
          ((zerop ndy) (if (<= y ny) (if (< ndx 0) 1 0) (if (> ndx 0) 1 0)))
          ;; Products of map-unit values: rarely past a fixnum, and
          ;; exact when they are.
          ((< (* (- y ny) ndx) (* ndy (- x nx))) 0)
          (t 1))))

;;; R_CheckBBox's table: for the viewer's position against a box (left,
;;; inside or right by top, inside or bottom), the two corners that bound
;;; the box as seen, as indexes into top, bottom, left, right.
(defconst *checkcoord*
  (fillarray (make-array 48)
             '(3 0 2 1  3 0 2 0  3 1 2 0  0 0 0 0
               2 0 2 1  0 0 0 0  3 1 3 0  0 0 0 0
               2 0 3 1  2 1 3 1  2 1 3 0  0 0 0 0)))

(defcompiled box-edge-visible (x1 y1 x2 y2)
  "Could anything behind the line (X1,Y1)-(X2,Y2) show between the solid
walls drawn so far?"
  (if (not (project-line x1 y1 x2 y2 t))
      ;; Nearer than the near plane: visible unless clearly behind. A
      ;; viewer on the edge line facing across it sees depths of 0 or,
      ;; rounded down, -1 (Doom: span >= ANG180).
      (or (> *tz1* -2) (> *tz2* -2))
      (or (> *sx1* *sx2*)  ; the viewer is on the line (Doom: span >= ANG180)
          (let ((a (max *sx1* 0)) (b (1- (min *sx2* *view-width*))))
            (and (<= a b)
                 (let ((post (find-post b)))
                   (not (and (>= a (aref *solid-first* post))
                             (<= b (aref *solid-last* post))))))))))

(defcompiled check-bbox (node side)
  "R_CheckBBox: could any of the box of NODE's child SIDE be visible?"
  (let* ((bbox *node-bbox*) (box (+ (* node 8) (* side 4)))
         (vx *view-x*) (vy *view-y*)
         (boxx (cond ((<= vx (aref bbox (+ box 2))) 0)
                     ((< vx (aref bbox (+ box 3))) 1)
                     (t 2)))
         (boxy (cond ((>= vy (aref bbox box)) 0)
                     ((> vy (aref bbox (+ box 1))) 1)
                     (t 2)))
         (k (* 4 (+ (* boxy 4) boxx)))
         (cc *checkcoord*))
    (or (= k 20)  ; the viewer is inside the box
        (box-edge-visible (aref bbox (+ box (aref cc k)))
                          (aref bbox (+ box (aref cc (+ k 1))))
                          (aref bbox (+ box (aref cc (+ k 2))))
                          (aref bbox (+ box (aref cc (+ k 3))))))))

(defcompiled render-bsp-node (bspnum)
  "R_RenderBSPNode: draw the subtree BSPNUM front to back, skipping a
back half whose box is hidden."
  (if (minusp bspnum)
      (render-subsector (- -1 bspnum))
      (let ((side (point-on-side *view-x* *view-y* bspnum)))
        (render-bsp-node (aref *node-child* (+ (* 2 bspnum) side)))
        (when (check-bbox bspnum (- 1 side))
          (render-bsp-node (aref *node-child* (+ (* 2 bspnum) (- 1 side))))))))

(defcompiled point-sector (x y)
  "R_PointInSubsector: the sector of the subsector holding (X,Y)."
  (do ((n *bsp-root* (aref *node-child* (+ (* 2 n) (point-on-side x y n)))))
      ((minusp n) (aref *seg-front* (aref *ssector-first* (- -1 n))))))

(defcompiled render-frame ()
  "Clear the view, draw the map from the viewer and show it at the top
left of the Listener."
  (let ((buffer *buffer*) (array *buffer-array*))
    (bitblt tv:alu-andca *view-width* *view-height* array 0 0 array 0 0)
    (clear-clip-segs)
    (tv:prepare-sheet (buffer)
      (render-bsp-node *bsp-root*))
    (send terminal-io ':bitblt tv:alu-seta *view-width* *view-height* array 0 0 0 0)))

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
    *node-bbox* *node-child* *sector-floor* *sector-ceiling*
    *bsp-root* *player-start*))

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

(defun doom-load (file)
  "Load the map FILE; report the macroinstructions it took and the sum
of its numbers in OZ: //download//load.text."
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
    ;; Two tables stand for single values.
    (setq *bsp-root* (aref *bsp-root* 0)
          *player-start* (listarray *player-start*))
    (let ((took (- (time:microsecond-time) start)))
      (with-open-file (s "OZ: //download//load.text" ':direction ':output)
        (format s "load ~A macroinstructions ~D checksum ~D~%" file took *load-sum*)))))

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
  (setq *lines-drawn* 0)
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
