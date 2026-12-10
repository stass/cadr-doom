;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; A view of a Doom map as its edges, white on black, hidden lines removed.
;;;
;;; The walk is linuxdoom-1.10's renderer front end translated into
;;; Zetalisp: R_RenderBSPNode, R_PointOnSide, R_CheckBBox, R_Subsector,
;;; R_AddLine, R_ClipSolidWallSegment and R_ClipPassWallSegment (r_bsp.c,
;;; r_main.c). Where Doom fills wall columns (R_StoreWallRange,
;;; R_RenderSegLoop, r_segs.c) this draws, column by column, the edges
;;; where walls meet floors, ceilings and each other, inside the rows
;;; nearer walls left open (r_plane.c's ceilingclip and floorclip).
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
  "Define NAME compiled. Loaded from source, the DEFUN is interpreted, so
NAME is compiled at load time; compiled by tools/compile-qfasl, the DEFUN
is already compiled and the test skips COMPILE, which cannot compile a
function that has no interpreted definition."
  `(progn (defun ,name ,args ,@body)
          (or (compiled-function-p #',name) (compile ',name))))

;;; The view: Doom's full-screen 320x200 view (as with the status bar
;;; hidden) scaled by 1.2 to 768x576 screen pixels, with its 90 degree
;;; field of view, drawn in 256 columns of *COLUMN-WIDTH* screen pixels
;;; and 288 rows of *PIXEL*; the status bar goes under it, not over it.
;;; The projection does not depend on the height: a taller view shows
;;; more above and below, as Doom's full screen shows more than its
;;; 320x168 view over the bar. Doom's pixels
;;; were 1.2 times taller than wide on a 4:3 monitor; the CADR's are
;;; square, so heights scale by 1.2 more. Rows and sprites keep the
;;; finer 384-column grid's size (a picture pixel 1.2 rows high and 2.4
;;; screen pixels wide at the nearest size); only the walls' columns
;;; are coarser, which takes a third of the column work away.
(defconst *view-width* 256 "Columns.")
(defconst *view-height* 288 "Rows.")
(defconst *center-x* 128)
(defconst *center-y* (// *view-height* 2))
(defconst *focal-x* 128)
(defconst *focal-y* 230)
(defconst *column-width* 3 "Screen pixels across a column.")
(defconst *pixel* 2 "Screen pixels down a row, and each way a picture's view pixel; shifts by 1 assume 2.")
(defconst *screen-width* (* *view-width* *column-width*) "The view's width on the screen.")
(defconst *near* 4 "Lines nearer than this (map units) in depth are clipped.")
(defconst *eye-height* 41 "VIEWHEIGHT: the eye above the floor.")

;;; The map (see tools/wad.rb for each table's meaning). A node child or
;;; *BSP-ROOT* that is negative names subsector (- -1 child).
(defvar *map-name*) (defvar *bsp-root*) (defvar *player-start*)
(defvar *vertex-x*) (defvar *vertex-y*)
(defvar *seg-v1*) (defvar *seg-v2*) (defvar *seg-front*) (defvar *seg-back*)
(defvar *seg-ends*)
(defvar *seg-x1*) (defvar *seg-y1*) (defvar *seg-x2*) (defvar *seg-y2*) ; each seg's ends, made at load
(defvar *ssector-first*) (defvar *ssector-count*)
(defvar *node-x*) (defvar *node-y*) (defvar *node-dx*) (defvar *node-dy*)
(defvar *node-bbox*) (defvar *node-child*)
(defvar *sector-floor*) (defvar *sector-ceiling*) (defvar *sector-tag*)
(defvar *sector-sky*) ; 1 where the ceiling shows the sky
(defvar *line-v1*) (defvar *line-v2*) (defvar *line-flags*) (defvar *line-special*)
(defvar *line-tag*) (defvar *line-front*) (defvar *line-back*) (defvar *blockmap*)
(defvar *thing-type*) (defvar *thing-x*) (defvar *thing-y*) (defvar *thing-angle*)
(defvar *thing-flags*)
(defvar *sector-special*) ; Doom's sector specials: 9 marks a secret

;;; The frame being drawn.
(defvar *frame-number* 0)
(defvar *sprites* nil "True once lisp/sprites.lisp has loaded pictures: the walk notes things.")
(defvar *ss-things-frame* nil "Per subsector, the frame its things were listed for (lisp/sprites.lisp).")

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
;;; still fall off screen; STORE-WALL-RANGE draws only the open rows.)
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
           (setq *sx1* (+ *center-x* (// (* r1 *focal-x*) z1))
                 *sx2* (+ *center-x* (// (* r2 *focal-x*) z2))
                 *tz1* z1 *tz2* z2 *clipped1* nil *clipped2* nil)
           t)
         (project-clipped z1 r1 z2 r2 ,box))))

(defcompiled project-clipped (z1 r1 z2 r2 box)
  "PROJECT-LINE for a line not wholly in view."
  (let* ((near *near*) (cut1 (< z1 near)) (cut2 (< z2 near)))
    (cond ((and cut1 cut2))  ; wholly behind: culled below
          (cut1 (setq r1 (+ r1 (// (* (- r2 r1) (- near z1)) (- z2 z1))) z1 near))
          (cut2 (setq r2 (+ r2 (// (* (- r1 r2) (- near z2)) (- z1 z2))) z2 near)))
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
                              ((minusp l1) (setq side1 t cz1 (if box z1 (+ z1 (// (* (- z2 z1) l1) (- l1 l2))))) 0)
                              ((minusp g1) (setq side1 t cz1 (if box z1 (+ z1 (// (* (- z2 z1) g1) (- g1 g2)))))
                               *view-width*)
                              (t (+ *center-x* (// (* r1 *focal-x*) z1))))
                  *sx2* (cond ((and box cut2) (1+ *view-width*))
                              ((minusp l2) (setq side2 t cz2 (if box z2 (+ z2 (// (* (- z1 z2) l2) (- l2 l1))))) 0)
                              ((minusp g2) (setq side2 t cz2 (if box z2 (+ z2 (// (* (- z1 z2) g2) (- g2 g1)))))
                               *view-width*)
                              (t (+ *center-x* (// (* r2 *focal-x*) z2))))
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

;;; Drawing: the view as its edges, white on black, with hidden lines
;;; removed by construction. Walls come front to back (the BSP walk), and
;;; per column *CEILING-CLIP* and *FLOOR-CLIP* (r_plane.c's ceilingclip
;;; and floorclip) bound the rows still open: those no nearer wall, floor
;;; or ceiling covers. A wall plots its edges only inside its columns'
;;; open rows and then narrows them as R_RenderSegLoop (r_segs.c) does,
;;; so nothing drawn after it can show through it. A solid wall's
;;; columns go to solidsegs (above), which keeps the walk out of them and
;;; tells the sprites they are closed; their clip values stay as they were.
;;;
;;; The current seg is *SEG*, projected by PROJECT-LINE; ADD-LINE sets
;;; *SEG-SOLID* when it hides all behind it (a one-sided wall or a closed
;;; door).
(defvar *seg* 0)
(defvar *seg-solid* nil)
(defvar *buffer* nil "An unexposed window whose bit array holds the view.")
(defvar *buffer-array* nil)
(defvar *lines-drawn* 0 "Edges and posts drawn this frame.")
(defvar *ceiling-clip* (make-array *view-width*) "Per column, the lowest row closed from above, unless solidsegs covers the column (then it is closed whatever this says).")
(defvar *floor-clip* (make-array *view-width*) "Per column, the highest row closed from below, unless solidsegs covers the column. In a closed column the two may cross.")
(defvar *open-ceiling* (fillarray (make-array *view-width*) '(-1)) "*CEILING-CLIP* at the start of a frame.")
(defvar *open-floor* (fillarray (make-array *view-width*) (list *view-height*)) "*FLOOR-CLIP* at the start.")

(defmacro plot-span (x r0 r1)
  "Plot rows R0 to R1 (R0 <= R1, both on the view) of view column X white."
  `(progn (setq *lines-drawn* (1+ *lines-drawn*))
          (sys:%draw-rectangle 3 (ash (1+ (- ,r1 ,r0)) 1) (* ,x 3) (ash ,r0 1)
                               tv:alu-andca *buffer*)))

