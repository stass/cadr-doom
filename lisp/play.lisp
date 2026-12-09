;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Playing a map: (doom-play) after lisp/render.lisp, lisp/world.lisp,
;;; lisp/things.lisp and (doom-load file). W and S move forward and back,
;;; A and D turn left and right, comma and period step left and right,
;;; E or Space uses (opens a door ahead; after death, starts again), F
;;; fires the pistol, Tab (or Alt Mode) stops play for the menu, Q quits.
;;; Play also stops when the player uses an exit (*EXIT-KIND*).
;;;
;;; Each frame draws the view, then runs the tics (35 a second, as Doom)
;;; that the clock says have passed since the last frame, each with the
;;; keys held now (G_BuildTiccmd with the walking speeds), so the walk
;;; goes at Doom's speed however long a frame takes. The clock is
;;; TIME:MICROSECOND-TIME: host time on the webcadr page and under
;;; `lm --interactive`, a count of macroinstructions in a deterministic
;;; run (README.md, "Playing").
;;;
;;; The keys are polled with TV:KEY-STATE every frame and the input
;;; buffer is drained, as System 100 does not repeat a held key
;;; (docs/stage1.md); a tap of E, Space or F shorter than a frame still
;;; counts.

(defconst *forward-move* 25 "forwardmove[0]: walking.")
(defconst *side-move* 24 "sidemove[0]")
(defconst *turn-fast* 40 "angleturn[0], 640 in Doom's 65536 to a turn.")
(defconst *turn-slow* 20 "angleturn[2], for the first SLOWTURNTICS tics of a turn.")
(defconst *slow-turn-tics* 6)
(defconst *tic-microseconds* 28571 "A tic: Doom runs 35 a second.")
(defconst *max-tics* 8 "Tics run at most a frame; a longer frame loses time.")

