;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; For tools/compile-qfasl: (FRONT-DIGEST-WRITE FILE) writes to FILE a
;;; line per variable of *FRONT-STATE* (lisp/menu.lisp), its name and a
;;; digest of its value. The tool compares the digests of the state
;;; FRONT-LOAD left with those of the state loading the file FRONT-SAVE
;;; wrote gives, so that front.qfasl is known to restore every bit.

(defun front-digest (x)
  "An 18-bit number from X's contents. For an array: its type, its
dimensions and each element's digest with its place, a bit array's
elements taken 16 bits at a time (EXPAND-IMAGE's arrays are whole words
long). For anything else, SXHASH."
  (if (not (arrayp x))
      (logand (sxhash x) 262143)
      (let* ((bits (eq (array-type x) 'art-1b))
             (flat (make-array (if bits (truncate (array-length x) 16) (array-length x))
                               ':type (if bits 'art-16b (array-type x)) ':displaced-to x))
             (sum (logand (sxhash (cons (array-type x) (array-dimensions x))) 262143)))
        ;; Below 2^18, SUM times 33 plus an element's digest and place
        ;; stays a fixnum.
        (dotimes (i (array-length flat) sum)
          (setq sum (logand (+ (* sum 33) (front-digest (aref flat i)) (logand i 65535)) 262143))))))
(compile 'front-digest)

(defun front-digest-write (file)
  "Write each variable of *FRONT-STATE* and its value's digest to FILE."
  (with-open-file (s file ':direction ':output)
    (dolist (var *front-state*)
      (format s "~A ~D~%" var (front-digest (symeval var))))))