(defcompiled draw-edge (x0 r0 x1 r1)
  "Draw an edge white from view column X0, row R0 to column X1, row R1,
as thick as a row: two screen lines, one under the other. An edge's run
moves at most a row a column, so on the screen it is never steeper than
2 in 3."
  (setq *lines-drawn* (1+ *lines-drawn*))
  (let ((buffer *buffer*) (h0 (* x0 3)) (v0 (ash r0 1)) (h1 (+ (* x1 3) 2)) (v1 (ash r1 1)))
    (sys:%draw-line h0 v0 h1 v1 tv:alu-andca t buffer)
    (sys:%draw-line h0 (1+ v0) h1 (1+ v1) tv:alu-andca t buffer)))

;;; STORE-WALL-RANGE's column loops are open coded for each kind of seg
;;; (WINDOW-COLUMNS), so their variables are all bound once, in
;;; STORE-WALL-RANGE (a compiled function has at most 64 local slots, and
;;; each binding takes its own): X the column, CL and FL its clip values
;;; (its open rows lie strictly between them, as they were before this
;;; seg), YT YB YH YL the edges' rows there, NCL its new ceiling clip.

(defcompiled plot-between (x p r cl fl)
  "Plot the rows of column X a steep edge crosses from row P (where it
was one column before) to row R, those strictly between CL and FL."
  (let ((a (if (< p r) (1+ p) r)) (b (if (> p r) (1- p) r)))
    (if (<= a cl) (setq a (1+ cl)))
    (if (>= b fl) (setq b (1- fl)))
    (if (<= a b) (plot-span x a b))))

