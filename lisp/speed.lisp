;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Speed test for a wireframe renderer on System 100.
;;;
;;; The emulator's deterministic clock advances 1 us per macroinstruction
;;; (and per clock read), so differences of TIME:MICROSECOND-TIME count
;;; macroinstructions, not host or CADR time. Work done inside one
;;; microcoded instruction (BITBLT, %DRAW-LINE, bignum arithmetic in
;;; microcode) costs one tick however long it runs; measure that work in
;;; microinstructions instead, from lm's step count (see README.md).
;;;
;;; (SPEED-SETUP) builds the data and the offscreen buffer.
;;; (SPEED-REPORT) writes macroinstruction counts to OZ: /download/speed.text.
;;; (SPEED-RUN MODE K) runs one workload K times, for step-count runs
;;; (the modes are two digits so every run types the same keys;
;;; *WORKLOADS* maps them to functions):
;;;   10 nothing, 11 whole frames, 12 transform and project only,
;;;   13 the 400 lines only, 14 clear and blit, 15 clear only,
;;;   16-23 1000 iterations of a BENCH- arithmetic loop,
;;;   24 100 lines of length 100 through :DRAW-LINE,
;;;   25-27 100 lines of length 10, 100, 400 through %DRAW-LINE.

(defvar *sink* 0 "Results land here so no benchmark is dead code.")

;;; The offscreen buffer: a window that is never exposed, keeps its bits,
;;; and lets output through while deexposed, so the microcode line
;;; primitive draws into its bit array.
(defvar *buffer* nil)
(defvar *buffer-array* nil)
(defvar *buffer-width* 0)
(defvar *buffer-height* 0)

;;; Frame data: 150 vertices, 150 segments over them, 400 screen lines.
(defconst *vertices* 150)
(defconst *segments* 150)
(defconst *lines* 400)
(defvar *vx*) (defvar *vy*) (defvar *tx*) (defvar *tz*)
(defvar *seg-v1*) (defvar *seg-v2*) (defvar *proj*)
(defvar *lx0*) (defvar *ly0*) (defvar *lx1*) (defvar *ly1*)

