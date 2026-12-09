;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; The world the player moves through: collision against the map's
;;; lines, the player's movement and height, using lines, and the doors
;;; and lifts that move sector floors and ceilings. Load it after
;;; lisp/render.lisp, and lisp/things.lisp after it (CHECK-POSITION
;;; calls its CHECK-THINGS). A translation of linuxdoom-1.10:
;;;
;;;   p_maputl.c  P_PointOnLineSide, P_BoxOnLineSide, P_LineOpening
;;;   p_map.c     PIT_CheckLine, P_CheckPosition, P_TryMove,
;;;               P_ThingHeightClip, P_UseLines, PTR_UseTraverse
;;;   p_mobj.c    P_XYMovement, P_ZMovement
;;;   p_user.c    P_Thrust, P_CalcHeight, P_MovePlayer
;;;   p_floor.c   T_MovePlane
;;;   p_doors.c   EV_DoDoor, EV_VerticalDoor, T_VerticalDoor
;;;   p_plats.c   EV_DoPlat, T_PlatRaise (down-wait-up-stay lifts only)
;;;   p_spec.c    P_CrossSpecialLine, P_UseSpecialLine (doors and lifts),
;;;               P_FindLowestFloorSurrounding, P_FindLowestCeilingSurrounding
;;;
;;; Doom keeps positions in 16.16 fixed point, which does not fit a 25-bit
;;; fixnum. Here the player's position, speed and height are in 1/256 map
;;; units (8.8 fixed point: a map 32768 units across is 2^23); collision
;;; tests use whole map units, as P_PointOnLineSide already does in Doom.
;;; Map heights stay whole map units.
;;;
;;; What differs from Doom:
;;; * P_SlideMove (tracing the box's corners to the nearest line and
;;;   sliding along it) is replaced by sliding along an axis: a blocked
;;;   step is retried along x alone, then y alone, and the speed along a
;;;   blocked axis is dropped, so the next tics creep up to the wall.
;;; * P_XYMovement splits steps over 15 units in either direction (Doom
;;;   only splits positive ones).
;;; * Using a line looks at every line of the blockmap cells under the
;;;   use range rather than walking the cells along it (P_PathTraverse);
;;;   the lines crossed are the same and are taken nearest first.
;;; * A moving ceiling or floor checks only the player. No bob, no
;;;   sounds, no switch textures, no keys (keyed doors open like plain
;;;   ones).

(defconst *radius* 16 "The player's radius.")
(defconst *player-height* 56)
(defconst *max-step* 24 "The highest step up the player takes.")
(defconst *use-range* 64 "USERANGE")
(defconst *view-height-full* (* 41 256) "VIEWHEIGHT in 1/256 units.")
(defconst *max-move* (* 30 256) "MAXMOVE: the fastest the player moves a tic.")

;;; Line flags (doomdata.h)
(defconst *ml-blocking* 1)
(defconst *ml-block-monsters* 2)
(defconst *ml-two-sided* 4)

;;; Per linedef, made by WORLD-SETUP from the map: deltas, bounding box,
;;; slope type (0 horizontal, 1 vertical, 2 positive, 3 negative, as
;;; slopetype_t), and the VALIDCOUNT mark that keeps a line from being
;;; checked twice in one search.
(defvar *line-dx*) (defvar *line-dy*)
(defvar *line-left*) (defvar *line-right*) (defvar *line-bottom*) (defvar *line-top*)
(defvar *line-slope*) (defvar *line-valid*)
(defvar *validcount* 0)

;;; The player (a mobj and its player_t, in 1/256 units except the map
;;; heights *P-FLOOR* and *P-CEILING*, the floor and ceiling the player's
;;; box touches). The view angle is *VIEW-ANGLE*.
(defvar *px* 0) (defvar *py* 0) (defvar *pz* 0)
(defvar *pmomx* 0) (defvar *pmomy* 0) (defvar *pmomz* 0)
(defvar *p-floor* 0) (defvar *p-ceiling* 0)
(defvar *p-view-height* 0) (defvar *p-delta-view-height* 0)
(defvar *use-down* nil "True while use is held, so holding it uses once.")
(defvar *turn-held* 0 "Tics a turn key has been held (SLOWTURNTICS).")

