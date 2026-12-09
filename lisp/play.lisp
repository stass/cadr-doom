;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Walking through a map: (doom-play) after lisp/render.lisp and
;;; (doom-load file). W and S move forward and back, A and D turn left
;;; and right, comma and period step left and right, Space or Q quits.
;;; No collision yet: the player walks through walls but stays inside
;;; the map's bounding box. The eye follows the floor of the sector
;;; underfoot, easing onto a new height over a few frames.
;;;
;;; The keys are polled with TV:KEY-STATE every frame and the input
;;; buffer is drained, as System 100 does not repeat a held key
;;; (docs/stage1.md). The steps are per frame, set for about 20 frames a
;;; second (ten times a CADR).

(defconst *move-step* 16 "Map units a frame forward or back.")
(defconst *strafe-step* 12 "Map units a frame sideways.")
(defconst *turn-step* 64 "Angle a frame, 4096 to a turn: about 5.6 degrees.")
(defconst *wall-margin* 16 "How near the map's bounding box the player may go.")

;;; The map's bounding box, from its vertexes.
(defvar *map-left* 0) (defvar *map-right* 0) (defvar *map-bottom* 0) (defvar *map-top* 0)

(defcompiled find-map-bounds ()
  (let ((xs *vertex-x*) (ys *vertex-y*))
    (setq *map-left* (aref xs 0) *map-right* (aref xs 0)
          *map-bottom* (aref ys 0) *map-top* (aref ys 0))
    (dotimes (v (array-length xs))
      (setq *map-left* (min *map-left* (aref xs v)) *map-right* (max *map-right* (aref xs v))
            *map-bottom* (min *map-bottom* (aref ys v)) *map-top* (max *map-top* (aref ys v))))))

(defmacro key-down (char) `(tv:key-state ,char))

(defcompiled drain-input ()
  "Throw away the characters typed so far; true if Space or Q was among
them, so a tap shorter than a frame still quits."
  (do ((c (send terminal-io ':tyi-no-hang) (send terminal-io ':tyi-no-hang))
       (quit nil))
      ((null c) quit)
    (if (memq c '(32 #/q #/Q)) (setq quit t))))

(defcompiled play-step (forward strafe turn)
  "Turn by TURN, then move FORWARD ahead and STRAFE to the right, staying
inside the map's box; ease the eye towards the floor underfoot."
  (let* ((angle (logand (+ *view-angle* turn) 4095))
         (cos (aref *sine* (+ angle 1024))) (sin (aref *sine* angle))
         (margin *wall-margin*)
         (x (max (+ *map-left* margin)
                 (min (- *map-right* margin)
                      (+ *view-x* (ash (+ (* forward cos) (* strafe sin)) -10)))))
         (y (max (+ *map-bottom* margin)
                 (min (- *map-top* margin)
                      (+ *view-y* (ash (- (* forward sin) (* strafe cos)) -10)))))
         (target (+ (aref *sector-floor* (point-sector x y)) *eye-height*))
         (rise (- target *view-z*)))
    (setq *view-x* x *view-y* y *view-angle* angle *view-cos* cos *view-sin* sin
          ;; Half the way each frame, the last few units at once.
          *view-z* (if (< (abs rise) 3) target (+ *view-z* (truncate rise 2))))))

(defcompiled play-loop ()
  "Draw and move until Space or Q; return the frames drawn."
  (do ((frames 0 (1+ frames)) (quit nil))
      ((or quit (key-down 32) (key-down #/q)) frames)  ; 32: Space
    (setq quit (drain-input))
    (render-frame)
    (play-step (cond ((key-down #/w) *move-step*) ((key-down #/s) (- *move-step*)) (t 0))
               (cond ((key-down #/.) *strafe-step*) ((key-down #/,) (- *strafe-step*)) (t 0))
               (cond ((key-down #/a) *turn-step*) ((key-down #/d) (- *turn-step*)) (t 0)))))

(defvar *play-frames* 0 "Frames drawn by the last DOOM-PLAY.")
(defvar *play-time* 0 "Macroinstructions the last DOOM-PLAY took.")

(defun doom-play ()
  "Walk through the loaded map from player 1's start until Space or Q,
then give the Listener back."
  (find-map-bounds)
  (doom-setup)
  (doom-place 0 0)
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
    (format s "frames ~D macroinstructions ~D view ~D ~D ~D angle ~D~%"
            *play-frames* *play-time* *view-x* *view-y* *view-z* *view-angle*)))
