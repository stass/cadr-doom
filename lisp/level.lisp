;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; The game, after lisp/menu.lisp: (doom-main) shows the title and the
;;; menu, plays Episode 1 from E1M1 at the chosen skill, and between maps
;;; shows the intermission (wi_stuff.c): the map finished, its kills,
;;; items and secrets as percentages and its time beside Doom's par,
;;; counting up, then the map entered.
;;;
;;; Each map is its own pair of files on OZ: /upload/, e1mN.map
;;; (tools/wad2map) and e1mN.spr (tools/wad2sprites), loaded when play
;;; reaches it; a map whose files are missing ends the game with a
;;; screen saying so. After E1M8 the episode is over.

(defconst *par-times* '(30 75 120 90 165 180 180 30 165) "Episode 1's par times in seconds (pars[1]).")

(defun map-file (map type)
  "The file of E1M<MAP> of TYPE (map or spr) on OZ: //upload//."
  (format nil "OZ: //upload//e1m~D.~A" map type))

(defun level-load (map)
  "Load E1M<MAP>'s map and sprites and set up play from its start; NIL
when either file is missing."
  (when (and (probef (map-file map "map")) (probef (map-file map "spr")))
    (doom-load (map-file map "map") nil)
    (sprites-load (map-file map "spr"))
    (play-setup nil nil nil)
    ;; Keys typed while loading do not act on the first frame.
    (send *play-window* ':clear-input)
    t))

(defun play-level ()
  "Play the loaded map until its exit or the player leaves it: return
EXIT, or the menu's TITLE, NEW or QUIT, or QUIT for Q."
  (do ((result nil)) (result result)
    (play-loop)
    (cond (*exit-kind* (setq result 'exit))
          (*menu-tapped*
           (let ((choice (run-menu t)))
             (if (eq choice 'resume) (front-clear) (setq result choice))))
          (t (setq result 'quit)))))

(defun next-map (map secret)
  "G_DoCompleted's next map of Episode 1 after MAP: E1M9 by a secret exit,
E1M4 after E1M9, else the one after; NIL after E1M8."
  (cond ((= map 8) nil) (secret 9) ((= map 9) 4) (t (1+ map))))

(defun run-game (&optional (map 1) x y degrees)
  "Play Episode 1 at *SKILL* from E1M<MAP>, at (X,Y) facing DEGREES when
given; return TITLE, NEW or QUIT."
  (do ((result nil)) (result result)
    (cond ((not (level-load map))
           (end-screen (list (format nil "E1M~D IS NOT ON OZ: //UPLOAD//," map) "SO THE GAME ENDS HERE." ""
                             "PRESS A KEY."))
           (setq result 'title))
          (t
           (when x
             (setq *start-x* x *start-y* y x nil)
             (if degrees (setq *start-angle* (truncate (* degrees 4096) 360)))
             (play-restart))
           (let ((how (play-level)))
             (cond ((not (eq how 'exit)) (setq result how))
                   (t (let ((next (next-map map (eq *exit-kind* 'secret))))
                        (cond ((null next)
                               (end-screen '("YOU HAVE FINISHED EPISODE 1." "" "PRESS A KEY."))
                               (setq result 'title))
                              (t (intermission map next) (setq map next)))))))))))

(defun end-screen (lines)
  "LINES on a black screen until a key is typed."
  (front-clear)
  (front-centred lines)
  (front-key))

(defun front-loop ()
  "The title, the menu and the game, until Quit Game or Q."
  (do ((action 'title)) ((eq action 'quit))
    (setq action (selectq action
                   (title (title-screen) (run-menu nil))
                   (new (run-game))
                   (otherwise 'title)))))

(defun with-play-screen (function &rest args)
  "Apply FUNCTION to ARGS on the play window over the whole screen with
the who-line blacked out; however it ends, give the screen back to the
Listener."
  (doom-setup)
  (send *play-window* ':clear-input)
  (let ((inhibited tv:inhibit-who-line))
    (unwind-protect
        (unwind-protect
            (progn (who-line-hide) (apply function args))
          (play-screen-off))
      (who-line-restore inhibited))))

(defun doom-main ()
  "Start the game at the title screen."
  (with-play-screen (function front-loop)))

(defun doom-game (&optional (map 1) x y degrees)
  "For scripted runs: play from E1M<MAP> at *SKILL* without the title, at
(X,Y) facing DEGREES when given, through the intermissions, until the
menu or Q leaves the game."
  (with-play-screen (function run-game) map x y degrees))

;;; The intermission (wi_stuff.c, single player)

(defconst *wi-stats-x* 50) (defconst *wi-stats-y* 50) (defconst *wi-time-x* 16) (defconst *wi-time-y* 168)

(defun wi-number (n x y &optional (digits 0))
  "WI_drawNum: N right-aligned to end at Doom's X, at least DIGITS digits;
return where it starts."
  (let ((w (picture-width (pic winum0))))
    (do ((n n (truncate n 10)) (k 0 (1+ k)))
        ((and (>= k digits) (plusp k) (zerop n)) x)
      (setq x (- x w))
      (front-picture (+ (pic winum0) (remainder n 10)) x y))))

(defun wi-percent (p x y)
  "WI_drawPercent: P and a percent sign ending at Doom's X; nothing for a
count not started (-1)."
  (unless (minusp p)
    (front-picture (pic wipcnt) x y)
    (wi-number p x y)))

(defun wi-time (seconds x y)
  "WI_drawTime: SECONDS as minutes:seconds ending at Doom's X; nothing
for a count not started (-1)."
  (let ((colon (picture-width (pic wicolon))))
    ;; Seconds, then minutes, then hours, right to left, each after a
    ;; colon but the first's only when more follows.
    (do ((div 1 (* div 60)) (more (not (minusp seconds)))) ((not more))
      (setq x (- (wi-number (remainder (truncate seconds div) 60) x y 2) colon))
      (setq more (plusp (truncate seconds (* div 60))))
      (if (or more (= div 1)) (front-picture (pic wicolon) x y)))))

(defun wi-centred (p y)
  "Picture P centred across at Doom's Y."
  (front-picture p (truncate (- 320 (picture-width p)) 2) y))

(defun wi-title (which level)
  "The level's name, with WIF under it, or with WIENTER above it."
  (let* ((name (+ (pic wilv00) (1- level)))
         (below (+ 2 (truncate (* 5 (truncate (* (aref *fr-height* name) 25) 72)) 4))))
    (cond ((eq which 'finished) (wi-centred name 2) (wi-centred (pic wif) below))
          (t (wi-centred (pic wienter) 2) (wi-centred name below)))))

(defun wi-draw-stats (map kills items secrets time par)
  "WI_drawStats with the counts so far."
  (front-clear)
  (wi-title 'finished map)
  (let ((lh (truncate (* 3 (truncate (* (aref *fr-height* (pic winum0)) 25) 72)) 2)))
    (front-picture (pic wiostk) *wi-stats-x* *wi-stats-y*)
    (wi-percent kills (- 320 *wi-stats-x*) *wi-stats-y*)
    (front-picture (pic wiosti) *wi-stats-x* (+ *wi-stats-y* lh))
    (wi-percent items (- 320 *wi-stats-x*) (+ *wi-stats-y* lh))
    (front-picture (pic wiscrt2) *wi-stats-x* (+ *wi-stats-y* lh lh))
    (wi-percent secrets (- 320 *wi-stats-x*) (+ *wi-stats-y* lh lh)))
  (front-picture (pic witime) *wi-time-x* *wi-time-y*)
  (wi-time time (- 160 *wi-time-x*) *wi-time-y*)
  (front-picture (pic wipar) (+ 160 *wi-time-x*) *wi-time-y*)
  (wi-time par (- 320 *wi-time-x*) *wi-time-y*))

(defun count-up (counts targets i step)
  "Count entry I of COUNTS up by STEP, to at most TARGETS' entry I."
  (aset (min (+ (aref counts i) step) (aref targets i)) counts i))

(defun percent (n total) (if (plusp total) (truncate (* n 100) total) 0))

(defun intermission (map next)
  "WI_Start to G_WorldDone after E1M<MAP>: the counts go up, 2 percent
(and 3 seconds) a tic, one after another; a key shows them all at once,
and once they are all shown a key goes on to the next map, E1M<NEXT>,
shown entering for up to 4 seconds (SHOWNEXTLOCDELAY)."
  (let ((targets (fillarray (make-array 5)
                             (list (percent *kills* *monster-total*) (percent *items* *item-total*)
                                   (percent *secrets* *secret-total*)
                                   (truncate (- *tics* *level-start*) 35) (nth (1- map) *par-times*))))
        (counts (fillarray (make-array 5) (quote (-1))))
        (stage 0))
    (send *play-window* ':clear-input)
    ;; WI_updateStats: stages 0 to 2 count the percentages, 3 the time
    ;; and the par together, 4 waits for a key.
    (do ((last (time:microsecond-time)) (shown nil)) ((> stage 4))
      (let ((c (send *play-window* ':tyi-no-hang)) (now (time:microsecond-time)))
        (cond (c (cond ((< stage 4) (copy-array-contents targets counts) (setq stage 4 shown nil))
                       (t (setq stage 5))))
              ((and (< stage 4) (or (minusp (- now last)) (>= (- now last) *tic-microseconds*)))
               (setq last now shown nil)
               (count-up counts targets stage (if (= stage 3) 3 2))
               (if (= stage 3) (count-up counts targets 4 3))
               (if (and (= (aref counts stage) (aref targets stage))
                        (or (< stage 3) (= (aref counts 4) (aref targets 4))))
                   (setq stage (1+ stage)))))
        (unless (or shown (> stage 4))
          (apply (function wi-draw-stats) map (listarray counts))
          (setq shown t)))))
  ;; WI_drawShowNextLoc: entering the next map.
  (front-clear)
  (wi-title 'entering next)
  (do ((start (time:microsecond-time)) (done nil)) (done)
    (let ((elapsed (- (time:microsecond-time) start)))
      (setq done (or (send *play-window* ':tyi-no-hang) (minusp elapsed) (> elapsed (* 140 *tic-microseconds*)))))))

(defun doom-game-report ()
  "Write where the last game stopped to OZ: //download//game.text: the
map, the skill, the counts and the last message."
  (with-open-file (s "OZ: //download//game.text" ':direction ':output)
    (format s "map ~A skill ~D kills ~D of ~D items ~D of ~D secrets ~D of ~D~%"
            *map-name* *skill* *kills* *monster-total* *items* *item-total* *secrets* *secret-total*)
    (format s "message ~A~%" (if *message* (car *message*) "none"))))