;;; The results of CHECK-POSITION: the floor and ceiling the box touches
;;; (tmfloorz, tmceilingz), the lowest floor it touches (tmdropoffz) and
;;; the special lines it touches (spechit; Doom keeps 8 and overruns,
;;; here lines past 16 are not noted). *TM-THING* is the thing moving
;;; (tmthing): an index of lisp/things.lisp's tables, or -1 for the player.
(defvar *tm-floor* 0) (defvar *tm-ceiling* 0) (defvar *tm-dropoff* 0)
(defvar *tm-sector* 0 "The sector CHECK-POSITION's point is in.")
(defvar *p-sector* 0 "The sector the player's centre is in (TRY-MOVE, HEIGHT-CLIP).")
(defvar *tm-thing* -1)
(defvar *spechit* (make-array 16))
(defvar *spechit-count* 0)

;;; Moving floors and ceilings: per sector the thinker moving it
;;; (specialdata) or NIL, and the list of thinkers.
(defvar *sector-thinker*)
(defvar *thinkers* nil)

;;; The doors, lifts and used lines change these tables of the loaded
;;; map; each play starts from copies taken when it was first played.
(defvar *loaded-tables* nil "*SECTOR-FLOOR*, *SECTOR-CEILING* and *LINE-SPECIAL* as loaded.")
(defvar *loaded-copies* nil "Copies of *LOADED-TABLES* taken before play changed them.")

;;; Exits and secrets (G_ExitLevel; P_PlayerInSpecialSector: PLAYER-IN-SPECIAL-SECTOR).
(defvar *exit-kind* nil "NORMAL or SECRET once the player has used an exit, else NIL.")
(defvar *secrets* 0 "Secret sectors the player has stood in.")
(defvar *secret-total* 0 "Secret sectors (special 9) in the map.")

(defun copy-table (table)
  (let ((copy (make-array (array-length table))))
    (copy-array-contents table copy)
    copy))

(defun world-setup ()
  "Put the map back as loaded, derive the per-line tables, stop every
thinker, and count the secrets."
  (let ((tables (list *sector-floor* *sector-ceiling* *line-special* *sector-special*)))
    (if (and *loaded-tables* (eq (first tables) (first *loaded-tables*)))
        (mapc (function copy-array-contents) *loaded-copies* tables)
        ;; A new DOOM-LOAD: keep its tables as they are now.
        (setq *loaded-tables* tables *loaded-copies* (mapcar (function copy-table) tables))))
  (setup-lines)
  (setq *sector-thinker* (make-array (array-length *sector-floor*))
        *thinkers* nil *exit-kind* nil *secrets* 0 *secret-total* 0)
  (dotimes (s (array-length *sector-special*))
    (if (= (aref *sector-special* s) 9) (setq *secret-total* (1+ *secret-total*)))))

(defcompiled setup-lines ()
  "P_LoadLineDefs: each line's deltas, box and slope type."
  (let ((n (array-length *line-v1*)))
    (setq *line-dx* (make-array n) *line-dy* (make-array n)
          *line-left* (make-array n) *line-right* (make-array n)
          *line-bottom* (make-array n) *line-top* (make-array n)
          *line-slope* (make-array n) *line-valid* (make-array n)
          *validcount* 0)
    (dotimes (i n)
      (let* ((x1 (aref *vertex-x* (aref *line-v1* i))) (y1 (aref *vertex-y* (aref *line-v1* i)))
             (x2 (aref *vertex-x* (aref *line-v2* i))) (y2 (aref *vertex-y* (aref *line-v2* i)))
             (dx (- x2 x1)) (dy (- y2 y1)))
        (aset dx *line-dx* i) (aset dy *line-dy* i)
        (aset (min x1 x2) *line-left* i) (aset (max x1 x2) *line-right* i)
        (aset (min y1 y2) *line-bottom* i) (aset (max y1 y2) *line-top* i)
        (aset (cond ((zerop dx) 1) ((zerop dy) 0) ((eq (plusp dx) (plusp dy)) 2) (t 3))
              *line-slope* i)
        (aset 0 *line-valid* i)))))

(defcompiled next-validcount ()
  "Start a search that checks each line once (validcount++)."
  (when (> *validcount* 10000000)
    (dotimes (i (array-length *line-valid*)) (aset 0 *line-valid* i))
    (setq *validcount* 0))
  (setq *validcount* (1+ *validcount*)))

;;; Line geometry (p_maputl.c)

