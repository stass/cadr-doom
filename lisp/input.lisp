;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Input test: how a running program sees the keyboard without blocking.
;;;
;;; (INPUT-TEST N) polls N times, one poll per 60th of a second
;;; (PROCESS-SLEEP 1), and logs to OZ: /download/input.text:
;;;   key W   each change of (TV:KEY-STATE #/w), the key's up/down state
;;;   char    each character :TYI-NO-HANG returns from the input buffer
;;; Each entry carries the poll number and TIME:MICROSECOND-TIME.
;;; Run it with an event log that holds W down for a while (see README.md):
;;; one char while held means no auto-repeat; KEY-STATE gives the hold.

(defun input-test (n)
  (let ((log nil) (was-down nil))
    (dotimes (i n)
      (let ((down (tv:key-state #/w))
            (ch (send terminal-io ':tyi-no-hang)))
        (when ch
          (push (list 'char ch i (time:microsecond-time)) log))
        (unless (eq down was-down)
          (push (list 'key-w (if down 'down 'up) i (time:microsecond-time)) log)
          (setq was-down down)))
      (process-sleep 1))
    (with-open-file (s "OZ: //download//input.text" ':direction ':output)
      (dolist (entry (reverse log))
        (format s "~{~S~^ ~}~%" entry)))
    (length log)))
