;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Plotting speed test for the outline renderer: the cost of a small
;;; rectangle (SYS:%DRAW-RECTANGLE), a BITBLT from a cleared array, and
;;; ASETs into the bit array, each for a 2-pixel point and a 2x20 span.
;;; (plot-run MODE N W H) does N of them; the cost of one is the
;;; difference in lm's steps between N and 0, divided by N (README.md,
;;; "Measuring speed").

(defvar *plot-window* nil)
(defvar *plot-array* nil)
(defvar *plot-zero* (make-array '(32 32) ':type 'art-1b))

(defun plot-setup ()
  (setq *plot-window* (tv:make-window 'tv:window ':superior tv:main-screen ':left 0 ':top 0
                                      ':width 768 ':height 480 ':borders nil ':label nil
                                      ':blinker-p nil ':save-bits t
                                      ':deexposed-typeout-action ':permit)
        *plot-array* (tv:sheet-bit-array *plot-window*)))

(defun plot-run (mode n w h)
  (let ((s *plot-window*) (a *plot-array*) (z *plot-zero*))
    (selectq mode
      (rect (tv:prepare-sheet (s)
              (dotimes (i n) (sys:%draw-rectangle w h (logand (* i 2) 511) 100 tv:alu-andca s))))
      (blit (dotimes (i n) (bitblt tv:alu-seta w h z 0 0 a (logand (* i 2) 511) 100)))
      (aset (dotimes (i n)
              (let ((x (logand (* i 2) 511)))
                (do ((y 100 (1+ y))) ((>= y (+ 100 h)))
                  (aset 0 a x y) (aset 0 a (1+ x) y)))))
      (line (tv:prepare-sheet (s)
              (dotimes (i n) (sys:%draw-line (logand i 511) 100 (logand (+ i w) 511) (+ 100 h) tv:alu-andca t s)))))))
(compile 'plot-setup)
(compile 'plot-run)