(defcompiled point-on-line-side (x y line)
  "P_PointOnLineSide: 0 when (X,Y) is on the front (right) side of LINE, else 1."
  (let* ((ldx (aref *line-dx* line)) (ldy (aref *line-dy* line)) (v1 (aref *line-v1* line))
         (x1 (aref *vertex-x* v1)) (y1 (aref *vertex-y* v1)))
    (cond ((zerop ldx) (if (<= x x1) (if (plusp ldy) 1 0) (if (minusp ldy) 1 0)))
          ((zerop ldy) (if (<= y y1) (if (minusp ldx) 1 0) (if (plusp ldx) 1 0)))
          ((< (* (- y y1) ldx) (* ldy (- x x1))) 0)
          (t 1))))

(defcompiled box-on-line-side (left right bottom top line)
  "P_BoxOnLineSide: the side of LINE the box is on, or -1 when it crosses LINE."
  (let ((p1 0) (p2 0) (v1 (aref *line-v1* line)))
    (selectq (aref *line-slope* line)
      (0 (let ((y1 (aref *vertex-y* v1)))
           (setq p1 (if (> top y1) 1 0) p2 (if (> bottom y1) 1 0))
           (when (minusp (aref *line-dx* line)) (setq p1 (- 1 p1) p2 (- 1 p2)))))
      (1 (let ((x1 (aref *vertex-x* v1)))
           (setq p1 (if (< right x1) 1 0) p2 (if (< left x1) 1 0))
           (when (minusp (aref *line-dy* line)) (setq p1 (- 1 p1) p2 (- 1 p2)))))
      (2 (setq p1 (point-on-line-side left top line) p2 (point-on-line-side right bottom line)))
      (t (setq p1 (point-on-line-side right top line) p2 (point-on-line-side left bottom line))))
    (if (= p1 p2) p1 -1)))

(defcompiled line-opening (line)
  "P_LineOpening's openrange: the height of the gap through LINE, 0 for a one-sided line."
  (let ((front (aref *line-front* line)) (back (aref *line-back* line)))
    (if (minusp back)
        0
        (- (min (aref *sector-ceiling* front) (aref *sector-ceiling* back))
           (max (aref *sector-floor* front) (aref *sector-floor* back))))))

;;; Collision (p_map.c)

(defcompiled check-line (line left right bottom top)
  "PIT_CheckLine: NIL when LINE blocks the box; otherwise narrow
*TM-FLOOR* and *TM-CEILING* to the opening through it, note it in
*SPECHIT* when it is special, and return T."
  (cond ((or (<= right (aref *line-left* line)) (>= left (aref *line-right* line))
             (<= top (aref *line-bottom* line)) (>= bottom (aref *line-top* line)))
         t)
        ((not (= (box-on-line-side left right bottom top line) -1)) t)
        (t (let ((front (aref *line-front* line)) (back (aref *line-back* line))
                 (flags (aref *line-flags* line)))
             (cond ((minusp back) nil)                                    ; one-sided
                   ((not (zerop (logand *ml-blocking* flags))) nil)
                   ((and (>= *tm-thing* 0) (not (zerop (logand *ml-block-monsters* flags)))) nil)
                   (t (setq *tm-ceiling* (min *tm-ceiling* (aref *sector-ceiling* front)
                                              (aref *sector-ceiling* back))
                            *tm-floor* (max *tm-floor* (aref *sector-floor* front)
                                            (aref *sector-floor* back))
                            *tm-dropoff* (min *tm-dropoff* (aref *sector-floor* front)
                                              (aref *sector-floor* back)))
                      (when (and (not (zerop (aref *line-special* line)))
                                 (< *spechit-count* (array-length *spechit*)))
                        (aset line *spechit* *spechit-count*)
                        (setq *spechit-count* (1+ *spechit-count*)))
                      t))))))

(defmacro block-index (coordinate origin)
  "The blockmap column or row of COORDINATE (MAPBLOCKSHIFT: 128 units)."
  `(ash (- ,coordinate ,origin) -7))

(defmacro do-block-lines ((line left right bottom top while) &body body)
  "P_BlockLinesIterator over the cells under the box LEFT..RIGHT,
BOTTOM..TOP (map units, clamped to the blockmap): run BODY with LINE
bound to each line listed there, each line once, while WHILE is true."
  `(let* ((bm *blockmap*) (bm-columns (aref bm 2))
          (bm-xl (max 0 (block-index ,left (aref bm 0))))
          (bm-xh (min (1- bm-columns) (block-index ,right (aref bm 0))))
          (bm-yl (max 0 (block-index ,bottom (aref bm 1))))
          (bm-yh (min (1- (aref bm 3)) (block-index ,top (aref bm 1))))
          (bm-valid (next-validcount)) (bm-marks *line-valid*))
     (do ((bx bm-xl (1+ bx))) ((or (not ,while) (> bx bm-xh)))
       (do ((by bm-yl (1+ by))) ((or (not ,while) (> by bm-yh)))
         ;; A cell's list ends with -1.
         (do ((i (aref bm (+ 4 (* by bm-columns) bx)) (1+ i)))
             ((or (not ,while) (minusp (aref bm i))))
           (let ((,line (aref bm i)))
             (unless (= (aref bm-marks ,line) bm-valid)
               (aset bm-valid bm-marks ,line)
               ,@body)))))))

