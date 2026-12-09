;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Things: the map's monsters, items and obstacles, the player's pistol,
;;; health and ammo. Load it after lisp/world.lisp. A translation of
;;; linuxdoom-1.10:
;;;
;;;   m_random.c  P_Random
;;;   info.c      the states and mobjinfo of the classes below
;;;   p_mobj.c    P_SpawnMobj, P_SpawnMapThing, P_SetMobjState, P_MobjThinker
;;;   p_maputl.c  P_SetThingPosition, P_UnsetThingPosition (blocklinks)
;;;   p_map.c     PIT_CheckThing, P_TryMove (for monsters)
;;;   p_sight.c   P_CheckSight, P_CrossBSPNode, P_CrossSubsector
;;;   p_enemy.c   A_Look, A_Chase, A_FaceTarget, A_PosAttack, A_SPosAttack,
;;;               A_TroopAttack, A_SargAttack, A_Fall, P_Move, P_TryWalk,
;;;               P_NewChaseDir, P_LookForPlayers, P_CheckMeleeRange,
;;;               P_CheckMissileRange
;;;   p_inter.c   P_DamageMobj, P_KillMobj, P_TouchSpecialThing (health
;;;               and bullets), P_GiveBody, P_GiveAmmo
;;;   p_pspr.c    the pistol: A_WeaponReady, A_FirePistol, A_ReFire, P_GunShot
;;;
;;; Things stand in whole map units; the player's position is 1/256 units
;;; (lisp/world.lisp). Angles run 4096 to a turn. docs/play.md lists what
;;; differs from Doom; in short: no sounds (so monsters wake only on
;;; sight), imps shoot a less accurate hitscan instead of a fireball, no
;;; knockback for monsters, monsters do not trigger walk-over lines, and a
;;; shot is flattened to the map (it hits the nearest monster whose box
;;; it passes, if the player can see that monster).

;;; Flags (mobjflag_t, those used here)
(defconst *mf-solid* 1)
(defconst *mf-shootable* 2)
(defconst *mf-special* 4 "An item the player picks up.")
(defconst *mf-removed* 8 "Picked up: no longer in the map.")
(defconst *mf-justhit* 16)
(defconst *mf-justattacked* 32)
(defconst *mf-dropped* 64 "Dropped by a dying monster: a clip of 5.")

(defconst *melee-range* 64 "MELEERANGE")
(defconst *missile-range* 2048 "MISSILERANGE")
(defconst *max-radius* 32 "MAXRADIUS: how far a thing reaches into the next blockmap cell.")
(defconst *base-threshold* 100 "BASETHRESHOLD")
(defconst *reaction-time* 8 "mobjinfo reactiontime: the same for every class here.")
(defconst *spare-things* 32 "Room for things spawned during play: the clips zombiemen drop.")
(defconst *min-thing-depth* 8 "Things nearer than this (map units) are not drawn.")

;;; P_Random: Doom's table of 256 numbers (m_random.c rndtable), read in
;;; turn from the index *PRNDINDEX*, which each level starts at 0.
(defconst *rndtable*
  (fillarray (make-array 256)
    '(0 8 109 220 222 241 149 107 75 248 254 140 16 66 74 21 211 47 80 242 154 27
      205 128 161 89 77 36 95 110 85 48 212 140 211 249 22 79 200 50 28 188 52
      140 202 120 68 145 62 70 184 190 91 197 152 224 149 104 25 178 252 182 202
      182 141 197 4 81 181 242 145 42 39 227 156 198 225 193 219 93 122 175 249 0
      175 143 70 239 46 246 163 53 163 109 168 135 2 235 25 92 20 145 138 77 69
      166 78 176 173 212 166 113 94 161 41 50 239 49 111 164 70 60 2 37 171 75
      136 156 11 56 42 146 138 229 73 146 77 61 98 196 135 106 63 197 195 86 96
      203 113 101 170 247 181 113 80 250 108 7 255 237 129 226 79 107 112 166 103
      241 24 223 239 120 198 58 60 82 128 3 184 66 143 224 145 224 81 206 163 45
      63 90 168 114 59 33 159 95 28 139 123 98 125 196 15 70 194 253 54 14 109
      226 71 17 161 93 186 87 244 138 20 52 123 251 26 36 17 46 52 231 232 76 31
      221 84 37 216 165 212 106 197 242 98 43 39 175 254 145 190 84 118 222 187
      136 120 163 236 249)))
(defvar *prndindex* 0)

(defcompiled p-random ()
  "P_Random: the next number of the table, 0 to 255."
  (setq *prndindex* (logand (1+ *prndindex*) 255))
  (aref *rndtable* *prndindex*))

;;; The monsters' states (info.c), each (NAME TICS ACTION NEXT). Doom's
;;; eight run frames and two stand frames differ only in their sprites,
;;; so each is one state here that loops to itself; pain and death keep
;;; Doom's frames. A_Pain and A_Scream make sounds only and are left out.
;;; A state of -1 tics lasts for ever.
(defconst *state-table*
  '((poss-stnd 10 look poss-stnd) (poss-run 4 chase poss-run)
    (poss-atk1 10 face poss-atk2) (poss-atk2 8 pos-attack poss-atk3) (poss-atk3 8 nil poss-run)
    (poss-pain 3 nil poss-pain2) (poss-pain2 3 nil poss-run)
    (poss-die 5 nil poss-die2) (poss-die2 5 nil poss-die3) (poss-die3 5 fall poss-die4)
    (poss-die4 5 nil poss-dead) (poss-dead -1 nil nil)
    (spos-stnd 10 look spos-stnd) (spos-run 3 chase spos-run)
    (spos-atk1 10 face spos-atk2) (spos-atk2 10 spos-attack spos-atk3) (spos-atk3 10 nil spos-run)
    (spos-pain 3 nil spos-pain2) (spos-pain2 3 nil spos-run)
    (spos-die 5 nil spos-die2) (spos-die2 5 nil spos-die3) (spos-die3 5 fall spos-die4)
    (spos-die4 5 nil spos-dead) (spos-dead -1 nil nil)
    (troo-stnd 10 look troo-stnd) (troo-run 3 chase troo-run)
    (troo-atk1 8 face troo-atk2) (troo-atk2 8 face troo-atk3) (troo-atk3 6 troop-attack troo-run)
    (troo-pain 2 nil troo-pain2) (troo-pain2 2 nil troo-run)
    (troo-die 8 nil troo-die2) (troo-die2 8 nil troo-die3) (troo-die3 6 nil troo-die4)
    (troo-die4 6 fall troo-dead) (troo-dead -1 nil nil)
    (sarg-stnd 10 look sarg-stnd) (sarg-run 2 chase sarg-run)
    (sarg-atk1 8 face sarg-atk2) (sarg-atk2 8 face sarg-atk3) (sarg-atk3 8 sarg-attack sarg-run)
    (sarg-pain 2 nil sarg-pain2) (sarg-pain2 2 nil sarg-run)
    (sarg-die 8 nil sarg-die2) (sarg-die2 8 nil sarg-die3) (sarg-die3 4 nil sarg-die4)
    (sarg-die4 4 fall sarg-die5) (sarg-die5 4 nil sarg-dead) (sarg-dead -1 nil nil)))