(defmacro key-down (char) `(tv:key-state ,char))

(defvar *use-tapped* nil "E or Space was typed since the last tic ran.")
(defvar *fire-tapped* nil "F was typed since the last tic ran.")
(defvar *menu-tapped* nil "Tab or Alt Mode was typed: play stops for the menu.")

(defcompiled drain-input ()
  "Throw away the characters typed so far; note a use key in
*USE-TAPPED* and fire in *FIRE-TAPPED*, and return true if Q was among
them, so a tap shorter than a frame still counts."
  (do ((c (send *play-window* ':tyi-no-hang) (send *play-window* ':tyi-no-hang))
       (quit nil))
      ((null c) quit)
    (cond ((memq c '(#/q #/Q)) (setq quit t))
          ((memq c '(32 #/e #/E)) (setq *use-tapped* t))
          ((memq c '(#/f #/F)) (setq *fire-tapped* t))
          ((memq c '(137 27)) (setq *menu-tapped* t)))))  ; Tab, Alt Mode (lisp/menu.lisp *KEY-TAB*)

(defvar *tic-clock* 0 "TIME:MICROSECOND-TIME at the last frame.")
(defvar *tic-rest* 0 "Microseconds since the last tic that ran.")
;;; *TICS*, the tics run since PLAY-SETUP, is in lisp/sprites.lisp (messages time out by it).

(defcompiled elapsed-tics ()
  "The tics due since the last call, at most *MAX-TICS*."
  (let* ((now (time:microsecond-time))
         ;; A clock that wraps or jumps counts as no time passing.
         (elapsed (- now *tic-clock*))
         (rest (+ *tic-rest* (if (and (> elapsed 0) (< elapsed 1000000)) elapsed 0)))
         (tics (min *max-tics* (truncate rest *tic-microseconds*))))
    (setq *tic-clock* now
          *tic-rest* (if (= tics *max-tics*) 0 (- rest (* tics *tic-microseconds*)))
          *tics* (+ *tics* tics))
    tics))

(defcompiled play-loop ()
  "Draw and run tics until Q, the menu key or an exit; return the frames
drawn. A tic runs the
player (or, dead, P_DeathThink), the pistol and the things, in Doom's
order (P_Ticker: players, then thinkers)."
  (setq *tic-clock* (time:microsecond-time) *tic-rest* 0 *use-tapped* nil *fire-tapped* nil *menu-tapped* nil)
  (do ((frames 0 (1+ frames)) (quit nil))
      ((or quit (key-down #/q) *menu-tapped* *exit-kind*) frames)
    (setq quit (drain-input))
    (render-view)
    (draw-overlay)
    (draw-message)
    (show-view)
    (show-status)
    (let ((forward (cond ((key-down #/w) *forward-move*) ((key-down #/s) (- *forward-move*)) (t 0)))
          (side (cond ((key-down #/.) *side-move*) ((key-down #/,) (- *side-move*)) (t 0)))
          (turning (cond ((key-down #/a) 1) ((key-down #/d) -1) (t 0)))
          (use (or (key-down #/e) (key-down 32) *use-tapped*))
          (fire (or (key-down #/f) *fire-tapped*)))
      (dotimes (i (elapsed-tics))
        (setq *turn-held* (if (zerop turning) 0 (1+ *turn-held*)))
        (if *p-dead*
            (death-tic use)
            (player-tic forward side
                        (* turning (if (< *turn-held* *slow-turn-tics*) *turn-slow* *turn-fast*))
                        use))
        (weapon-tic fire)
        (things-tic)
        (setq *use-tapped* nil *fire-tapped* nil)))
    (sync-view)))

(defvar *play-frames* 0 "Frames drawn by the last DOOM-PLAY.")
(defvar *play-time* 0 "Macroinstructions the last DOOM-PLAY took.")

(defvar *start-x* 0) (defvar *start-y* 0) (defvar *start-angle* 0)
(defvar *level-start* 0 "*TICS* when the level last started: its time is counted from there.")

(defun play-restart ()
  "Start the level again (G_DoReborn): the map as loaded, its things, and
the player at the start with Doom's health and bullets."
  (world-setup)
  (things-setup)
  (setq *status-drawn* nil *level-start* *tics* *message-until* 0)
  (player-start *start-x* *start-y* *start-angle*)
  ;; G_PlayerReborn: a use key still down from the restart does not use.
  (setq *use-down* t))

(defun play-setup (x y degrees)
  "Set up play from player 1's start, or from (X,Y) facing DEGREES."
  (doom-setup)
  (doom-place 0 0)
  (setq *tics* 0)
  (setq *start-x* (or x *view-x*) *start-y* (or y *view-y*)
        *start-angle* (if degrees (truncate (* degrees 4096) 360) *view-angle*))
  (play-restart))

(defun doom-play (&optional x y degrees)
  "Play the loaded map from player 1's start, or from (X,Y) facing
DEGREES, until Q (or the menu key, or an exit: DOOM-MAIN in
lisp/level.lisp plays on from those), on the play window over the whole screen with the
who-line blacked out; then give the screen back to the Listener."
  (play-setup x y degrees)
  ;; Keys typed while setting up do not act on the first frame.
  (send *play-window* ':clear-input)
  ;; However play ends, even by an error or an abort, the Listener gets
  ;; the screen and the who-line back.
  (let ((inhibited tv:inhibit-who-line))
    (unwind-protect
        (unwind-protect
            (let ((start (time:microsecond-time)))
              (who-line-hide)
              (setq *play-frames* (play-loop)
                    *play-time* (- (time:microsecond-time) start))
              (drain-input))
          (play-screen-off))
      (who-line-restore inhibited)))
  *play-frames*)

(defun doom-play-report ()
  "Write where the last DOOM-PLAY ended to OZ: //download//play.text."
  (with-open-file (s "OZ: //download//play.text" ':direction ':output)
    (format s "frames ~D tics ~D macroinstructions ~D view ~D ~D ~D angle ~D floor ~D ceiling ~D~%"
            *play-frames* *tics* *play-time* *view-x* *view-y* *view-z* *view-angle*
            *p-floor* *p-ceiling*)
    (format s "player health ~D ammo ~D kills ~D of ~D dead ~A~%" *p-health* *p-ammo* *kills* *monster-total*
            (if *p-dead* "yes" "no"))
    (dotimes (th *th-count*)
      (when (eq (aref *class-kind* (aref *th-class* th)) 'monster)
        (format s "monster ~D type ~D at ~D ~D health ~D state ~A~%" th (aref *th-type* th)
                (aref *th-x* th) (aref *th-y* th) (aref *th-health* th)
                (if (plusp (aref *th-health* th)) "alive" "dead"))))
    (dolist (th *thinkers*)
      (format s "moving ~A sector ~D floor ~D ceiling ~D~%" (thinker-kind th) (thinker-sector th)
              (aref *sector-floor* (thinker-sector th)) (aref *sector-ceiling* (thinker-sector th))))))

(defun doom-view-frames (n things &optional x y degrees)
  "For measuring: set up play as DOOM-PLAY does, then draw N frames of
the start view, with the things and the weapon when THINGS is true."
  (play-setup x y degrees)
  (dotimes (i n)
    i
    (render-view)
    (when things (draw-overlay))
    (show-view)))