(defcompiled check-position (x y &optional (radius *radius*) (mover -1))
  "P_CheckPosition for the box of RADIUS at (X,Y), whole map units, of
MOVER (a thing's index, or -1 for the player): NIL when a thing or a line
blocks it, else T with *TM-FLOOR* and *TM-CEILING* the floor and ceiling
it would touch, *TM-DROPOFF* the lowest floor and *SPECHIT* the special
lines. The player picks up the items it touches (CHECK-THINGS)."
  (let* ((sector (point-sector x y))
         (left (- x radius)) (right (+ x radius))
         (bottom (- y radius)) (top (+ y radius))
         (clear t))
    (setq *tm-sector* sector *tm-floor* (aref *sector-floor* sector) *tm-ceiling* (aref *sector-ceiling* sector)
          *tm-dropoff* *tm-floor* *tm-thing* mover *spechit-count* 0)
    (setq clear (check-things x y radius mover))
    (do-block-lines (line left right bottom top clear)
      (setq clear (check-line line left right bottom top)))
    clear))

(defcompiled try-move (nx ny)
  "P_TryMove: move the player to (NX,NY), 1/256 units, and return T; or
return NIL when a line blocks it, the opening is under the player's
height, or the floor there is more than a step up."
  (let ((x (ash nx -8)) (y (ash ny -8)))
    (cond ((and (check-position x y)
                (>= (- *tm-ceiling* *tm-floor*) *player-height*)
                (>= (- (ash *tm-ceiling* 8) *pz*) (ash *player-height* 8))
                (<= (- (ash *tm-floor* 8) *pz*) (ash *max-step* 8)))
           (let ((oldx (ash *px* -8)) (oldy (ash *py* -8)))
             (setq *px* nx *py* ny *p-floor* *tm-floor* *p-ceiling* *tm-ceiling* *p-sector* *tm-sector*)
             ;; Walking over a special line triggers it.
             (do ((n *spechit-count*)) ((zerop n))
               (setq n (1- n))
               (let ((line (aref *spechit* n)))
                 (unless (= (point-on-line-side x y line) (point-on-line-side oldx oldy line))
                   (cross-special-line line)))))
           t))))

(defcompiled height-clip ()
  "P_ThingHeightClip for the player, after a floor or ceiling moved:
take the new floor and ceiling, ride a floor the player stands on, and
return NIL when the player no longer fits."
  (let ((on-floor (= *pz* (ash *p-floor* 8))))
    (check-position (ash *px* -8) (ash *py* -8))
    (setq *p-floor* *tm-floor* *p-ceiling* *tm-ceiling* *p-sector* *tm-sector*)
    (cond (on-floor (setq *pz* (ash *p-floor* 8)))
          ((> (+ *pz* (ash *player-height* 8)) (ash *p-ceiling* 8))
           (setq *pz* (- (ash *p-ceiling* 8) (ash *player-height* 8)))))
    (>= (- *p-ceiling* *p-floor*) *player-height*)))

;;; The player (p_user.c, p_mobj.c)

(defcompiled thrust (angle move)
  "P_Thrust: push the player MOVE (forwardmove units, 2048 to the unit of
speed in 16.16) along ANGLE."
  (setq *pmomx* (+ *pmomx* (ash (* move (aref *sine* (+ angle 1024))) -7))
        *pmomy* (+ *pmomy* (ash (* move (aref *sine* angle)) -7))))