;;; The classes of thing (mobjinfo), each
;;;   (FIGURE TYPES KIND RADIUS HEIGHT HEALTH SPEED PAINCHANCE
;;;    SPAWN SEE PAIN MELEE MISSILE DEATH DROP)
;;; FIGURE names its drawing in *FIGURES*; TYPES are the map's thing
;;; types; KIND is MONSTER (solid, shootable, has states), ITEM (picked up
;;; when it is health or bullets) or OBSTACLE (solid). Monsters' numbers
;;; are info.c's; the rest stand still and need only a size. Obstacles
;;; are drawn 56 units tall (their mobjinfo height is 16, but the
;;; renderer would draw their sprites taller). Types not listed are not
;;; spawned: of E1M1's, the corpses, the hanging bodies and teleport
;;; destinations, none of which blocks or does anything.
(defconst *thing-classes*
  '((zombie (3004) monster 20 56 20 8 200 poss-stnd poss-run poss-pain nil poss-atk1 poss-die 2007)
    (shotgun (9) monster 20 56 30 8 170 spos-stnd spos-run spos-pain nil spos-atk1 spos-die nil)
    (imp (3001) monster 20 56 60 8 200 troo-stnd troo-run troo-pain troo-atk1 troo-atk1 troo-die nil)
    (demon (3002 58) monster 30 56 150 10 180 sarg-stnd sarg-run sarg-pain sarg-atk1 nil sarg-die nil)
    (health (2014 2011 2012) item 20 16)
    (ammo (2007 2048) item 20 16)
    (item (2001 2002 2003 2004 2005 2006 2008 2010 2013 2015 2018 2019 2022 2023 2024
           2026 2045 2046 2047 2049 5 6 13 38 39 40 8) item 20 16)
    (barrel (2035) obstacle 10 42)
    (pillar (26 43 47 48 2028) obstacle 16 56)
    (pillar (54) obstacle 32 56)))

;;; The figures, each a list of lines (A B C D) from A eighths of the
;;; thing's radius right of its centre and B sixteenths of its height up
;;; from its feet, to C and D. They face the viewer whatever the thing's
;;; angle.
(defconst *figures*
  '((zombie (0 16 2 14) (2 14 0 12) (0 12 -2 14) (-2 14 0 16)
            (0 12 0 6) (-5 8 0 11) (0 11 5 8) (-3 0 0 6) (0 6 3 0))
    (shotgun (-2 16 2 16) (2 16 2 12) (2 12 -2 12) (-2 12 -2 16)
             (0 12 0 6) (-3 9 0 11) (0 11 2 10) (-1 10 8 10) (-3 0 0 6) (0 6 3 0))
    (imp (0 15 2 13) (2 13 0 11) (0 11 -2 13) (-2 13 0 15) (-2 13 -3 16) (2 13 3 16)
         (0 11 0 6) (-6 15 0 10) (0 10 6 15) (-4 0 0 6) (0 6 4 0))
    (demon (-8 11 8 11) (8 11 8 4) (8 4 -8 4) (-8 4 -8 11)
           (-4 15 0 11) (0 11 4 15) (-4 15 -5 17) (4 15 5 17)
           (-7 4 -7 0) (-3 4 -3 0) (3 4 3 0) (7 4 7 0))
    (corpse (-8 0 8 2) (-8 2 8 0))
    (health (0 16 4 8) (4 8 0 0) (0 0 -4 8) (-4 8 0 16) (-2 8 2 8) (0 11 0 5))
    (ammo (-4 0 4 0) (4 0 4 10) (4 10 -4 10) (-4 10 -4 0) (-4 6 4 6))
    (item (0 16 4 8) (4 8 0 0) (0 0 -4 8) (-4 8 0 16))
    (barrel (-8 0 8 0) (8 0 8 16) (8 16 -8 16) (-8 16 -8 0) (-8 5 8 5) (-8 11 8 11))
    (pillar (-3 0 -3 16) (3 0 3 16) (-5 16 5 16) (-5 0 5 0))))

;;; Per state, made by SETUP-CLASSES from *STATE-TABLE*; a state's index
;;; is its name's THING-STATE property.
(defvar *state-tics*) (defvar *state-action*) (defvar *state-next*)

;;; Per class, made by SETUP-CLASSES from *THING-CLASSES*. A class
;;; without a state for something has -1 there.
(defvar *class-figure*) (defvar *class-kind*) (defvar *class-radius*) (defvar *class-height*)
(defvar *class-health*) (defvar *class-speed*) (defvar *class-painchance*)
(defvar *class-spawn*) (defvar *class-see*) (defvar *class-pain*) (defvar *class-melee*)
(defvar *class-missile*) (defvar *class-death*) (defvar *class-drop*)
(defvar *type-class* nil "An alist from thing type to class.")
(defvar *corpse-figure*)