(defmacro edge-step (start start-row prev row steep back &optional shallow)
  "Step an edge into column X, where its row is the variable ROW. START
and START-ROW are where the edge's open run began (-1: none); BACK
computes its row one column before. Where the edge is open, the run goes
on or starts; elsewhere the run so far is drawn as one line and ends. A
shallow edge (STEEP nil: at most a row a column) needs nothing more. A
steep one keeps its row one column before in PREV (at the seg's first
column, its own row there): a run goes on only where the edge moved at
most a row, and elsewhere its rows between PREV and ROW are plotted in
column X, the open ones only, so it cannot cross a nearer wall between
columns. With SHALLOW true the edge is known shallow and STEEP is not
tested."
  (let ((shallow-step
          `(if (and (> ,row cl) (< ,row fl))
               (if (minusp ,start) (setq ,start x ,start-row ,row))
               (when (>= ,start 0)
                 (draw-edge ,start ,start-row (1- x) ,back)
                 (setq ,start -1)))))
    (if shallow
        shallow-step
        `(if ,steep
             (progn
               (if (and (> ,row cl) (< ,row fl) (< (- ,row ,prev) 2) (> (- ,row ,prev) -2))
                   (if (minusp ,start) (setq ,start x ,start-row ,row))
                   (progn
                     (when (>= ,start 0)
                       (draw-edge ,start ,start-row (1- x) ,prev)
                       (setq ,start -1))
                     (plot-between x ,prev ,row cl fl)))
               (setq ,prev ,row))
             ,shallow-step))))

(defmacro edge-end (start start-row last row)
  "Draw an edge's run START, START-ROW still open at column LAST, where
its row is ROW."
  `(if (>= ,start 0) (draw-edge ,start ,start-row ,last ,row)))

(defcompiled post (x top bottom cl fl)
  "Plot column X's rows from TOP to BOTTOM that lie strictly between its
clip values CL and FL: a vertical edge."
  (let ((a (max top (1+ cl))) (b (min bottom (1- fl))))
    (if (<= a b) (plot-span x a b))))

(defmacro row-fraction (height tz vz)
  "The row of HEIGHT at depth TZ from an eye at height VZ, in 1024ths of
a row."
  `(let ((n (* (- ,height ,vz) *focal-y*)) (tz ,tz))
     (- (ash *center-y* 10)
        ;; N/TZ in 1024ths, truncated: one divide while N * 1024 stays a
        ;; fixnum, else the whole rows and the fraction apart (the same
        ;; quotient: truncation rounds both toward zero).
        (if (and (< n 16384) (> n -16384))
            (// (ash n 10) tz)
            (let ((q (// n tz)))
              (+ (ash q 10) (// (ash (- n (* q tz)) 10) tz)))))))

(defmacro both-sky (front back)
  "True when sectors FRONT and BACK are both open to the sky."
  `(and (= 1 (aref *sector-sky* ,front)) (= 1 (aref *sector-sky* ,back))))

(defvar *edge-step* 0 "EDGE-ROWS' second result.")

(defcompiled edge-rows (height first)
  "HEIGHT's row on the current seg at column FIRST, in 1024ths of a row;
its change a column goes to *EDGE-STEP*. A projected edge is straight,
so its row steps evenly between the seg's ends (R_StoreWallRange's
topfrac and topstep)."
  (let* ((sx1 *sx1*) (vz *view-z*)
         (y1 (row-fraction height *tz1* vz)) (y2 (row-fraction height *tz2* vz))
         (step (// (- y2 y1) (- *sx2* sx1))))
    (setq *edge-step* step)
    (+ y1 (* step (- first sx1)))))

(defmacro steep (step)
  "True when an edge stepping STEP 1024ths of a row a column can move
more than a row from one column to the next."
  `(> (abs ,step) 1024))

;;; STORE-WALL-RANGE's lean loop writes the clips this loop would for a
;;; range whose decisions do not change; its entry conditions follow the
;;; clip rules here, and change with them.
(defmacro window-columns (top bottom shallow)
  "STORE-WALL-RANGE's column loop for a two-sided seg, open coded for one
kind of its top and its bottom: TOP is NIL (no ceiling edge), EDGE or
UPPER (the edge and an upper wall's bottom), BOTTOM NIL, EDGE or LOWER;
SHALLOW true when no edge is steep. Each column draws the edges and then
narrows its open rows: the new clip values come from the rows inside the
front ceiling and floor (R_RenderSegLoop's yl and yh) and the upper and
lower walls. They only ever narrow, so a column already closed stays
closed and needs no test."
  `(do () ((> x last))
     (setq cl (aref cclip x) fl (aref fclip x) yt (ash ty -10) yb (ash by -10)
           ,@(if (eq top 'upper) '(yh (ash hy -10)))
           ,@(if (eq bottom 'lower) '(yl (ash ly -10))))
     ,@(if top `((edge-step ts tr pt yt tsteep (ash (- ty tstep) -10) ,shallow)))
     ,@(if bottom `((edge-step bs br pb yb bsteep (ash (- by bstep) -10) ,shallow)))
     ,@(if (eq top 'upper) `((edge-step hs hr ph yh hsteep (ash (- hy hstep) -10) ,shallow)))
     ,@(if (eq bottom 'lower) `((edge-step ls lr pl yl lsteep (ash (- ly lstep) -10) ,shallow)))
     (setq ncl ,(if (eq top 'upper)
                      ;; YT is the edge's row; O the first open row under it.
                      '(progn (setq o (if (> yt cl) yt (1+ cl)) mid (if (>= yh fl) (1- fl) yh))
                              (if (>= mid o) mid (1- o)))
                      '(if (> yt cl) yt cl)))
     (aset ncl cclip x)
     (aset ,(if (eq bottom 'lower)
                  ;; O: the last open row above the floor's edge.
                  '(progn (setq o (if (< yb fl) yb (1- fl)) mid (if (<= yl ncl) (1+ ncl) yl))
                          (if (<= mid o) mid (1+ o)))
                  '(if (< yb fl) yb fl))
           fclip x)
     (setq ty (+ ty tstep) by (+ by bstep)
           ,@(if (eq top 'upper) '(hy (+ hy hstep)))
           ,@(if (eq bottom 'lower) '(ly (+ ly lstep)))
           x (1+ x))))

(defmacro end-posts (column)
  "STORE-WALL-RANGE's vertical edges at a linedef's end in COLUMN, before
its open rows narrow: a solid wall's, an upper wall's and a lower wall's
sides, their rows those of column FIRST stepped on."
  `(progn
     (setq x ,column cl (aref cclip x) fl (aref fclip x) o (- x first)
           yt (ash (+ ty (* o tstep)) -10) yb (ash (+ by (* o bstep)) -10))
     (if solid (post x yt yb cl fl))
     (if upper (post x yt (ash (+ hy (* o hstep)) -10) cl fl))
     (if lower (post x (ash (+ ly (* o lstep)) -10) yb cl fl))
     (setq x first)))

(defmacro solid-columns (shallow)
  "STORE-WALL-RANGE's column loop for a solid seg: its top and bottom
edges; SHALLOW true when neither is steep. Its columns' clip values stay:
solidsegs covers them once the seg is drawn."
  `(do () ((> x last))
     (setq cl (aref cclip x) fl (aref fclip x) yt (ash ty -10) yb (ash by -10))
     (edge-step ts tr pt yt tsteep (ash (- ty tstep) -10) ,shallow)
     (edge-step bs br pb yb bsteep (ash (- by bstep) -10) ,shallow)
     (setq ty (+ ty tstep) by (+ by bstep) x (1+ x))))

(defmacro window-kinds (shallow)
  "WINDOW-COLUMNS for the current seg's kind of top and bottom."
  `(cond (upper (cond (lower (window-columns upper lower ,shallow))
                      (bottom-edge (window-columns upper edge ,shallow))
                      (t (window-columns upper nil ,shallow))))
         (top-edge (cond (lower (window-columns edge lower ,shallow))
                         (bottom-edge (window-columns edge edge ,shallow))
                         (t (window-columns edge nil ,shallow))))
         (lower (window-columns nil lower ,shallow))
         (bottom-edge (window-columns nil edge ,shallow))
         (t (window-columns nil nil ,shallow))))

(defmacro lean-window-loop (write-c write-f bounds)
  "STORE-WALL-RANGE's lean loop, for a solid or a two-sided seg: step X
from its column to LAST, stopping at the first column whose clips leave
the bounds; write the ceiling clip from the row sum E1 (step S1) when
WRITE-C, the floor clip from E2 (step S2) when WRITE-F. The bounds, set
by STORE-WALL-RANGE: a ceiling clip below CL and a floor clip above FL
(the open lines' least and greatest rows); with BOUNDS ALL also a
ceiling clip at or below NCL (the greatest row of the top line taken as
above the clip) and a floor clip at or above MID (the least row of the
bottom line taken as below it). BOUNDS OPEN leaves NCL and MID out when
no line set them. Uses STORE-WALL-RANGE's locals X LAST CCLIP FCLIP CL
FL NCL MID A B E1 S1 E2 S2."
  `(do () ((> x last))
     ,(if (eq bounds 'open)
          '(if (or (>= (aref cclip x) cl) (<= (aref fclip x) fl)) (return nil))
          '(progn (setq a (aref cclip x) b (aref fclip x))
                  (if (or (>= a cl) (< a ncl) (<= b fl) (> b mid)) (return nil))))
     ,@(if write-c '((aset (ash e1 -10) cclip x) (setq e1 (+ e1 s1))))
     ,@(if write-f '((aset (ash e2 -10) fclip x) (setq e2 (+ e2 s2))))
     (setq x (1+ x))))

(defcompiled store-wall-range (first last)
  "R_StoreWallRange and R_RenderSegLoop: draw the current seg's edges over
columns FIRST to LAST where they lie in each column's open rows, then
narrow those rows. The edges: the front ceiling's and floor's where they
meet the seg (on a two-sided line only where the height changes), the
bottom of an upper wall and the top of a lower wall, each drawn as a
line over each run of columns where it is open, and vertical edges at
the linedef's ends. A solid seg leaves its columns to solidsegs, which
then covers them (the sprites read it too). A two-sided one closes the
rows above its upper wall or, without one, down to its front ceiling's
edge, and the rows below its lower wall or, without one, up to its front
floor's edge.

Each edge's row steps by a sum a column, kept in 1024ths so that its
whole row is one shift: TY and BY give the top and bottom rows (the
ceiling's edge rounded down into the open rows, the floor's rounded up),
HY and LY the upper wall's bottom and the lower wall's top. Where the
front ceiling or floor has no edge, TY and BY give the row above it or
below it instead: the rows a column keeps closed, where an edge would
close its own row too.

Before the column loop, a lean loop takes most ranges. When no edge is
steep and the range has two columns or more, the first column's state
is taken for the range's: each edge's line open there (its row strictly
between the clips), the top line at or above the ceiling clip, the
bottom line at or below the floor clip; any other state goes to the
column loop. The lines' rows at the range's two ends bound their rows
in every column between, and with an upper or lower wall the lines
keep their order by a whole row at both ends, so that the new clips
are the plain ones. A column of the lean loop then only tests its
clips against those bounds and writes the new clips from the running
row sums. If every column passes, each open edge is drawn as one line
over the range. The first column that fails hands over: the row sums
step on to it, each open edge's run is taken as begun at FIRST, and the
column loop does the rest, so the result is the column loop's."
  (let* ((seg *seg*) (solid *seg-solid*)
         (front (aref *seg-front* seg)) (back (aref *seg-back* seg))
         (bc (if (minusp back) 0 (aref *sector-ceiling* back)))
         (bf (if (minusp back) 0 (aref *sector-floor* back)))
         ;; Doom's sky hack: between two sectors open to the sky the
         ;; front ceiling counts as the back's, so no upper wall stands
         ;; in the sky.
         (fc (if (and (>= back 0) (both-sky front back)) bc (aref *sector-ceiling* front)))
         (ff (aref *sector-floor* front))
         (top-edge (or solid (not (= fc bc))))
         (bottom-edge (or solid (not (= ff bf))))
         (upper (and (not solid) (< bc fc) (> bc ff)))
         (lower (and (not solid) (> bf ff) (< bf fc)))
         (ends (aref *seg-ends* seg))
         (cclip *ceiling-clip*) (fclip *floor-clip*)
         ;; Per edge (top, bottom, high, low): its row sum and the change
         ;; a column, whether it is steep, its row one column before
         ;; (steep edges only), and the start column and row of its open
         ;; run (-1: none).
         (ty (edge-rows fc first)) (tstep *edge-step*) (tsteep (steep tstep))
         (by (edge-rows ff first)) (bstep *edge-step*) (bsteep (steep bstep))
         (hy 0) (hstep 0) (hsteep nil) (ly 0) (lstep 0) (lsteep nil)
         (pt 0) (ts -1) (tr 0) (pb 0) (bs -1) (br 0)
         (ph 0) (hs -1) (hr 0) (pl 0) (ls -1) (lr 0)
         ;; The column loops' variables (see WINDOW-COLUMNS).
         (x first) (cl 0) (fl 0) (yt 0) (yb 0) (yh 0) (yl 0) (ncl 0) (mid 0) (o 0)
         (a 0) (b 0) (fast nil) (tk nil) (bk nil) (e1 0) (s1 0) (e2 0) (s2 0) (wc nil) (wf nil))
    (if upper (setq hy (edge-rows bc first) hstep *edge-step* hsteep (steep hstep)))
    (if lower (setq ly (+ (edge-rows bf first) 1023) lstep *edge-step* lsteep (steep lstep)))
    (setq ty (+ ty (if top-edge 1023 -1)) by (if bottom-edge by (+ by 1024)))
    (setq pt (ash ty -10) pb (ash by -10) ph (ash hy -10) pl (ash ly -10))
    ;; The vertical edges at the linedef's ends, before their columns'
    ;; open rows narrow; their rows are those of column FIRST stepped on.
    (if (and (= first *sx1*) (not *clipped1*) (not (zerop (logand ends 1)))) (end-posts first))
    (if (and (= last (1- *sx2*)) (not *clipped2*) (not (zerop (logand ends 2)))) (end-posts last))
    (setq o (- last first))
    (setq fast
          (and (not tsteep) (not bsteep) (not hsteep) (not lsteep) (plusp o)
               (progn
                 ;; A B: the first column's clips. CL FL: the least and
                 ;; greatest row of the lines taken as open. NCL: the
                 ;; ceiling line's greatest row when it is above the clip.
                 ;; MID: the floor line's least row when it is below.
                 ;; Each starts past any row, so that a bound no line
                 ;; sets never fails a column: then NCL and MID stay
                 ;; at -100000 and 100000, and only CL and FL are tested.
                 ;; YT YB YH YL: each line's row at LAST.
                 (setq a (aref cclip first) b (aref fclip first)
                       yt (ash (+ ty (* tstep o)) -10) yb (ash (+ by (* bstep o)) -10)
                       cl 100000 fl -100000 ncl -100000 mid 100000)
                 t)
               (cond ((and (> pt a) (< pt b)) (setq tk t cl (min pt yt) fl (max pt yt)) t)
                     ((<= pt a) (setq ncl (max pt yt)) t))
               (cond ((and (> pb a) (< pb b)) (setq bk t cl (min cl pb yb) fl (max fl pb yb)) t)
                     ((>= pb b) (setq mid (min pb yb)) t))
               (or (not upper)
                   (progn (setq yh (ash (+ hy (* hstep o)) -10))
                          (and (> ph a) (< ph b)
                               ;; The upper wall's line below the top line,
                               ;; so the new ceiling clip is the former's
                               ;; (a whole row: more than YH >= YT needs).
                               (or (not tk)
                                   (and (>= (- hy ty) 1024)
                                        (>= (- (+ hy (* hstep o)) (+ ty (* tstep o))) 1024)))
                               (progn (setq cl (min cl ph yh) fl (max fl ph yh)) t))))
               (or (not lower)
                   (progn (setq yl (ash (+ ly (* lstep o)) -10))
                          (and (> pl a) (< pl b)
                               ;; The lower wall's line above the bottom
                               ;; line, so the new floor clip is the
                               ;; former's: YL <= YB.
                               (or (not bk)
                                   (and (>= by ly) (>= (+ by (* bstep o)) (+ ly (* lstep o)))))
                               ;; ... and a whole row below the line that
                               ;; sets the new ceiling clip (the upper
                               ;; wall's, else the open top line's): the
                               ;; column loop needs YL > the new clip.
                               (cond (upper (and (>= (- ly hy) 1024)
                                                 (>= (- (+ ly (* lstep o)) (+ hy (* hstep o))) 1024)))
                                     (tk (and (>= (- ly ty) 1024)
                                              (>= (- (+ ly (* lstep o)) (+ ty (* tstep o))) 1024)))
                                     (t t))
                               (progn (setq cl (min cl pl yl) fl (max fl pl yl)) t))))))
    ;; The lean loop: X runs on while each column's clips stay in the
    ;; bounds. A solid seg writes no clips (solidsegs covers its
    ;; columns); a two-sided one writes the ceiling clip from the upper
    ;; wall's line, or the top line when it is open, and the floor clip
    ;; likewise.
    (when fast
      (cond (solid
             (if (and (= ncl -100000) (= mid 100000))
                 (lean-window-loop nil nil open)
                 (lean-window-loop nil nil all)))
            (t
             (setq wc (or upper tk) wf (or lower bk))
             (if upper (setq e1 hy s1 hstep) (setq e1 ty s1 tstep))
             (if lower (setq e2 ly s2 lstep) (setq e2 by s2 bstep))
             (cond ((and wc wf)
                    (if (and (= ncl -100000) (= mid 100000))
                        (lean-window-loop t t open)
                        (lean-window-loop t t all)))
                   (wc (lean-window-loop t nil all))
                   (wf (lean-window-loop nil t all))
                   (t (lean-window-loop nil nil all)))))
      (cond ((> x last)
             (if (and tk top-edge) (draw-edge first pt last yt))
             (if (and bk bottom-edge) (draw-edge first pb last yb))
             (if upper (draw-edge first ph last yh))
             (if lower (draw-edge first pl last yl)))
            (t
             ;; Column X differs: the column loop goes on from it, each
             ;; open edge's run begun at FIRST.
             (setq fast nil)
             (when (> x first)
               (setq o (- x first))
               (setq ty (+ ty (* tstep o)) by (+ by (* bstep o))
                     hy (+ hy (* hstep o)) ly (+ ly (* lstep o)))
               (if (and tk top-edge) (setq ts first tr pt))
               (if (and bk bottom-edge) (setq bs first br pb))
               (if upper (setq hs first hr ph))
               (if lower (setq ls first lr pl))))))
    (if (not fast)
        (if solid
            (if (or tsteep bsteep) (solid-columns nil) (solid-columns t))
            (if (or tsteep bsteep hsteep lsteep) (window-kinds nil) (window-kinds t))))
    (edge-end ts tr last (ash (- ty tstep) -10)) (edge-end bs br last (ash (- by bstep) -10))
    (edge-end hs hr last (ash (- hy hstep) -10)) (edge-end ls lr last (ash (- ly lstep) -10))))

(defmacro add-line (seg)
  "R_AddLine: cull SEG when it faces away or shows nothing, project it,
cull it when it misses the view, and clip it against the solid walls
drawn so far. A macro: RENDER-BSP-NODE's loop over a subsector's segs
holds it, so a seg facing away, about half of those offered, costs no
call."
  `(let* ((seg ,seg)
          (x1 (aref *seg-x1* seg)) (y1 (aref *seg-y1* seg))
          (x2 (aref *seg-x2* seg)) (y2 (aref *seg-y2* seg))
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
                  (setq *seg* seg *seg-solid* (eq kind 'solid))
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

(defcompiled check-bbox (node side)
  "R_CheckBBox: could any of the box of NODE's child SIDE show between
the solid walls drawn so far? The line between the two corners that
bound the box as seen stands for the box. The corners are Doom's
checkcoord table's, picked by comparing the viewer with the box's
sides: left of, between or right of the left and right sides, and
above, between or below the top and bottom. The corners start as
left-bottom and right-top, the viewer below and right of the box, and
each other case changes those that differ."
  (let* ((bbox *node-bbox*) (box (+ (ash node 3) (ash side 2)))
         (vx *view-x*) (vy *view-y*)
         (top (aref bbox box)) (bottom (aref bbox (+ box 1)))
         (left (aref bbox (+ box 2))) (right (aref bbox (+ box 3)))
         (x1 left) (y1 bottom) (x2 right) (y2 top) (inside nil))
    (cond ((<= vx left)
           (cond ((>= vy top) (setq x1 right y1 top x2 left y2 bottom))
                 ((> vy bottom) (setq y1 top x2 left y2 bottom))
                 (t (setq y1 top y2 bottom))))
          ((< vx right)
           (cond ((>= vy top) (setq x1 right y1 top x2 left))
                 ((> vy bottom) (setq inside t))
                 (t (setq y2 bottom))))
          (t
           (cond ((>= vy top) (setq x1 right x2 left))
                 ((> vy bottom) (setq x1 right)))))
    (if inside
        t
        (let* ((dx1 (- x1 vx))
               (dy1 (- y1 vy))
               (dx2 (- x2 vx))
               (dy2 (- y2 vy))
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
A subsector's segs go to ADD-LINE in turn (R_Subsector). The front
child is drawn by a call and the back child by going round the loop."
  (do () (nil)
    (cond ((screen-full) (return nil))
          ((minusp bspnum)
           (if (and *sprites* (= (aref *ss-things-frame* (- -1 bspnum)) *frame-number*))
               (add-sprites (- -1 bspnum)))
           (let ((first (aref *ssector-first* (- -1 bspnum))))
             (do ((seg first (1+ seg))
                  (end (+ first (aref *ssector-count* (- -1 bspnum)))))
                 ((>= seg end))
               (add-line seg)))
           (return nil))
          (t (let ((side (point-on-side *view-x* *view-y* bspnum)))
               (render-bsp-node (aref *node-child* (+ bspnum bspnum side)))
               (if (check-bbox bspnum (- 1 side))
                   (setq bspnum (aref *node-child* (+ bspnum bspnum (- 1 side))))
                   (return nil)))))))

(defcompiled point-subsector (x y)
  "R_PointInSubsector: the subsector holding (X,Y)."
  (do ((n *bsp-root* (aref *node-child* (+ (* 2 n) (point-on-side x y n)))))
      ((minusp n) (- -1 n))))

(defcompiled point-sector (x y)
  "The sector of the subsector holding (X,Y)."
  (aref *seg-front* (aref *ssector-first* (point-subsector x y))))

;;; With lisp/sprites.lisp loaded, the walk notes the things it reaches:
;;; CLEAR-SPRITES (R_ClearSprites) at the start of a frame, ADD-SPRITES
;;; (R_AddSprites) as it reaches each subsector, before its walls.

(defcompiled render-view ()
  "Clear the view to black, open every column, and draw the map from the
viewer into the view buffer."
  (let ((buffer *buffer*))
    (copy-array-contents *open-ceiling* *ceiling-clip*)
    (copy-array-contents *open-floor* *floor-clip*)
    (clear-clip-segs)
    (setq *lines-drawn* 0 *frame-number* (1+ *frame-number*))
    (if *sprites* (clear-sprites))
    (tv:prepare-sheet (buffer)
      (sys:%draw-rectangle *screen-width* (* *view-height* *pixel*) 0 0 tv:alu-ior buffer)
      (render-bsp-node *bsp-root*))))

;;; The screen during play: a window over the whole main screen, black,
;;; with the view at *VIEW-LEFT*, *VIEW-TOP* and the status bar under it.
(defconst *status-height* 92 "The status bar's height in screen pixels (tools/status_bar.rb).")
(defvar *play-window* nil)
(defvar *view-left* 0)
(defvar *view-top* 0)

(defcompiled show-view ()
  "Copy the view buffer onto the play window."
  (send *play-window* ':bitblt tv:alu-seta *screen-width* (* *view-height* *pixel*)
        *buffer-array* 0 0 *view-left* *view-top*))

(defcompiled render-frame ()
  "Draw the map from the viewer and show it."
  (render-view)
  (show-view))

(defun play-screen-on ()
  "Expose and select the play window, black all over: the keys go to it."
  (send *play-window* ':expose)
  (send *play-window* ':select)
  (let ((w *play-window*))
    ;; Text white on black.
    (send w ':set-char-aluf tv:alu-andca)
    (send w ':set-erase-aluf tv:alu-ior)
    (tv:prepare-sheet (w)
      (sys:%draw-rectangle (tv:sheet-inside-width w) (tv:sheet-inside-height w) 0 0 tv:alu-ior w))))

(defun who-line-hide ()
  "Stop the who-line's updates (TV:INHIBIT-WHO-LINE) and black it out, so
play has the whole screen. WHO-LINE-RESTORE undoes it."
  (setq tv:inhibit-who-line t)
  (let ((w tv:who-line-screen))
    (tv:prepare-sheet (w)
      (sys:%draw-rectangle (tv:sheet-width w) (tv:sheet-height w) 0 0 tv:alu-ior w))))

(defun who-line-restore (inhibited)
  "Put TV:INHIBIT-WHO-LINE back to INHIBITED, its value before
WHO-LINE-HIDE, and redraw all of the who-line."
  (setq tv:inhibit-who-line inhibited)
  (tv:who-line-clobbered)
  (tv:who-line-update))

(defun play-screen-off ()
  "Put the play window away and give the screen and keys back to the
Listener, cleared."
  (send *play-window* ':deexpose)
  (send terminal-io ':select)
  (send terminal-io ':clear-input)
  (send terminal-io ':clear-screen))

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
    *node-bbox* *node-child* *sector-floor* *sector-ceiling* *sector-tag* *sector-sky*
    *line-v1* *line-v2* *line-flags* *line-special* *line-tag* *line-front* *line-back*
    *blockmap* *bsp-root* *player-start*
    *thing-type* *thing-x* *thing-y* *thing-angle* *thing-flags* *sector-special*))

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
    (let ((n (array-length *sector-floor*)))
      (unless (and (= n (array-length *sector-ceiling*)) (= n (array-length *sector-tag*))
                   (= n (array-length *sector-sky*)) (= n (array-length *sector-special*)))
        (ferror nil "Map file: the sector tables differ in length")))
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
          *player-start* (listarray *player-start*))
    ;; Each seg's ends, so the walk reads them without the vertex tables.
    (let ((n (array-length *seg-v1*)))
      (setq *seg-x1* (make-array n) *seg-y1* (make-array n)
            *seg-x2* (make-array n) *seg-y2* (make-array n))
      (dotimes (i n)
        (let ((v1 (aref *seg-v1* i)) (v2 (aref *seg-v2* i)))
          (aset (aref *vertex-x* v1) *seg-x1* i) (aset (aref *vertex-y* v1) *seg-y1* i)
          (aset (aref *vertex-x* v2) *seg-x2* i) (aset (aref *vertex-y* v2) *seg-y2* i))))
    (let ((took (- (time:microsecond-time) start)))
      (when report
        (with-open-file (s "OZ: //download//load.text" ':direction ':output)
          (format s "load ~A macroinstructions ~D checksum ~D~%" file took *load-sum*))))))

(defun doom-setup ()
  "Make the sine table, the view buffer and the play window, and put the
play window up."
  (or *sine* (setq *sine* (make-sine-table)))
  (or (and *buffer* (= (tv:sheet-width *buffer*) *screen-width*)
           (= (tv:sheet-height *buffer*) (* *view-height* *pixel*)))
      (setq *buffer* (tv:make-window 'tv:window ':superior tv:main-screen
                                     ':left 0 ':top 0
                                     ':width *screen-width*
                                     ':height (* *view-height* *pixel*)
                                     ':borders nil ':label nil ':blinker-p nil
                                     ':save-bits t ':deexposed-typeout-action ':permit)))
  (setq *buffer-array* (tv:sheet-bit-array *buffer*))
  ;; Messages written into the view (DRAW-MESSAGE) are white on black.
  (send *buffer* ':set-char-aluf tv:alu-andca)
  (or *play-window*
      (setq *play-window* (tv:make-window 'tv:window ':superior tv:main-screen
                                          ':left 0 ':top 0
                                          ':width (tv:sheet-inside-width tv:main-screen)
                                          ':height (tv:sheet-inside-height tv:main-screen)
                                          ':borders nil ':label nil ':blinker-p nil
                                          ':save-bits t ':deexposed-typeout-action ':permit)))
  (setq *view-left* (max 0 (// (- (tv:sheet-inside-width *play-window*)
                                        *screen-width*) 2))
        *view-top* (max 0 (// (- (tv:sheet-inside-height *play-window*)
                                       (* *view-height* *pixel*) *status-height*) 2)))
  (send terminal-io ':clear-input)
  (play-screen-on))

(defun doom-place (forward turn)
  "Put the viewer FORWARD map units ahead of player 1's start, turned
TURN degrees to the left."
  (let ((angle (logand (+ (// (* (third *player-start*) 4096) 360)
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

(defun doom-frames-report (n &optional (forward 0) (turn 0))
  "DOOM-FRAMES, then write the macroinstructions they took and the spans
of the last to OZ: //download//frames.text."
  (let ((start (time:microsecond-time)))
    (doom-frames n forward turn)
    (let ((took (- (time:microsecond-time) start)))
      (with-open-file (s "OZ: //download//frames.text" ':direction ':output)
        (format s "frames ~D macroinstructions ~D lines ~D~%" n took *lines-drawn*)))))