(defcompiled xy-movement (pushing)
  "P_XYMovement for the player: move by the speed, in steps of at most
15 units, sliding along a blocking wall; then friction on the ground.
PUSHING is true while a movement key is down."
  (let ((mx (max (- *max-move*) (min *max-move* *pmomx*)))
        (my (max (- *max-move*) (min *max-move* *pmomy*))))
    (setq *pmomx* mx *pmomy* my)
    (do ((xmove mx) (ymove my) (blocked nil) (half (ash *max-move* -1)))
        ((or blocked (and (zerop xmove) (zerop ymove))))
      (let* ((split (or (> (abs xmove) half) (> (abs ymove) half)))
             (sx (if split (ash xmove -1) xmove))
             (sy (if split (ash ymove -1) ymove)))
        (setq xmove (- xmove sx) ymove (- ymove sy))
        (unless (try-move (+ *px* sx) (+ *py* sy))
          ;; The slide: along x alone, else y alone; the speed across
          ;; the wall is lost.
          (cond ((and (not (zerop sx)) (try-move (+ *px* sx) *py*)) (setq *pmomy* 0))
                ((and (not (zerop sy)) (try-move *px* (+ *py* sy))) (setq *pmomx* 0))
                (t (setq *pmomx* 0 *pmomy* 0)))
          (setq blocked t))))
    (when (<= *pz* (ash *p-floor* 8))
      (if (and (not pushing) (< (abs *pmomx*) 16) (< (abs *pmomy*) 16))  ; STOPSPEED
          (setq *pmomx* 0 *pmomy* 0)
          ;; FRICTION, 0xE800 in 16.16, is 29/32.
          (setq *pmomx* (ash (* *pmomx* 29) -5) *pmomy* (ash (* *pmomy* 29) -5))))))

(defcompiled z-movement ()
  "P_ZMovement for the player: a step up is taken at once and smoothed in
the view; falling is by gravity, 1 unit a tic per tic."
  (let ((floor (ash *p-floor* 8)) (ceiling (ash *p-ceiling* 8)))
    (when (< *pz* floor)
      (setq *p-view-height* (- *p-view-height* (- floor *pz*))
            *p-delta-view-height* (ash (- *view-height-full* *p-view-height*) -3)))
    (setq *pz* (+ *pz* *pmomz*))
    (cond ((<= *pz* floor)
           (when (minusp *pmomz*)
             (when (< *pmomz* (* -8 256)) (setq *p-delta-view-height* (ash *pmomz* -3)))
             (setq *pmomz* 0))
           (setq *pz* floor))
          (t (setq *pmomz* (if (zerop *pmomz*) -512 (- *pmomz* 256)))))
    (when (> (+ *pz* (ash *player-height* 8)) ceiling)
      (when (plusp *pmomz*) (setq *pmomz* 0))
      (setq *pz* (- ceiling (ash *player-height* 8))))))

(defcompiled calc-height ()
  "P_CalcHeight without the bob: ease the eye back to VIEWHEIGHT after a
step or a landing, and keep it 4 units under the ceiling."
  (when (<= *pz* (ash *p-floor* 8))
    (setq *p-view-height* (+ *p-view-height* *p-delta-view-height*))
    (when (> *p-view-height* *view-height-full*)
      (setq *p-view-height* *view-height-full* *p-delta-view-height* 0))
    (when (< *p-view-height* (ash *view-height-full* -1))
      (setq *p-view-height* (ash *view-height-full* -1))
      (when (<= *p-delta-view-height* 0) (setq *p-delta-view-height* 1)))
    (unless (zerop *p-delta-view-height*)
      (setq *p-delta-view-height* (+ *p-delta-view-height* 64))
      (when (zerop *p-delta-view-height*) (setq *p-delta-view-height* 1))))
  (setq *view-z* (min (ash (+ *pz* *p-view-height*) -8) (- *p-ceiling* 4))))

(defun player-start (x y angle)
  "Put the player at (X,Y), map units, on the floor, facing ANGLE (4096 a turn)."
  (setq *px* (ash x 8) *py* (ash y 8) *pmomx* 0 *pmomy* 0 *pmomz* 0
        *view-angle* (logand angle 4095)
        *p-view-height* *view-height-full* *p-delta-view-height* 0
        *use-down* nil *turn-held* 0)
  (height-clip)
  (setq *pz* (ash *p-floor* 8))
  (calc-height)
  (sync-view))

(defcompiled sync-view ()
  "Point the renderer's view at the player (*VIEW-Z* is set by CALC-HEIGHT)."
  (setq *view-x* (ash *px* -8) *view-y* (ash *py* -8)
        *view-cos* (aref *sine* (+ *view-angle* 1024)) *view-sin* (aref *sine* *view-angle*)))