(defcompiled state-index (name)
  (if name (get name 'thing-state) -1))

(defcompiled setup-classes ()
  "Make the state and class tables."
  (let ((n (length *state-table*)))
    (setq *state-tics* (make-array n) *state-action* (make-array n) *state-next* (make-array n))
    (do ((rows *state-table* (cdr rows)) (i 0 (1+ i))) ((null rows))
      (putprop (first (car rows)) i 'thing-state))
    (do ((rows *state-table* (cdr rows)) (i 0 (1+ i))) ((null rows))
      (aset (second (car rows)) *state-tics* i)
      (aset (third (car rows)) *state-action* i)
      (aset (state-index (fourth (car rows))) *state-next* i)))
  (let ((n (length *thing-classes*)))
    (setq *class-figure* (make-array n) *class-kind* (make-array n) *class-radius* (make-array n)
          *class-height* (make-array n) *class-health* (make-array n) *class-speed* (make-array n)
          *class-painchance* (make-array n) *class-spawn* (make-array n) *class-see* (make-array n)
          *class-pain* (make-array n) *class-melee* (make-array n) *class-missile* (make-array n)
          *class-death* (make-array n) *class-drop* (make-array n)
          *type-class* nil
          *corpse-figure* (cdr (assq 'corpse *figures*)))
    (do ((rows *thing-classes* (cdr rows)) (i 0 (1+ i))) ((null rows))
      (let ((row (car rows)))
        (aset (cdr (assq (nth 0 row) *figures*)) *class-figure* i)
        (dolist (type (nth 1 row)) (setq *type-class* (cons (cons type i) *type-class*)))
        (aset (nth 2 row) *class-kind* i)
        (aset (nth 3 row) *class-radius* i)
        (aset (nth 4 row) *class-height* i)
        (aset (or (nth 5 row) 1000) *class-health* i)
        (aset (or (nth 6 row) 0) *class-speed* i)
        (aset (or (nth 7 row) 0) *class-painchance* i)
        (aset (state-index (nth 8 row)) *class-spawn* i)
        (aset (state-index (nth 9 row)) *class-see* i)
        (aset (state-index (nth 10 row)) *class-pain* i)
        (aset (state-index (nth 11 row)) *class-melee* i)
        (aset (state-index (nth 12 row)) *class-missile* i)
        (aset (state-index (nth 13 row)) *class-death* i)
        (aset (nth 14 row) *class-drop* i)))))

;;; Per thing (mobj_t): its type and class, position (map units: z is
;;; the floor it stands on), angle, flags, health, state and the tics
;;; left in it, P_Move's direction (0 east to 7 south-east by 45
;;; degrees, 8 none) and count, reaction time, threshold, whether it
;;; targets the player (the only target there is), its subsector, its
;;; blockmap cell (-1 outside the blockmap) and the next thing in that
;;; cell's list (-1 at the end).
(defvar *th-count* 0 "Things spawned; indexes run below it.")
(defvar *th-type*) (defvar *th-class*) (defvar *th-x*) (defvar *th-y*) (defvar *th-z*)
(defvar *th-angle*) (defvar *th-flags*) (defvar *th-health*) (defvar *th-state*) (defvar *th-tics*)
(defvar *th-movedir*) (defvar *th-movecount*) (defvar *th-reaction*) (defvar *th-threshold*)
(defvar *th-target*) (defvar *th-ss*) (defvar *th-cell*) (defvar *th-bnext*)
(defvar *block-things* nil "Per blockmap cell, its first thing or -1 (blocklinks).")

;;; The player's side of things (player_t)
(defvar *p-health* 100) (defvar *p-ammo* 50) (defvar *p-dead* nil)
(defvar *weapon-state* 0 "The pistol: 0 ready, 1 to 4 Doom's S_PISTOL1 to S_PISTOL4.")
(defvar *weapon-tics* 0) (defvar *refire* 0) (defvar *flash-tics* 0)
(defvar *kills* 0) (defvar *monster-total* 0)

;;; Angles and distances

(defvar *tan-angle* nil "Per I from 0 to 1024, the angle (4096 to a turn) whose tangent is I/1024.")

(defcompiled make-tan-angle-table ()
  (let ((table (make-array 1025)))
    (dotimes (i 1025)
      (aset (round-flonum (* (atan (float i) 1024.0) 651.8986)) table i))  ; 4096 / 2 pi
    table))

(defcompiled point-to-angle (dx dy)
  "R_PointToAngle2: the angle of the direction (DX,DY), 4096 to a turn
counterclockwise from east."
  (let ((ax (abs dx)) (ay (abs dy)))
    (if (and (zerop ax) (zerop ay))
        0
        (let ((a (if (>= ax ay)
                     (aref *tan-angle* (truncate (* ay 1024) ax))
                     (- 1024 (aref *tan-angle* (truncate (* ax 1024) ay))))))
          (logand (cond ((and (>= dx 0) (>= dy 0)) a)
                        ((>= dy 0) (- 2048 a))
                        ((< dx 0) (+ 2048 a))
                        (t (- 4096 a)))
                  4095)))))

(defmacro player-x () "The player's x in whole map units." '(ash *px* -8))
(defmacro player-y () "The player's y in whole map units." '(ash *py* -8))

(defmacro approx-distance (dx dy)
  "P_AproxDistance"
  `(let ((dx (abs ,dx)) (dy (abs ,dy)))
     (- (+ dx dy) (ash (min dx dy) -1))))

;;; The blockmap's thing lists (p_maputl.c)

(defcompiled link-thing (th)
  "P_SetThingPosition: note TH's subsector and put it first in its
blockmap cell's list; outside the blockmap it is in no list."
  (let* ((x (aref *th-x* th)) (y (aref *th-y* th)) (bm *blockmap*)
         (bx (ash (- x (aref bm 0)) -7)) (by (ash (- y (aref bm 1)) -7)))
    (aset (point-subsector x y) *th-ss* th)
    (if (and (>= bx 0) (< bx (aref bm 2)) (>= by 0) (< by (aref bm 3)))
        (let ((cell (+ (* by (aref bm 2)) bx)))
          (aset (aref *block-things* cell) *th-bnext* th)
          (aset th *block-things* cell)
          (aset cell *th-cell* th))
        (aset -1 *th-cell* th))))

(defcompiled unlink-thing (th)
  "P_UnsetThingPosition: take TH out of its cell's list. TH's own link is
kept, so a walk of the list standing on TH can go on past it."
  (let ((cell (aref *th-cell* th)))
    (when (>= cell 0)
      (if (= (aref *block-things* cell) th)
          (aset (aref *th-bnext* th) *block-things* cell)
          (do ((prev (aref *block-things* cell) (aref *th-bnext* prev)))
              ((or (minusp prev) (= (aref *th-bnext* prev) th))
               (when (>= prev 0) (aset (aref *th-bnext* th) *th-bnext* prev)))))
      (aset -1 *th-cell* th))))

;;; Spawning and removing

(defcompiled spawn-thing (type x y degrees)
  "P_SpawnMobj: a thing of TYPE at (X,Y) on the floor, facing DEGREES
rounded down to 45 (P_SpawnMapThing); return its index, or NIL when TYPE
is in no class or there is no room."
  (let ((class (cdr (assq type *type-class*))) (th *th-count*))
    (when (and class (< th (array-length *th-type*)))
      (setq *th-count* (1+ th))
      (aset type *th-type* th) (aset class *th-class* th)
      (aset x *th-x* th) (aset y *th-y* th)
      (aset (aref *sector-floor* (point-sector x y)) *th-z* th)
      (aset (logand (* 512 (truncate degrees 45)) 4095) *th-angle* th)
      (aset (selectq (aref *class-kind* class)
              (monster (logior *mf-solid* *mf-shootable*))
              (item *mf-special*)
              (otherwise *mf-solid*))
            *th-flags* th)
      (aset (aref *class-health* class) *th-health* th)
      (let ((state (aref *class-spawn* class)))
        (aset state *th-state* th)
        (aset (if (minusp state) -1 (aref *state-tics* state)) *th-tics* th))
      (aset 8 *th-movedir* th) (aset 0 *th-movecount* th)
      (aset *reaction-time* *th-reaction* th) (aset 0 *th-threshold* th)
      (aset nil *th-target* th)
      (link-thing th)
      th)))

(defcompiled remove-thing (th)
  "P_RemoveMobj"
  (unlink-thing th)
  (aset *mf-removed* *th-flags* th)
  (aset -1 *th-tics* th))

(defcompiled things-setup ()
  "P_LoadThings: spawn the loaded map's things (as P_SpawnMapThing, with
the stand tics randomized) and give the player Doom's start: 100
health, 50 bullets, the pistol ready. The random index starts at 0."
  (or *tan-angle* (setq *tan-angle* (make-tan-angle-table)))
  (setup-classes)
  (let ((n (+ (array-length *thing-type*) *spare-things*))
        (cells (* (aref *blockmap* 2) (aref *blockmap* 3))))
    (setq *th-type* (make-array n) *th-class* (make-array n) *th-x* (make-array n)
          *th-y* (make-array n) *th-z* (make-array n) *th-angle* (make-array n)
          *th-flags* (make-array n) *th-health* (make-array n) *th-state* (make-array n)
          *th-tics* (make-array n) *th-movedir* (make-array n) *th-movecount* (make-array n)
          *th-reaction* (make-array n) *th-threshold* (make-array n) *th-target* (make-array n)
          *th-ss* (make-array n) *th-cell* (make-array n) *th-bnext* (make-array n)
          *block-things* (make-array cells)
          *th-count* 0 *prndindex* 0 *kills* 0 *monster-total* 0)
    (dotimes (i cells) (aset -1 *block-things* i)))
  (dotimes (i (array-length *thing-type*))
    (let ((th (spawn-thing (aref *thing-type* i) (aref *thing-x* i) (aref *thing-y* i)
                           (aref *thing-angle* i))))
      (when th
        (when (eq (aref *class-kind* (aref *th-class* th)) 'monster)
          (setq *monster-total* (1+ *monster-total*)))
        (when (plusp (aref *th-tics* th))
          (aset (1+ (remainder (p-random) (aref *th-tics* th))) *th-tics* th)))))
  (setq *p-health* 100 *p-ammo* 50 *p-dead* nil
        *weapon-state* 0 *weapon-tics* 0 *refire* 0 *flash-tics* 0))

;;; Collision with things (p_map.c)

(defcompiled check-things (x y radius mover)
  "PIT_CheckThing over the things near the box of RADIUS at (X,Y) of
MOVER (a thing, or -1 for the player): NIL when a solid thing overlaps
it. The player picks up the items it overlaps; a monster is blocked by
the living player too. Things are as tall as the map, as in Doom."
  (let* ((bm *blockmap*) (columns (aref bm 2)) (reach (+ radius *max-radius*))
         (xl (max 0 (ash (- x reach (aref bm 0)) -7)))
         (xh (min (1- columns) (ash (- (+ x reach) (aref bm 0)) -7)))
         (yl (max 0 (ash (- y reach (aref bm 1)) -7)))
         (yh (min (1- (aref bm 3)) (ash (- (+ y reach) (aref bm 1)) -7)))
         (clear t))
    (when (and (>= mover 0) (not *p-dead*))
      (let ((blockdist (+ radius *radius*)))
        (when (and (< (abs (- (player-x) x)) blockdist) (< (abs (- (player-y) y)) blockdist))
          (setq clear nil))))
    (do ((bx xl (1+ bx))) ((or (not clear) (> bx xh)))
      (do ((by yl (1+ by))) ((or (not clear) (> by yh)))
        (do ((th (aref *block-things* (+ (* by columns) bx)) (aref *th-bnext* th)))
            ((or (not clear) (minusp th)))
          (let ((flags (aref *th-flags* th)))
            (when (and (not (= th mover))
                       (not (zerop (logand flags (logior *mf-solid* *mf-shootable* *mf-special*)))))
              (let ((blockdist (+ radius (aref *class-radius* (aref *th-class* th)))))
                (when (and (< (abs (- (aref *th-x* th) x)) blockdist)
                           (< (abs (- (aref *th-y* th) y)) blockdist))
                  (when (and (minusp mover) (not (zerop (logand flags *mf-special*))))
                    (touch-special th))
                  (unless (zerop (logand flags *mf-solid*)) (setq clear nil)))))))))
    clear))

(defcompiled give-body (n)
  "P_GiveBody: N more health up to 100; NIL when the player has 100."
  (when (< *p-health* 100)
    (setq *p-health* (min 100 (+ *p-health* n)))
    t))

(defcompiled give-ammo (n)
  "P_GiveAmmo for bullets: N more up to 200; NIL when the player has 200."
  (when (< *p-ammo* 200)
    (setq *p-ammo* (min 200 (+ *p-ammo* n)))
    t))

(defcompiled touch-special (th)
  "P_TouchSpecialThing for health and bullets: take item TH if it is within
the player's reach in height and does the player good. The other items
are left where they lie."
  (let ((delta (- (aref *th-z* th) (ash *pz* -8))))
    (when (and (not *p-dead*) (<= delta *player-height*) (>= delta -8))
      (when (selectq (aref *th-type* th)
              (2014 (setq *p-health* (min 200 (1+ *p-health*))) t)  ; health bonus
              (2011 (give-body 10))                                 ; stimpack
              (2012 (give-body 25))                                 ; medikit
              (2007 (give-ammo (if (zerop (logand *mf-dropped* (aref *th-flags* th))) 10 5)))
              (2048 (give-ammo 50))                                 ; box of bullets
              (otherwise nil))
        (remove-thing th)))))

;;; Sight (p_sight.c): the line from one thing's eyes to another's box,
;;; traced through the BSP tree, crossing only the subsectors it passes.

(defvar *sight-x* 0) (defvar *sight-y* 0) (defvar *sight-dx* 0) (defvar *sight-dy* 0)
(defvar *sight-x2* 0) (defvar *sight-y2* 0)
(defvar *sight-z* 0 "sightzstart: the eyes' height.")
;;; The heights the line may reach at its end (topslope, bottomslope):
;;; an opening at fraction F (of 1024) along the line narrows them to
;;; its height above the eyes times 1024/F.
(defvar *top-slope* 0) (defvar *bottom-slope* 0)

(defmacro divline-side (x y lx ly ldx ldy)
  "P_DivlineSide: 0 when (X,Y) is in front of (right of) the line through
(LX,LY) along (LDX,LDY), 1 behind it, 2 on it."
  `(let ((left (* ,ldy (- ,x ,lx))) (right (* (- ,y ,ly) ,ldx)))
     (cond ((< right left) 0) ((= left right) 2) (t 1))))

(defcompiled cross-subsector (ss)
  "P_CrossSubsector: NIL when a seg of subsector SS that the sight line
crosses closes it. The seg stands for its linedef: the line crosses the
linedef inside SS only where it crosses the seg."
  (let ((first (aref *ssector-first* ss)) (sx *sight-x*) (sy *sight-y*)
        (sdx *sight-dx*) (sdy *sight-dy*))
    (do ((seg first (1+ seg)) (end (+ first (aref *ssector-count* ss))) (clear t))
        ((or (not clear) (>= seg end)) clear)
      (let* ((v1 (aref *seg-v1* seg)) (v2 (aref *seg-v2* seg))
             (x1 (aref *vertex-x* v1)) (y1 (aref *vertex-y* v1))
             (x2 (aref *vertex-x* v2)) (y2 (aref *vertex-y* v2))
             (ldx (- x2 x1)) (ldy (- y2 y1)))
        (unless (or (= (divline-side x1 y1 sx sy sdx sdy) (divline-side x2 y2 sx sy sdx sdy))
                    (= (divline-side sx sy x1 y1 ldx ldy)
                       (divline-side *sight-x2* *sight-y2* x1 y1 ldx ldy)))
          (let ((back (aref *seg-back* seg)))
            (if (minusp back)
                (setq clear nil)            ; not two-sided
                (let* ((front (aref *seg-front* seg))
                       (ff (aref *sector-floor* front)) (bf (aref *sector-floor* back))
                       (fc (aref *sector-ceiling* front)) (bc (aref *sector-ceiling* back))
                       (top (min fc bc)) (bottom (max ff bf)))
                  (cond ((and (= ff bf) (= fc bc)))
                        ((>= bottom top) (setq clear nil))  ; a closed door
                        (t (let* ((den (- (* ldy sdx) (* ldx sdy)))
                                  ;; P_InterceptVector2: where along the sight line
                                  (frac (max 1 (if (zerop den)
                                                   0
                                                   (truncate (* 1024 (+ (* (- x1 sx) ldy) (* (- sy y1) ldx)))
                                                             den)))))
                             (unless (= ff bf)
                               (setq *bottom-slope* (max *bottom-slope* (truncate (* (- bottom *sight-z*) 1024) frac))))
                             (unless (= fc bc)
                               (setq *top-slope* (min *top-slope* (truncate (* (- top *sight-z*) 1024) frac))))
                             (when (<= *top-slope* *bottom-slope*) (setq clear nil)))))))))))))

(defcompiled cross-bsp-node (bspnum)
  "P_CrossBSPNode: NIL when the sight line is closed in subtree BSPNUM.
The side the line starts on first; the other side only if it ends there."
  (if (minusp bspnum)
      (cross-subsector (- -1 bspnum))
      (let* ((nx (aref *node-x* bspnum)) (ny (aref *node-y* bspnum))
             (ndx (aref *node-dx* bspnum)) (ndy (aref *node-dy* bspnum))
             (side (divline-side *sight-x* *sight-y* nx ny ndx ndy)))
        (when (= side 2) (setq side 0))
        (and (cross-bsp-node (aref *node-child* (+ bspnum bspnum side)))
             (or (= side (divline-side *sight-x2* *sight-y2* nx ny ndx ndy))
                 (cross-bsp-node (aref *node-child* (+ bspnum bspnum (- 1 side)))))))))

(defcompiled check-sight (x1 y1 z1 h1 x2 y2 z2 h2)
  "P_CheckSight without the REJECT table: can a thing of height H1
standing at (X1,Y1,Z1) see any of a thing of height H2 at (X2,Y2,Z2)?"
  (setq *sight-x* x1 *sight-y* y1 *sight-dx* (- x2 x1) *sight-dy* (- y2 y1)
        *sight-x2* x2 *sight-y2* y2
        *sight-z* (- (+ z1 h1) (ash h1 -2)))
  (setq *top-slope* (- (+ z2 h2) *sight-z*) *bottom-slope* (- z2 *sight-z*))
  (cross-bsp-node *bsp-root*))

(defcompiled sight-to-player (th)
  "Can monster TH see the player?"
  (check-sight (aref *th-x* th) (aref *th-y* th) (aref *th-z* th)
               (aref *class-height* (aref *th-class* th))
               (player-x) (player-y) (ash *pz* -8) *player-height*))

;;; Damage (p_inter.c)

(defcompiled damage-player (damage th)
  "P_DamageMobj of the player by monster TH: a push away from TH (mass
100), and DAMAGE off the health; at 0 the player dies."
  (unless *p-dead*
    (let ((angle (point-to-angle (- (player-x) (aref *th-x* th)) (- (player-y) (aref *th-y* th))))
          (thrust (* damage 32)))  ; damage*(FRACUNIT>>3)*100/mass, in 1/256 units
      (setq *pmomx* (+ *pmomx* (ash (* thrust (aref *sine* (+ angle 1024))) -10))
            *pmomy* (+ *pmomy* (ash (* thrust (aref *sine* angle)) -10))))
    (setq *p-health* (max 0 (- *p-health* damage)))
    ;; P_KillMobj drops the weapon: no shot leaves a dead player.
    (when (zerop *p-health*) (setq *p-dead* t *weapon-state* 0 *flash-tics* 0))))

(defcompiled kill-thing (th)
  "P_KillMobj by the player: no longer shootable, into the death state
(a random 0 to 3 tics shorter), and a zombieman drops a clip."
  (let ((class (aref *th-class* th)))
    (aset (logand (aref *th-flags* th) (lognot *mf-shootable*)) *th-flags* th)
    (setq *kills* (1+ *kills*))
    (set-state th (aref *class-death* class))
    (aset (max 1 (- (aref *th-tics* th) (logand (p-random) 3))) *th-tics* th)
    (let ((drop (aref *class-drop* class)))
      (when drop
        (let ((new (spawn-thing drop (aref *th-x* th) (aref *th-y* th) 0)))
          (when new (aset (logior (aref *th-flags* new) *mf-dropped*) *th-flags* new)))))))

(defcompiled damage-thing (th damage)
  "P_DamageMobj of monster TH by the player: DAMAGE off its health; it
dies at 0 or below, else it may flinch (its pain chance in 256), and it
turns on the player."
  (let ((class (aref *th-class* th)) (health (- (aref *th-health* th) damage)))
    (aset health *th-health* th)
    (if (<= health 0)
        (kill-thing th)
        (progn
          (when (< (p-random) (aref *class-painchance* class))
            (aset (logior (aref *th-flags* th) *mf-justhit*) *th-flags* th)
            (set-state th (aref *class-pain* class)))
          (aset 0 *th-reaction* th)
          (when (zerop (aref *th-threshold* th))
            (aset t *th-target* th)
            (aset *base-threshold* *th-threshold* th)
            (when (= (aref *th-state* th) (aref *class-spawn* class))
              (set-state th (aref *class-see* class))))))))

;;; Monster movement (p_enemy.c, p_map.c)

(defcompiled monster-try-move (th x y)
  "P_TryMove for monster TH to (X,Y): move it and return T, or NIL when a
thing or line blocks it, the opening is under its height, or the floor
there is more than a step up or stands more than a step above a drop."
  (let* ((class (aref *th-class* th)) (height (aref *class-height* class)) (z (aref *th-z* th)))
    (when (and (check-position x y (aref *class-radius* class) th)
               (>= (- *tm-ceiling* *tm-floor*) height)
               (>= (- *tm-ceiling* z) height)
               (<= (- *tm-floor* z) *max-step*)
               (<= (- *tm-floor* *tm-dropoff*) *max-step*))
      (unlink-thing th)
      (aset x *th-x* th) (aset y *th-y* th) (aset *tm-floor* *th-z* th)
      (link-thing th)
      t)))

(defcompiled monster-use-line (line)
  "P_UseSpecialLine for a monster: it opens the doors of special 1 that
are not secret (flag 32), and turns a closing one around
(EV_VerticalDoor; the locked doors 32 to 34 pass P_UseSpecialLine but
EV_VerticalDoor refuses a monster). T when it used LINE."
  (when (and (= (aref *line-special* line) 1)
             (zerop (logand 32 (aref *line-flags* line))))
    (let* ((sector (aref *line-back* line))
           (door (and (>= sector 0) (aref *sector-thinker* sector))))
      (cond ((minusp sector) nil)
            ((null door) (vertical-door line) t)
            (t (when (and (eq (thinker-kind door) 'door) (= (thinker-direction door) -1))
                 (setf (thinker-direction door) 1))
               t)))))

;;; Directions 0 to 7 from east counterclockwise by 45 degrees; 8 none.
(defconst *dir-x* (fillarray (make-array 8) '(1 1 0 -1 -1 -1 0 1)))
(defconst *dir-y* (fillarray (make-array 8) '(0 1 1 1 0 -1 -1 -1)))
(defconst *opposite* (fillarray (make-array 9) '(4 5 6 7 0 1 2 3 8)))
(defconst *diags* (fillarray (make-array 4) '(3 1 5 7)) "NW NE SW SE")

(defcompiled p-move (th)
  "P_Move: step monster TH its speed along its direction (diagonals
47000/65536 of it). Blocked, it opens the doors it touched; T if it
moved or opened one."
  (let ((dir (aref *th-movedir* th)))
    (if (= dir 8)
        nil
        (let* ((speed (aref *class-speed* (aref *th-class* th)))
               (step (if (oddp dir) (ash (* speed 47000) -16) speed)))
          (cond ((monster-try-move th (+ (aref *th-x* th) (* step (aref *dir-x* dir)))
                                   (+ (aref *th-y* th) (* step (aref *dir-y* dir))))
                 t)
                ((zerop *spechit-count*) nil)
                (t (aset 8 *th-movedir* th)
                   (let ((good nil))
                     (do ((i (1- *spechit-count*) (1- i))) ((minusp i) good)
                       (when (monster-use-line (aref *spechit* i)) (setq good t))))))))))

(defcompiled try-walk (th)
  "P_TryWalk"
  (when (p-move th)
    (aset (logand (p-random) 15) *th-movecount* th)
    t))

(defcompiled try-dirs (th from step turnaround)
  "P_NewChaseDir's search: the eight directions from FROM by STEP, all but
TURNAROUND; T when one walks."
  (do ((dir from (+ dir step)) (n 0 (1+ n))) ((= n 8) nil)
    (when (and (not (= dir turnaround))
               (progn (aset dir *th-movedir* th) (try-walk th)))
      (return t))))

(defcompiled new-chase-dir (th)
  "P_NewChaseDir: pick monster TH's direction toward the player: the
diagonal, then the two straight directions (the farther axis first, or
at random), then the old direction, then any but back, then back."
  (let* ((olddir (aref *th-movedir* th)) (turnaround (aref *opposite* olddir))
         (dx (- (player-x) (aref *th-x* th))) (dy (- (player-y) (aref *th-y* th)))
         (d1 (cond ((> dx 10) 0) ((< dx -10) 4) (t 8)))
         (d2 (cond ((< dy -10) 6) ((> dy 10) 2) (t 8))))
    (or (and (not (= d1 8)) (not (= d2 8))
             (let ((diag (aref *diags* (+ (if (minusp dy) 2 0) (if (plusp dx) 1 0)))))
               (aset diag *th-movedir* th)
               (and (not (= diag turnaround)) (try-walk th))))
        (progn
          (when (or (> (p-random) 200) (> (abs dy) (abs dx)))
            (let ((d d1)) (setq d1 d2 d2 d)))
          (when (= d1 turnaround) (setq d1 8))
          (when (= d2 turnaround) (setq d2 8))
          nil)
        (and (not (= d1 8)) (progn (aset d1 *th-movedir* th) (try-walk th)))
        (and (not (= d2 8)) (progn (aset d2 *th-movedir* th) (try-walk th)))
        (and (not (= olddir 8)) (progn (aset olddir *th-movedir* th) (try-walk th)))
        (if (oddp (p-random))
            (try-dirs th 0 1 turnaround)
            (try-dirs th 7 -1 turnaround))
        (and (not (= turnaround 8)) (progn (aset turnaround *th-movedir* th) (try-walk th)))
        (progn (aset 8 *th-movedir* th) nil))))

;;; Monster actions (p_enemy.c)

(defcompiled look-for-player (th allaround)
  "P_LookForPlayers: T, and the player becomes TH's target, when TH sees
the living player in front of it (or anywhere if ALLAROUND, or within
melee range)."
  (let ((dx (- (player-x) (aref *th-x* th))) (dy (- (player-y) (aref *th-y* th))))
    (when (and (not *p-dead*)
               (or allaround
                   (let ((an (logand (- (point-to-angle dx dy) (aref *th-angle* th)) 4095)))
                     (or (<= an 1024) (>= an 3072)))
                   (<= (approx-distance dx dy) *melee-range*))
               (sight-to-player th))
      (aset t *th-target* th)
      t)))

(defcompiled check-melee-range (th)
  "P_CheckMeleeRange"
  (and (aref *th-target* th) (not *p-dead*)
       (< (approx-distance (- (player-x) (aref *th-x* th)) (- (player-y) (aref *th-y* th)))
          (+ (- *melee-range* 20) *radius*))
       (sight-to-player th)))

(defcompiled check-missile-range (th)
  "P_CheckMissileRange: whether TH shoots now: it must see the player; at
once after being hurt, never while reacting, otherwise less often the
farther the player is."
  (cond ((not (sight-to-player th)) nil)
        ((not (zerop (logand *mf-justhit* (aref *th-flags* th))))
         (aset (logand (aref *th-flags* th) (lognot *mf-justhit*)) *th-flags* th)
         t)
        ((plusp (aref *th-reaction* th)) nil)
        (t (let ((dist (- (approx-distance (- (player-x) (aref *th-x* th))
                                           (- (player-y) (aref *th-y* th)))
                          64)))
             (when (minusp (aref *class-melee* (aref *th-class* th))) (setq dist (- dist 128)))
             (not (< (p-random) (min dist 200)))))))

(defcompiled face-target (th)
  "A_FaceTarget"
  (aset (point-to-angle (- (player-x) (aref *th-x* th)) (- (player-y) (aref *th-y* th)))
        *th-angle* th))

(defcompiled monster-shot (th angle damage)
  "P_LineAttack by monster TH along ANGLE: DAMAGE to the player when the
line passes within the player's radius, within MISSILERANGE, and TH can
see the player."
  (let* ((dx (- (player-x) (aref *th-x* th))) (dy (- (player-y) (aref *th-y* th)))
         (cos (aref *sine* (+ angle 1024))) (sin (aref *sine* angle))
         (depth (ash (+ (* dx cos) (* dy sin)) -10)))
    (when (and (plusp depth) (<= depth *missile-range*)
               (<= (abs (ash (- (* dx sin) (* dy cos)) -10)) *radius*)
               (sight-to-player th))
      (damage-player damage th))))

(defcompiled bullet-attack (th spread sides)
  "One shot of A_PosAttack or A_SPosAttack: aimed at the player, off by
SPREAD times the difference of two random numbers (1/4096 turn each),
for 3 times 1 to SIDES damage."
  (let* ((angle (logand (+ (aref *th-angle* th) (* spread (- (p-random) (p-random)))) 4095))
         (damage (* 3 (1+ (remainder (p-random) sides)))))
    (monster-shot th angle damage)))

(defcompiled a-look (th)
  "A_Look: wake on seeing the player."
  (aset 0 *th-threshold* th)
  (when (look-for-player th nil)
    (set-state th (aref *class-see* (aref *th-class* th)))))

(defcompiled a-chase (th)
  "A_Chase: turn toward the direction of travel; attack in melee range or
when the missile check says so (not twice running); else move on."
  (let ((class (aref *th-class* th)) (dir (aref *th-movedir* th)))
    (when (plusp (aref *th-reaction* th)) (aset (1- (aref *th-reaction* th)) *th-reaction* th))
    (when (plusp (aref *th-threshold* th))
      (aset (if *p-dead* 0 (1- (aref *th-threshold* th))) *th-threshold* th))
    (when (< dir 8)
      (let* ((angle (logand (aref *th-angle* th) 3584))
             (delta (- (logand (+ (- angle (* dir 512)) 2048) 4095) 2048)))
        (aset (logand (cond ((plusp delta) (- angle 512)) ((minusp delta) (+ angle 512)) (t angle)) 4095)
              *th-angle* th)))
    (cond ((or (not (aref *th-target* th)) *p-dead*)
           (unless (look-for-player th t) (set-state th (aref *class-spawn* class))))
          ((not (zerop (logand *mf-justattacked* (aref *th-flags* th))))
           (aset (logand (aref *th-flags* th) (lognot *mf-justattacked*)) *th-flags* th)
           (new-chase-dir th))
          ((and (>= (aref *class-melee* class) 0) (check-melee-range th))
           (set-state th (aref *class-melee* class)))
          ((and (>= (aref *class-missile* class) 0)
                (zerop (aref *th-movecount* th))
                (check-missile-range th))
           (set-state th (aref *class-missile* class))
           (aset (logior (aref *th-flags* th) *mf-justattacked*) *th-flags* th))
          (t (aset (1- (aref *th-movecount* th)) *th-movecount* th)
             (when (or (minusp (aref *th-movecount* th)) (not (p-move th)))
               (new-chase-dir th))))))

(defcompiled thing-action (th action)
  "Run state ACTION for monster TH."
  (selectq action
    (look (a-look th))
    (chase (a-chase th))
    (face (face-target th))
    (pos-attack (face-target th) (bullet-attack th 1 5))
    (spos-attack (face-target th) (dotimes (i 3) (bullet-attack th 1 5)))
    ;; A_TroopAttack: a claw in melee range, else a fireball; here the
    ;; fireball is a shot at twice a zombieman's spread, for 3 to 24.
    (troop-attack (face-target th)
                  (if (check-melee-range th)
                      (damage-player (* 3 (1+ (remainder (p-random) 8))) th)
                      (bullet-attack th 2 8)))
    (sarg-attack (face-target th)
                 (when (check-melee-range th)
                   (damage-player (* 4 (1+ (remainder (p-random) 10))) th)))
    (fall (aset (logand (aref *th-flags* th) (lognot *mf-solid*)) *th-flags* th))))

(defcompiled set-state (th state)
  "P_SetMobjState: put TH in STATE and run its action, and so on through
the states of 0 tics."
  (do ((st state)) (nil)
    (aset st *th-state* th)
    (aset (aref *state-tics* st) *th-tics* th)
    (let ((action (aref *state-action* st)))
      (when action (thing-action th action)))
    (setq st (aref *state-next* st))
    (unless (zerop (aref *th-tics* th)) (return nil))))

(defcompiled things-tic ()
  "P_MobjThinker's state part for every thing: count down the tics of its
state and go on to the next (items and the dead have -1)."
  (dotimes (th *th-count*)
    (let ((tics (aref *th-tics* th)))
      (when (plusp tics)
        (aset (1- tics) *th-tics* th)
        (when (= tics 1) (set-state th (aref *state-next* (aref *th-state* th))))))))

;;; The pistol (p_pspr.c)

(defcompiled aim-thing (angle)
  "The thing a shot from the player along ANGLE hits: the nearest
shootable one whose box the line passes within MISSILERANGE, if the
player can see it; else NIL."
  (let ((x (player-x)) (y (player-y))
        (cos (aref *sine* (+ angle 1024))) (sin (aref *sine* angle))
        (best nil) (best-depth *missile-range*))
    (dotimes (th *th-count*)
      (unless (zerop (logand *mf-shootable* (aref *th-flags* th)))
        (let* ((dx (- (aref *th-x* th) x)) (dy (- (aref *th-y* th) y))
               (depth (ash (+ (* dx cos) (* dy sin)) -10)))
          (when (and (plusp depth) (<= depth best-depth)
                     (<= (abs (ash (- (* dx sin) (* dy cos)) -10))
                         (aref *class-radius* (aref *th-class* th))))
            (setq best th best-depth depth)))))
    (and best
         (check-sight x y (ash *pz* -8) *player-height* (aref *th-x* best) (aref *th-y* best)
                      (aref *th-z* best) (aref *class-height* (aref *th-class* best)))
         best)))

(defcompiled fire-pistol ()
  "A_FirePistol and P_GunShot: a bullet for 5, 10 or 15, straight ahead
for the first shot and off by up to 1/64 turn when the trigger is held."
  (setq *p-ammo* (1- *p-ammo*) *flash-tics* 7)
  (let* ((damage (* 5 (1+ (remainder (p-random) 3))))
         (angle (if (zerop *refire*)
                    *view-angle*
                    (logand (+ *view-angle* (ash (- (p-random) (p-random)) -2)) 4095)))
         (target (aim-thing angle)))
    (when target (damage-thing target damage))))

(defcompiled weapon-tic (fire)
  "P_MovePsprites for the pistol: S_PISTOL1 4 tics, S_PISTOL2 6 (it
fires), S_PISTOL3 4, S_PISTOL4 5 (A_ReFire: again at once while FIRE is
held), then ready (A_WeaponReady: fires while FIRE is held)."
  (when (plusp *flash-tics*) (setq *flash-tics* (1- *flash-tics*)))
  (when (and (plusp *weapon-state*) (zerop (setq *weapon-tics* (1- *weapon-tics*))))
    (selectq *weapon-state*
      (1 (setq *weapon-state* 2 *weapon-tics* 6) (fire-pistol))
      (2 (setq *weapon-state* 3 *weapon-tics* 4))
      (3 (setq *weapon-state* 4 *weapon-tics* 5)
         (if (and fire (plusp *p-ammo*) (not *p-dead*))
             (setq *refire* (1+ *refire*) *weapon-state* 1 *weapon-tics* 4)
             (setq *refire* 0)))
      (4 (setq *weapon-state* 0))))
  (when (and (zerop *weapon-state*) fire (plusp *p-ammo*) (not *p-dead*))
    (setq *weapon-state* 1 *weapon-tics* 4)))

(defcompiled death-tic (use)
  "P_DeathThink: the eyes sink to 6 units above the floor; USE starts the
level again (PLAY-RESTART in lisp/play.lisp)."
  (when (> *p-view-height* (* 6 256)) (setq *p-view-height* (- *p-view-height* 256)))
  (setq *view-z* (min (ash (+ *pz* *p-view-height*) -8) (- *p-ceiling* 4)))
  (run-thinkers)
  (when use (play-restart)))

;;; Drawing

(defcompiled fig-line (x0 y0 x1 y1)
  "Draw (X0,Y0)-(X1,Y1) clipped to the view."
  (when (> x0 x1)
    (let ((x x0) (y y0)) (setq x0 x1 y0 y1 x1 x y1 y)))
  (let ((xmax (1- *view-width*)))
    (unless (or (< x1 0) (> x0 xmax))
      (when (< x0 0)
        (setq y0 (+ y0 (truncate (* (- y1 y0) (- x0)) (- x1 x0))) x0 0))
      (when (> x1 xmax)
        (setq y1 (+ y1 (truncate (* (- y0 y1) (- x1 xmax)) (- x1 x0))) x1 xmax))
      (draw-line x0 y0 x1 y1))))

(defcompiled draw-figure (lines x y w h)
  "Draw the figure LINES (see *FIGURES*) with its centre's foot at column
X, row Y, W columns to its radius and H rows tall."
  (dolist (l lines)
    (fig-line (+ x (ash (* w (first l)) -3)) (- y (ash (* h (second l)) -4))
              (+ x (ash (* w (third l)) -3)) (- y (ash (* h (fourth l)) -4)))))

(defcompiled draw-things ()
  "Draw each thing in front of the viewer that stands in a subsector this
frame's BSP walk reached, as its figure facing the viewer; a dead
monster as a corpse. Not clipped by walls: a thing in a reached
subsector shows even where a nearer wall hides part of it."
  (let ((frame *frame-number*) (seen *ssector-seen*) (vx *view-x*) (vy *view-y*) (vz *view-z*))
    (dotimes (th *th-count*)
      (when (and (zerop (logand *mf-removed* (aref *th-flags* th)))
                 (= (aref seen (aref *th-ss* th)) frame))
        (let* ((dx (- (aref *th-x* th) vx)) (dy (- (aref *th-y* th) vy))
               (z (view-depth dx dy)))
          (when (>= z *min-thing-depth*)
            (let* ((class (aref *th-class* th))
                   (x (+ *center-x* (truncate (* (view-right dx dy) *focal-x*) z)))
                   (w (truncate (* (aref *class-radius* class) *focal-x*) z)))
              (when (and (>= (+ x w) 0) (< (- x w) *view-width*))
                (draw-figure (if (plusp (aref *th-health* th)) (aref *class-figure* class) *corpse-figure*)
                             x (- *center-y* (truncate (* (- (aref *th-z* th) vz) *focal-y*) z))
                             w (truncate (* (aref *class-height* class) *focal-y*) z))))))))))

(defcompiled draw-weapon ()
  "The crosshair, the pistol at the bottom of the view and, for 7 tics
after a shot (S_PISTOLFLASH), its muzzle flash."
  (draw-line 249 160 253 160) (draw-line 259 160 263 160)
  (draw-line 256 153 256 157) (draw-line 256 163 256 167)
  (draw-line 250 319 250 292) (draw-line 262 319 262 292) (draw-line 250 292 262 292)
  (draw-line 253 292 253 280) (draw-line 259 292 259 280) (draw-line 253 280 259 280)
  (when (plusp *flash-tics*)
    (draw-line 256 274 256 254) (draw-line 252 276 238 266) (draw-line 260 276 274 266)
    (draw-line 251 279 234 280) (draw-line 261 279 278 280)
    (draw-line 254 275 246 258) (draw-line 258 275 266 258)))

(defcompiled draw-overlay ()
  "Draw the things and the weapon into the view buffer."
  (let ((buffer *buffer*))
    (tv:prepare-sheet (buffer)
      (draw-things)
      (unless *p-dead* (draw-weapon)))))

;;; The status line under the view, written only when it changes.
(defvar *hud-health* -1) (defvar *hud-ammo* -1) (defvar *hud-kills* -1) (defvar *hud-dead* nil)

(defcompiled show-hud ()
  "Write health, bullets and kills under the view, and on death how to
start again."
  (unless (and (= *hud-health* *p-health*) (= *hud-ammo* *p-ammo*) (= *hud-kills* *kills*)
               (eq *hud-dead* *p-dead*))
    (setq *hud-health* *p-health* *hud-ammo* *p-ammo* *hud-kills* *kills* *hud-dead* *p-dead*)
    (send terminal-io ':set-cursorpos 0 (+ *view-height* 8))
    (send terminal-io ':clear-eol)
    (format terminal-io "HEALTH ~D%   AMMO ~D   KILLS ~D OF ~D" *p-health* *p-ammo* *kills* *monster-total*)
    (when *p-dead* (format terminal-io "   YOU DIED: press E to start again"))))
