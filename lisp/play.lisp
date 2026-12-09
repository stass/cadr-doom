;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Playing a map: (doom-play) after lisp/render.lisp, lisp/world.lisp
;;; and (doom-load file). W and S move forward and back, A and D turn
;;; left and right, comma and period step left and right, E or Space
;;; uses (opens a door ahead), Q quits.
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
;;; (docs/stage1.md); a tap of E or Space shorter than a frame still uses.

(defconst *forward-move* 25 "forwardmove[0]: walking.")
(defconst *side-move* 24 "sidemove[0]")
(defconst *turn-fast* 40 "angleturn[0], 640 in Doom's 65536 to a turn.")
(defconst *turn-slow* 20 "angleturn[2], for the first SLOWTURNTICS tics of a turn.")
(defconst *slow-turn-tics* 6)
(defconst *tic-microseconds* 28571 "A tic: Doom runs 35 a second.")
(defconst *max-tics* 8 "Tics run at most a frame; a longer frame loses time.")

(defmacro key-down (char) `(tv:key-state ,char))

(defvar *use-tapped* nil "E or Space was typed since the last tic ran.")

(defcompiled drain-input ()
  "Throw away the characters typed so far; note a use key in
*USE-TAPPED*, and return true if Q was among them, so a tap shorter
than a frame still counts."
  (do ((c (send terminal-io ':tyi-no-hang) (send terminal-io ':tyi-no-hang))
       (quit nil))
      ((null c) quit)
    (cond ((memq c '(#/q #/Q)) (setq quit t))
          ((memq c '(32 #/e #/E)) (setq *use-tapped* t)))))

(defvar *tic-clock* 0 "TIME:MICROSECOND-TIME at the last frame.")
(defvar *tic-rest* 0 "Microseconds since the last tic that ran.")
(defvar *tics* 0 "Tics run since DOOM-PLAY started.")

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
  "Draw and run tics until Q; return the frames drawn."
  (setq *tic-clock* (time:microsecond-time) *tic-rest* 0 *tics* 0 *use-tapped* nil)
  (do ((frames 0 (1+ frames)) (quit nil))
      ((or quit (key-down #/q)) frames)
    (setq quit (drain-input))
    (render-frame)
    (let ((forward (cond ((key-down #/w) *forward-move*) ((key-down #/s) (- *forward-move*)) (t 0)))
          (side (cond ((key-down #/.) *side-move*) ((key-down #/,) (- *side-move*)) (t 0)))
          (turning (cond ((key-down #/a) 1) ((key-down #/d) -1) (t 0)))
          (use (or (key-down #/e) (key-down 32) *use-tapped*)))
      (dotimes (i (elapsed-tics))
        (setq *turn-held* (if (zerop turning) 0 (1+ *turn-held*)))
        (player-tic forward side
                    (* turning (if (< *turn-held* *slow-turn-tics*) *turn-slow* *turn-fast*))
                    use)
        (setq *use-tapped* nil)))
    (sync-view)))

(defvar *play-frames* 0 "Frames drawn by the last DOOM-PLAY.")
(defvar *play-time* 0 "Macroinstructions the last DOOM-PLAY took.")

(defun doom-play (&optional x y degrees)
  "Play the loaded map from player 1's start, or from (X,Y) facing
DEGREES, until Q, then give the Listener back."
  (doom-setup)
  (world-setup)
  (doom-place 0 0)
  (player-start (or x *view-x*) (or y *view-y*)
                (if degrees (truncate (* degrees 4096) 360) *view-angle*))
  (let ((start (time:microsecond-time)))
    (setq *play-frames* (play-loop)
          *play-time* (- (time:microsecond-time) start)))
  (drain-input)
  (send terminal-io ':clear-input)
  (send terminal-io ':clear-screen)
  *play-frames*)

(defun doom-play-report ()
  "Write where the last DOOM-PLAY ended to OZ: //download//play.text."
  (with-open-file (s "OZ: //download//play.text" ':direction ':output)
    (format s "frames ~D tics ~D macroinstructions ~D view ~D ~D ~D angle ~D floor ~D ceiling ~D~%"
            *play-frames* *tics* *play-time* *view-x* *view-y* *view-z* *view-angle*
            *p-floor* *p-ceiling*)
    (dolist (th *thinkers*)
      (format s "moving ~A sector ~D floor ~D ceiling ~D~%" (thinker-kind th) (thinker-sector th)
              (aref *sector-floor* (thinker-sector th)) (aref *sector-ceiling* (thinker-sector th))))))