(defcompiled player-tic (forward side turn use)
  "One tic (P_PlayerThink, then the player's P_MobjThinker, then the
other thinkers): FORWARD and SIDE are forwardmove and sidemove (side
positive to the right), TURN the angle to add, USE true while use is
held."
  (setq *view-angle* (logand (+ *view-angle* turn) 4095))
  (when (<= *pz* (ash *p-floor* 8))
    (unless (zerop forward) (thrust *view-angle* forward))
    (unless (zerop side) (thrust (logand (- *view-angle* 1024) 4095) side)))
  (calc-height)
  (if (< *secrets* *secret-total*) (player-in-special-sector))
  (cond ((not use) (setq *use-down* nil))
        ((not *use-down*) (setq *use-down* t) (use-lines)))
  (xy-movement (not (and (zerop forward) (zerop side))))
  (unless (and (= *pz* (ash *p-floor* 8)) (zerop *pmomz*)) (z-movement))
  (run-thinkers))

;;; Using lines (p_map.c P_UseLines, PTR_UseTraverse)

(defvar *intercept-line* (make-array 32))
(defvar *intercept-frac* (make-array 32))

(defcompiled trace-crossing (line x1 y1 dx dy)
  "Where the trace from (X1,Y1) by (DX,DY) crosses LINE, as a fraction of
the trace scaled by 1024, or NIL when it does not cross it
(PIT_AddLineIntercepts with P_InterceptVector)."
  (let* ((v1 (aref *line-v1* line)) (v2 (aref *line-v2* line))
         (lx (aref *vertex-x* v1)) (ly (aref *vertex-y* v1))
         (ldx (aref *line-dx* line)) (ldy (aref *line-dy* line))
         ;; The sides of the trace the line's ends are on.
         (s1 (minusp (- (* (- (aref *vertex-y* v1) y1) dx) (* (- (aref *vertex-x* v1) x1) dy))))
         (s2 (minusp (- (* (- (aref *vertex-y* v2) y1) dx) (* (- (aref *vertex-x* v2) x1) dy))))
         (den (- (* ldy dx) (* ldx dy))))
    (unless (or (eq s1 s2) (zerop den))
      (let ((frac (truncate (* 1024 (+ (* (- lx x1) ldy) (* (- y1 ly) ldx))) den)))
        (and (>= frac 0) (<= frac 1024) frac)))))

(defcompiled use-lines ()
  "P_UseLines: use the nearest special line within USERANGE ahead, unless
a closed line comes first."
  (let* ((x1 (ash *px* -8)) (y1 (ash *py* -8))
         (dx (ash (* *use-range* (aref *sine* (+ *view-angle* 1024))) -10))
         (dy (ash (* *use-range* (aref *sine* *view-angle*)) -10))
         (count 0))
    ;; The lines the trace crosses, from the cells under its box (the
    ;; first 32; a use line crosses a handful).
    (do-block-lines (line (min x1 (+ x1 dx)) (max x1 (+ x1 dx)) (min y1 (+ y1 dy)) (max y1 (+ y1 dy)) t)
      (let ((frac (trace-crossing line x1 y1 dx dy)))
        (when (and frac (< count (array-length *intercept-line*)))
          (aset line *intercept-line* count)
          (aset frac *intercept-frac* count)
          (setq count (1+ count)))))
    ;; PTR_UseTraverse, nearest first: a special line is used and ends
    ;; the search; a line without an opening ends it unused.
    (do ((done nil)) ((or done (zerop count)))
      (let ((nearest 0))
        (dotimes (i count)
          (when (< (aref *intercept-frac* i) (aref *intercept-frac* nearest)) (setq nearest i)))
        (let ((line (aref *intercept-line* nearest)))
          (setq count (1- count))
          (aset (aref *intercept-line* count) *intercept-line* nearest)
          (aset (aref *intercept-frac* count) *intercept-frac* nearest)
          (cond ((not (zerop (aref *line-special* line)))
                 (use-special-line line (point-on-line-side x1 y1 line))
                 (setq done t))
                ((<= (line-opening line) 0) (setq done t))))))))

;;; Line specials (p_spec.c, p_switch.c): the doors and lifts.