(defmacro with-count ((n) &body body)
  "Run BODY N times without interrupts; return the macroinstructions taken."
  `(without-interrupts
     (let ((start (time:microsecond-time)))
       (do ((i 0 (1+ i))) ((>= i ,n)) i ,@body)
       (- (time:microsecond-time) start))))

(defmacro defbench (name args &body body)
  "Define NAME and compile it at load time."
  `(progn (defun ,name ,args ,@body) (compile ',name)))

;;; A small LCG that stays inside 24-bit fixnums.
(defvar *seed* 1)
(defun next-random (limit)
  (setq *seed* (remainder (+ (* *seed* 75) 74) 65537))
  (remainder *seed* limit))

;;; Arithmetic

(defbench bench-empty (n) (with-count (n) nil))

(defbench bench-dda (n)
  (let ((x 0) (y 0) (dx 1234) (dy -567) (acc 0))
    (prog1 (with-count (n)
             (setq x (+ x dx) y (+ y dy))
             (setq acc (logxor acc (ash x -8) (ash y -8))))
           (setq *sink* acc))))

;;; Rotation with sin and cos scaled by 2^10: products stay below 2^23.
(defbench bench-xform-fix (n)
  (let ((x 1500) (y -1200) (c 724) (s 724) (rx 0) (ry 0))
    (prog1 (with-count (n)
             (setq rx (ash (- (* x c) (* y s)) -10)
                   ry (ash (+ (* x s) (* y c)) -10)))
           (setq *sink* (+ rx ry)))))

;;; The same scaled by 2^16: every product overflows into a bignum.
(defbench bench-xform-big (n)
  (let ((x 1500) (y -1200) (c 46341) (s 46341) (rx 0) (ry 0))
    (prog1 (with-count (n)
             (setq rx (ash (- (* x c) (* y s)) -16)
                   ry (ash (+ (* x s) (* y c)) -16)))
           (setq *sink* (+ rx ry)))))

;;; %MULTIPLY-FRACTIONS keeps the high half of the 48-bit product.
(defbench bench-xform-mulfrac (n)
  (let ((x 1500) (y -1200) (c 5931642) (s 5931642) (rx 0) (ry 0))
    (prog1 (with-count (n)
             (setq rx (- (sys:%multiply-fractions x c) (sys:%multiply-fractions y s))
                   ry (+ (sys:%multiply-fractions x s) (sys:%multiply-fractions y c))))
           (setq *sink* (+ rx ry)))))

(defbench bench-xform-small-flonum (n)
  (let ((x (small-float 1500)) (y (small-float -1200))
        (c (small-float 0.7071)) (s (small-float 0.7071)) (rx 0) (ry 0))
    (prog1 (with-count (n)
             (setq rx (- (* x c) (* y s))
                   ry (+ (* x s) (* y c))))
           (setq *sink* (+ rx ry)))))

(defbench bench-xform-flonum (n)
  (let ((x 1500.0) (y -1200.0) (c 0.7071) (s 0.7071) (rx 0) (ry 0))
    (prog1 (with-count (n)
             (setq rx (- (* x c) (* y s))
                   ry (+ (* x s) (* y c))))
           (setq *sink* (+ rx ry)))))

(defbench bench-divide (n)
  (let ((a 1000000) (b 37) (q 0))
    (prog1 (with-count (n) (setq q (truncate a b)))
           (setq *sink* q))))

;;; Frame pieces

;;; Turn vertex I into view space: player at (100, -300), angle 45 degrees.
(defbench transform-vertex (i)
  (let ((x (- (aref *vx* i) 100)) (y (- (aref *vy* i) -300)))
    (aset (ash (- (* x 724) (* y 724)) -10) *tx* i)
    (aset (ash (+ (* x 724) (* y 724)) -10) *tz* i)))

;;; Near-clip and project segment I to screen columns and wall heights,
;;; as a Doom renderer must: up to two clip divides, six projection divides.
(defbench project-segment (i w)
  (let* ((v1 (aref *seg-v1* i)) (v2 (aref *seg-v2* i))
         (x1 (aref *tx* v1)) (z1 (aref *tz* v1))
         (x2 (aref *tx* v2)) (z2 (aref *tz* v2)))
    (cond ((and (< z1 4) (< z2 4)) (aset nil *proj* i))
          (t (cond ((< z1 4)
                    (setq x1 (+ x1 (truncate (* (- x2 x1) (- 4 z1)) (- z2 z1))) z1 4))
                   ((< z2 4)
                    (setq x2 (+ x2 (truncate (* (- x1 x2) (- 4 z2)) (- z1 z2))) z2 4)))
             (let ((sx1 (+ 256 (truncate (* x1 256) z1)))
                   (sx2 (+ 256 (truncate (* x2 256) z2))))
               (aset (and (< (min sx1 sx2) w) (>= (max sx1 sx2) 0)
                          (+ sx1 sx2
                             (truncate 10240 z1) (truncate 10240 z2)
                             (truncate 30720 z1) (truncate 30720 z2)))
                     *proj* i))))))

(defbench transform-and-project ()
  (do ((i 0 (1+ i))) ((>= i *vertices*)) (transform-vertex i))
  (do ((i 0 (1+ i))) ((>= i *segments*)) (project-segment i *buffer-width*)))

(defbench draw-frame-lines ()
  (let ((buffer *buffer*) (alu tv:alu-ior))
    (tv:prepare-sheet (buffer)
      (do ((i 0 (1+ i))) ((>= i *lines*))
        (sys:%draw-line (aref *lx0* i) (aref *ly0* i) (aref *lx1* i) (aref *ly1* i)
                        alu t buffer)))))

(defbench clear-buffer ()
  (bitblt tv:alu-andca *buffer-width* *buffer-height*
          *buffer-array* 0 0 *buffer-array* 0 0))

(defbench blit-buffer ()
  (send terminal-io ':bitblt tv:alu-seta *buffer-width* *buffer-height*
        *buffer-array* 0 0 0 0))

(defbench frame ()
  (clear-buffer)
  (transform-and-project)
  (draw-frame-lines)
  (blit-buffer))

;;; Single lines of a given length straight to the Listener's window.
(defbench bench-send-line (n len)
  (with-count (n)
    (send terminal-io ':draw-line 20 20 (+ 20 len) (+ 20 (ash len -1)) tv:alu-xor)))

(defbench bench-raw-line (n len)
  (let ((sheet terminal-io) (alu tv:alu-xor))
    (tv:prepare-sheet (sheet)
      (let ((x0 (+ 20 (tv:sheet-inside-left sheet))) (y0 (+ 20 (tv:sheet-inside-top sheet))))
        (with-count (n)
          (sys:%draw-line x0 y0 (+ x0 len) (+ y0 (ash len -1)) alu t sheet))))))

(defbench bench-calls (n fn)
  (with-count (n) (funcall fn)))

;;; Setup

(defun fill-array (n fn)
  (let ((a (make-array n)))
    (dotimes (i n) (aset (funcall fn i) a i))
    a))

(defun speed-setup (&optional (width 512) (height 320))
  (setq *seed* 1)
  (setq *vx* (fill-array *vertices* #'(lambda (i) i (- (next-random 3000) 1500)))
        *vy* (fill-array *vertices* #'(lambda (i) i (- (next-random 2200) 200)))
        *tx* (make-array *vertices*) *tz* (make-array *vertices*)
        *seg-v1* (fill-array *segments* #'(lambda (i) i))
        *seg-v2* (fill-array *segments* #'(lambda (i) (remainder (1+ i) *vertices*)))
        *proj* (make-array *segments*))
  (setq *buffer-width* width *buffer-height* height)
  ;; Lines 10 to 150 pixels long, kept inside the buffer.
  (setq *lx0* (fill-array *lines* #'(lambda (i) i (next-random (- width 160))))
        *ly0* (fill-array *lines* #'(lambda (i) i (next-random (- height 80))))
        *lx1* (fill-array *lines* #'(lambda (i) (+ (aref *lx0* i) 10 (next-random 140))))
        *ly1* (fill-array *lines* #'(lambda (i) (+ (aref *ly0* i) (next-random 70)))))
  (setq *buffer* (tv:make-window 'tv:window ':superior tv:main-screen
                                 ':left 0 ':top 0 ':width width ':height height
                                 ':borders nil ':label nil ':blinker-p nil
                                 ':save-bits t ':deexposed-typeout-action ':permit))
  (setq *buffer-array* (tv:sheet-bit-array *buffer*))
  (send terminal-io ':clear-screen)
  *buffer*)

;;; The workloads SPEED-RUN repeats. Each is a compiled function of no
;;; arguments, so every mode pays the same dispatch and mode 10's baseline
;;; cancels it.
(defbench work-none () nil)
(defbench work-clear-and-blit () (clear-buffer) (blit-buffer))
(defbench work-empty () (bench-empty 1000))
(defbench work-dda () (bench-dda 1000))
(defbench work-xform-fix () (bench-xform-fix 1000))
(defbench work-xform-big () (bench-xform-big 1000))
(defbench work-xform-mulfrac () (bench-xform-mulfrac 1000))
(defbench work-xform-small-flonum () (bench-xform-small-flonum 1000))
(defbench work-xform-flonum () (bench-xform-flonum 1000))
(defbench work-divide () (bench-divide 1000))
(defbench work-send-line-100 () (bench-send-line 100 100))
(defbench work-raw-line-10 () (bench-raw-line 100 10))
(defbench work-raw-line-100 () (bench-raw-line 100 100))
(defbench work-raw-line-400 () (bench-raw-line 100 400))

(defconst *workloads*
  '((10 work-none) (11 frame) (12 transform-and-project)
    (13 draw-frame-lines) (14 work-clear-and-blit) (15 clear-buffer)
    (16 work-empty) (17 work-dda) (18 work-xform-fix) (19 work-xform-big)
    (20 work-xform-mulfrac) (21 work-xform-small-flonum) (22 work-xform-flonum)
    (23 work-divide) (24 work-send-line-100) (25 work-raw-line-10)
    (26 work-raw-line-100) (27 work-raw-line-400))
  "Mode number and the workload SPEED-RUN repeats for it.")

;;; The workload is looked up once, before the loop.
(defbench speed-run (mode k)
  (let ((work (cadr (assq mode *workloads*))))
    (dotimes (i k) (funcall work))))

;;; Report

(defun report-line (stream name n total)
  (format stream "~A ~D ~D~%" name n total))

(defun speed-report ()
  (with-open-file (s "OZ: //download//speed.text" ':direction ':output)
    (format s "# name iterations macroinstructions~%")
    (report-line s "empty-loop" 2000 (bench-empty 2000))
    (report-line s "dda-step" 2000 (bench-dda 2000))
    (report-line s "xform-fixnum-2^10" 2000 (bench-xform-fix 2000))
    (report-line s "xform-bignum-2^16" 200 (bench-xform-big 200))
    (report-line s "xform-multiply-fractions" 2000 (bench-xform-mulfrac 2000))
    (report-line s "xform-small-flonum" 1000 (bench-xform-small-flonum 1000))
    (report-line s "xform-flonum" 200 (bench-xform-flonum 200))
    (report-line s "divide-truncate" 2000 (bench-divide 2000))
    (dolist (len '(10 100 400))
      (report-line s (format nil "send-draw-line-~D" len) 100 (bench-send-line 100 len))
      (report-line s (format nil "raw-draw-line-~D" len) 100 (bench-raw-line 100 len)))
    (report-line s "frame-transform-and-project" 10
                 (bench-calls 10 #'transform-and-project))
    (report-line s "frame-400-lines" 10 (bench-calls 10 #'draw-frame-lines))
    (report-line s "frame-clear" 10 (bench-calls 10 #'clear-buffer))
    (report-line s "frame-blit" 10 (bench-calls 10 #'blit-buffer))
    (report-line s "frame-whole" 10 (bench-calls 10 #'frame))
    (format s "# facts~%")
    (format s "most-positive-fixnum ~D~%" most-positive-fixnum)
    (format s "(* 4096 4096) ~D fixnump ~A~%" (* 4096 4096) (typep (* 4096 4096) 'fixnum))
    (format s "(* 1500 46341) ~D fixnump ~A~%" (* 1500 46341) (typep (* 1500 46341) 'fixnum))
    (format s "(%24-bit-times 4096 4096) ~D~%" (sys:%24-bit-times 4096 4096))
    (format s "(%multiply-fractions 1500 5931642) ~D~%" (sys:%multiply-fractions 1500 5931642))
    (format s "(small-float 1500) ~S times 0.7071 ~S~%"
            (small-float 1500) (* (small-float 1500) (small-float 0.7071)))
    (format s "buffer ~S array ~S dims ~S~%" *buffer* *buffer-array*
            (array-dimensions *buffer-array*))
    (format s "listener inside ~S~%" (multiple-value-list (send terminal-io ':inside-size)))))

