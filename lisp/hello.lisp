;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Smoke test for tools/run-on-lispm: prints, writes a download file.

(defun hello ()
  (format t "~&Hello from the CADR at ~D~%" (time:microsecond-time))
  (with-open-file (s "OZ: //download//hello.text" ':direction ':output)
    (format s "hello ~D~%" (time:microsecond-time))))