(defcompiled use-special-line (line side)
  "P_UseSpecialLine for the player: only the front SIDE (0) is usable."
  (when (zerop side)
    (let ((special (aref *line-special* line)))
      (cond ((memq special '(1 26 27 28 31 32 33 34 117 118)) (vertical-door line))
            ;; S1 lifts lose their special (P_ChangeSwitchTexture, useAgain 0).
            ((memq special '(21 122))
             (when (do-plat line (if (= special 122) 8 4)) (aset 0 *line-special* line)))
            ((memq special '(62 123)) (do-plat line (if (= special 123) 8 4)))
            ;; G_ExitLevel, G_SecretExitLevel: play stops after this tic.
            ((memq special '(11 51)) (setq *exit-kind* (if (= special 51) 'secret 'normal)))))))

(defcompiled cross-special-line (line)
  "P_CrossSpecialLine for the player: the door and lift lines. W1 lines
(2 3 4 10 121) work once, WR lines (86 75 90 88 120) every time."
  (let ((special (aref *line-special* line)))
    (cond ((memq special '(2 86)) (do-door line 'open))
          ((memq special '(3 75)) (do-door line 'close))
          ((memq special '(4 90)) (do-door line 'normal))
          ((memq special '(10 88)) (do-plat line 4))
          ((memq special '(121 120)) (do-plat line 8))
          ((= special 52) (setq *exit-kind* 'normal))
          ((= special 124) (setq *exit-kind* 'secret)))
    (when (memq special '(2 3 4 10 121)) (aset 0 *line-special* line))))

(defcompiled player-in-special-sector ()
  "P_PlayerInSpecialSector for secrets: standing on the floor of a sector
of special 9 counts it, once."
  (let ((sector *p-sector*))
    (when (and (= (aref *sector-special* sector) 9) (= *pz* (ash (aref *sector-floor* sector) 8)))
      (aset 0 *sector-special* sector)
      (setq *secrets* (1+ *secrets*)))))

(defcompiled lowest-around (sector heights)
  "P_FindLowestFloorSurrounding or P_FindLowestCeilingSurrounding, by
HEIGHTS: the lowest of the sectors across SECTOR's two-sided lines, or
NIL when it has none."
  (let ((lowest nil))
    (dotimes (line (array-length *line-v1*))
      (when (not (zerop (logand *ml-two-sided* (aref *line-flags* line))))
        (let ((other (cond ((= (aref *line-front* line) sector) (aref *line-back* line))
                           ((= (aref *line-back* line) sector) (aref *line-front* line))
                           (t -1))))
          (when (>= other 0)
            (setq lowest (if lowest (min lowest (aref heights other)) (aref heights other)))))))
    lowest))

;;; A thinker is an array: kind (DOOR or PLAT), sector, type, direction
;;; (1 up, -1 down, 0 waiting), the top (a door's open height, a lift's
;;; resting height), the bottom (a lift's lowered height), the tics left
;;; to wait, and the speed in units a tic.
(defmacro thinker-kind (th) `(aref ,th 0))
(defmacro thinker-sector (th) `(aref ,th 1))
(defmacro thinker-type (th) `(aref ,th 2))
(defmacro thinker-direction (th) `(aref ,th 3))
(defmacro thinker-top (th) `(aref ,th 4))
(defmacro thinker-bottom (th) `(aref ,th 5))
(defmacro thinker-wait (th) `(aref ,th 6))
(defmacro thinker-speed (th) `(aref ,th 7))

(defcompiled start-thinker (kind sector type direction top bottom speed)
  (let ((th (make-array 8)))
    (setf (thinker-kind th) kind) (setf (thinker-sector th) sector) (setf (thinker-type th) type)
    (setf (thinker-direction th) direction) (setf (thinker-top th) top)
    (setf (thinker-bottom th) bottom) (setf (thinker-wait th) 0) (setf (thinker-speed th) speed)
    (aset th *sector-thinker* sector)
    (setq *thinkers* (nconc *thinkers* (list th)))
    th))

(defcompiled door-top (sector)
  "A door opens to the lowest ceiling around it, less 4; with no sector
around it, it stays at its own ceiling."
  (let ((lowest (lowest-around sector *sector-ceiling*)))
    (if lowest (- lowest 4) (aref *sector-ceiling* sector))))

(defcompiled vertical-door (line)
  "EV_VerticalDoor: open the door sector behind LINE, or turn a moving one around."
  (let* ((sector (aref *line-back* line)) (special (aref *line-special* line))
         (door (and (>= sector 0) (aref *sector-thinker* sector))))
    (cond ((minusp sector))
          (door
           (when (and (eq (thinker-kind door) 'door) (memq special '(1 26 27 28 117)))
             (setf (thinker-direction door) (if (= (thinker-direction door) -1) 1 -1))))
          (t (start-thinker 'door sector
                            (if (memq special '(31 32 33 34 118)) 'open 'normal)
                            1 (door-top sector) 0 (if (memq special '(117 118)) 8 2))
             ;; The open-and-stay doors are used once.
             (when (memq special '(31 32 33 34 118)) (aset 0 *line-special* line))))))

(defcompiled do-door (line type)
  "EV_DoDoor: start a door of TYPE (OPEN, CLOSE or NORMAL) in every idle
sector tagged like LINE."
  (let ((tag (aref *line-tag* line)))
    (dotimes (sector (array-length *sector-tag*))
      (when (and (= (aref *sector-tag* sector) tag) (null (aref *sector-thinker* sector)))
        (start-thinker 'door sector type (if (eq type 'close) -1 1) (door-top sector) 0 2)))))

(defcompiled do-plat (line speed)
  "EV_DoPlat, downWaitUpStay: lower every idle sector tagged like LINE to
the lowest floor around it, wait, and raise it back. True when one started."
  (let ((tag (aref *line-tag* line)) (started nil))
    (dotimes (sector (array-length *sector-tag*))
      (when (and (= (aref *sector-tag* sector) tag) (null (aref *sector-thinker* sector)))
        (let ((floor (aref *sector-floor* sector)))
          (start-thinker 'plat sector 'down-wait-up-stay -1 floor
                         (min floor (or (lowest-around sector *sector-floor*) floor)) speed)
          (setq started t))))
    started))

(defcompiled move-plane (sector speed dest ceiling direction)
  "T_MovePlane, not crushing: move SECTOR's ceiling (CEILING true) or
floor by SPEED towards DEST, DIRECTION 1 up or -1 down. Return PASTDEST
when it got there, CRUSHED when the player was in the way (the plane
stays where it was), else NIL."
  (let* ((heights (if ceiling *sector-ceiling* *sector-floor*))
         (last (aref heights sector))
         (next (+ last (* direction speed)))
         (past (if (minusp direction) (< next dest) (> next dest))))
    (aset (if past dest next) heights sector)
    (cond ((height-clip) (and past 'pastdest))
          (t (aset last heights sector)
             (height-clip)
             (if past 'pastdest 'crushed)))))

(defcompiled door-tic (door)
  "T_VerticalDoor: run DOOR one tic; NIL when it has finished."
  (let ((sector (thinker-sector door)))
    (selectq (thinker-direction door)
      (0 (setf (thinker-wait door) (1- (thinker-wait door)))
         (when (zerop (thinker-wait door)) (setf (thinker-direction door) -1))
         t)
      (-1 (selectq (move-plane sector (thinker-speed door) (aref *sector-floor* sector) t -1)
            (pastdest nil)
            (crushed (unless (eq (thinker-type door) 'close) (setf (thinker-direction door) 1)) t)
            (t t)))
      (t (cond ((not (eq (move-plane sector (thinker-speed door) (thinker-top door) t 1) 'pastdest)) t)
               ((eq (thinker-type door) 'normal)
                (setf (thinker-direction door) 0)
                (setf (thinker-wait door) 150)  ; VDOORWAIT
                t))))))

(defcompiled plat-tic (plat)
  "T_PlatRaise for a down-wait-up-stay lift: run PLAT one tic; NIL when done."
  (let ((sector (thinker-sector plat)))
    (selectq (thinker-direction plat)
      (1 (selectq (move-plane sector (thinker-speed plat) (thinker-top plat) nil 1)
           (crushed (setf (thinker-wait plat) 105) (setf (thinker-direction plat) -1) t)  ; PLATWAIT*35
           (pastdest nil)
           (t t)))
      (-1 (when (eq (move-plane sector (thinker-speed plat) (thinker-bottom plat) nil -1) 'pastdest)
            (setf (thinker-wait plat) 105) (setf (thinker-direction plat) 0))
          t)
      (t (setf (thinker-wait plat) (1- (thinker-wait plat)))
         (when (zerop (thinker-wait plat))
           (setf (thinker-direction plat)
                 (if (= (aref *sector-floor* sector) (thinker-bottom plat)) 1 -1)))
         t))))

(defcompiled run-thinkers ()
  "P_RunThinkers for the doors and lifts: run each a tic, dropping those done."
  (when *thinkers*
    (dolist (th *thinkers*)
      (unless (if (eq (thinker-kind th) 'door) (door-tic th) (plat-tic th))
        (aset nil *sector-thinker* (thinker-sector th))
        (setq *thinkers* (delq th *thinkers*))))))
