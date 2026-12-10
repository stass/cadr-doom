;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; The front end, after lisp/play.lisp: the title screen, Doom's menus
;;; (m_menu.c) and its small font, drawn from the pictures
;;; tools/wad2front made from Freedoom's (FRONT-LOAD).
;;;
;;; Doom draws these on its 320x200 screen. The view is that screen
;;; scaled to 768x576 (12/5 across, 72/25 down), and the pictures come
;;; scaled the same way, so a picture Doom puts at (X,Y) is drawn at
;;; (DOOM-X X), (DOOM-Y Y) less its scaled offsets. A picture's bits are
;;; white: drawing one clears the screen's bits under them (ALU-ANDCA) on
;;; black. Every picture but the title has a halo, a mask of the pixels
;;; within *FR-HALO* of its letters, drawn black (ALU-IOR) first: the
;;; letters read on the title's dither and on the view, and the rest of
;;; the picture's box shows what is under it.
;;;
;;; The menus run between frames of play, never inside one: play stops
;;; (PLAY-LOOP returns) when the menu key is typed, and goes on afresh
;;; after. Their keys come from the input buffer: W or I up, S or K down,
;;; Return, Space or E to choose, Tab, Rubout or Alt Mode to go back, Y
;;; and N to answer a question. The page has no arrow keys and keeps
;;; Escape for itself; Tab is the PC key the page passes through.

;; At compile time too: PIC looks names up in it as it expands.
(eval-when (compile load eval)
  (defconst *front-names*
    '(titlepic m_doom m_ngame m_option m_rdthis m_quitg m_newg m_skill
      m_jkill m_rough m_hurt m_ultra m_nmare m_skull1 m_skull2
      m_optttl m_endgam m_messg m_msgon m_msgoff
      wif wienter wiostk wiosti wiscrt2 witime wipar wipcnt wicolon
      winum0 winum1 winum2 winum3 winum4 winum5 winum6 winum7 winum8 winum9
      wilv00 wilv01 wilv02 wilv03 wilv04 wilv05 wilv06 wilv07 wilv08)
    "The front file's pictures in its order (tools/front.rb NAMES); the
font's characters 33 to 95 follow them."))
(defconst *font-first* (length *front-names*) "The picture of character 33, !.")
(defconst *front-count* (+ *font-first* 63))

(defmacro pic (name)
  "The index of the front picture NAME, found when compiling."
  (or (find-position-in-list name *front-names*) (ferror nil "No front picture ~S" name)))

(defvar *fr-width*) (defvar *fr-height*) (defvar *fr-left*) (defvar *fr-top*)
(defvar *fr-halo*) (defvar *fr-start*) (defvar *fr-bits*)
(defconst *front-tables* '(*fr-width* *fr-height* *fr-left* *fr-top* *fr-halo* *fr-start* *fr-bits*))
;;; *FRONT-IMAGE* (declared in lisp/sprites.lisp): per picture, its bit array.
(defvar *front-mask* nil "Per picture, its halo's bit array, or NIL for none.")
(defconst *max-halo* 4 "The widest halo a front file may give.")

(defun check-front-tables (tables)
  "Check the front file's TABLES: a picture each of *FRONT-COUNT*, none
larger than the view, no halo wider than *MAX-HALO*, each one's bits
(its letters', then its halo's) following the last's to the end. Signal
an error otherwise."
  (let ((widths (nth 0 tables)) (heights (nth 1 tables)) (halos (nth 4 tables))
        (starts (nth 5 tables)) (bits (nth 6 tables)))
    (unless (and (= (array-length widths) *front-count*) (= (array-length heights) *front-count*)
                 (= (array-length (nth 2 tables)) *front-count*) (= (array-length (nth 3 tables)) *front-count*)
                 (= (array-length halos) *front-count*) (= (array-length starts) *front-count*))
      (ferror nil "Front file: not ~D pictures" *front-count*))
    (do ((i 0 (1+ i)) (next 0)) ((>= i *front-count*)
                                 (unless (= next (array-length bits))
                                   (ferror nil "Front file: picture bits do not add up")))
      (let ((w (aref widths i)) (h (aref heights i)) (halo (aref halos i)))
        (unless (and (> w 0) (<= w *screen-width*) (> h 0) (<= h (* *view-height* *pixel*))
                     (>= halo 0) (<= halo *max-halo*) (= (aref starts i) next))
          (ferror nil "Front file: picture ~D out of range" i))
        (setq next (+ next (* h (truncate (+ w 15) 16))
                      (if (zerop halo) 0 (* (+ h halo halo) (truncate (+ w halo halo 15) 16)))))))))

(defvar *front-rows-first* nil "ROWS-FIRST-P, when the pictures were loaded.")
(defvar *front-notice* nil "The front file's opening comment lines: Freedoom's notice.")

(defun front-load (file)
  "Load the front FILE written by tools/wad2front: read every table, check
them and the file's sum, and only then replace the pictures loaded before."
  (setq *load-sum* 0)
  (let ((tables nil) (notice nil))
    (with-open-file (s file)
      (let ((line (send s ':line-in)))
        (do () ((not (and (plusp (string-length line)) (= (aref line 0) 59)))) ; ;
          (push line notice)
          (setq line (send s ':line-in)))
        (if (not (string-equal line "DOOM-FRONT"))
            (ferror nil "Front file: expected DOOM-FRONT, found ~S" line))
        (setq tables (mapcar (function (lambda (var) (read-table s var))) *front-tables*))
        (let ((sum *load-sum*))
          (if (not (= (logand sum 131071) (aref (read-table s (quote *checksum*)) 0)))
              (ferror nil "Front file: numbers sum to ~D, not the file's checksum" sum)))))
    (check-front-tables tables)
    (setq *front-image* nil *front-mask* nil *front-notice* (format nil "~{~A~%~}" (reverse notice)))
    (mapc (function set) *front-tables* tables))
  (let ((images (make-array *front-count*)) (masks (make-array *front-count*)) (rows-first (rows-first-p)))
    (dotimes (i *front-count*)
      (let ((w (aref *fr-width* i)) (h (aref *fr-height* i)) (halo (aref *fr-halo* i)) (start (aref *fr-start* i)))
        (aset (expand-image *fr-bits* start w h rows-first 1) images i)
        (unless (zerop halo)
          (aset (expand-image *fr-bits* (+ start (* h (truncate (+ w 15) 16))) (+ w halo halo) (+ h halo halo)
                              rows-first 1)
                masks i))))
    (setq *front-mask* masks *front-image* images *front-rows-first* rows-first)))

;;; Saved pictures. Reading front.pic and building its bit arrays is most
;;; of the game's load; tools/compile-qfasl does it once, headless, and
;;; saves the result (FRONT-SAVE) to front.qfasl, which FRONT-RESTORE loads.

(defconst *front-state*
  '(*front-notice* *fr-width* *fr-height* *fr-left* *fr-top* *fr-halo*
    *front-image* *front-mask* *front-rows-first*)
  "What FRONT-LOAD leaves that the game reads, which FRONT-SAVE writes.
The notice comes first, so that it opens the file it is saved to.")

(defun front-save (file)
  "Write the QFASL file FILE, which sets the variables of *FRONT-STATE* to
their values now, as FRONT-LOAD left them."
  (compiler:dump-forms-to-file
    file (mapcar (function (lambda (var) `(setq ,var ',(symeval var)))) *front-state*)))

(defun front-restore (saved file)
  "Load the front pictures from SAVED, a file FRONT-SAVE wrote, or, when
there is none or its bit arrays' subscripts are the other way round from
this machine's (ROWS-FIRST-P), from the front FILE (FRONT-LOAD)."
  (unless (and (load saved ':if-does-not-exist nil) (eq *front-rows-first* (rows-first-p)))
    (front-load file)))

;;; Drawing

(defmacro doom-x (x) `(+ *view-left* (truncate (* ,x 12) 5)))
(defmacro doom-y (y) `(+ *view-top* (truncate (* ,y 72) 25)))

(defcompiled to-width (to)
  "The width of TO, the play window or a bit array."
  (if (arrayp to) (array-dimension-n (if *front-rows-first* 2 1) to) (tv:sheet-inside-width to)))

(defcompiled to-height (to)
  "The height of TO, the play window or a bit array."
  (if (arrayp to) (array-dimension-n (if *front-rows-first* 1 2) to) (tv:sheet-inside-height to)))

(defcompiled blit-clipped (alu image width height x y to cx0 cy0 cx1 cy1)
  "BITBLT with ALU the WIDTH x HEIGHT bit array IMAGE with its corner at
X, Y of TO (as FRONT-BLIT), clipped to the box from CX0, CY0 to CX1, CY1,
which lies within TO."
  (let ((x0 (max x cx0)) (y0 (max y cy0)) (x1 (min (+ x width) cx1)) (y1 (min (+ y height) cy1)))
    (when (and (< x0 x1) (< y0 y1))
      (if (arrayp to)
          (bitblt alu (- x1 x0) (- y1 y0) image (- x0 x) (- y0 y) to x0 y0)
          (send to ':bitblt alu (- x1 x0) (- y1 y0) image (- x0 x) (- y0 y) x0 y0)))))

(defcompiled front-blit (p x y to)
  "Draw picture P with its corner at X, Y of TO, the play window or a bit
array such as the view buffer's: its halo black, then its letters white.
The rest of its box is left as it was. Clipped to TO."
  (let ((w (aref *fr-width* p)) (h (aref *fr-height* p)) (halo (aref *fr-halo* p))
        (tw (to-width to)) (th (to-height to)))
    (unless (zerop halo)
      (blit-clipped tv:alu-ior (aref *front-mask* p) (+ w halo halo) (+ h halo halo) (- x halo) (- y halo)
                    to 0 0 tw th))
    (blit-clipped tv:alu-andca (aref *front-image* p) w h x y to 0 0 tw th)))

(defun front-picture (p x y)
  "V_DrawPatch: picture P at Doom's (X,Y) on the play window."
  (front-blit p (- (doom-x x) (aref *fr-left* p)) (- (doom-y y) (aref *fr-top* p)) *play-window*))

(defun picture-width (p) "P's width in Doom's pixels." (truncate (* (aref *fr-width* p) 5) 12))

(defcompiled char-picture (c)
  "The font's picture for character C (lower case as upper), or NIL."
  (let ((u (char-upcase c)))
    (and (>= u 33) (<= u 95) (+ *font-first* (- u 33)))))

(defconst *space-width* 10 "A space: Doom's 4 pixels, scaled.")

(defcompiled text-width (string)
  "M_StringWidth in screen pixels."
  (do ((i 0 (1+ i)) (w 0)) ((>= i (string-length string)) w)
    (let ((p (char-picture (aref string i))))
      (setq w (+ w (if p (aref *fr-width* p) *space-width*))))))

(defconst *line-height* 26 "A line of the font: Doom's 9 pixels, scaled.")

(defcompiled front-text (string x y to)
  "M_WriteText: STRING in the font with its first corner at X, Y of TO
(see FRONT-BLIT)."
  (dotimes (i (string-length string))
    (let ((p (char-picture (aref string i))))
      (cond (p (front-blit p x y to) (setq x (+ x (aref *fr-width* p))))
            (t (setq x (+ x *space-width*)))))))

(defcompiled front-message (lines)
  "Write the message LINES into the view buffer at its top left (HU_MSGX,
HU_MSGY), inset 2 screen pixels."
  (do ((lines lines (cdr lines)) (y 2 (+ y *line-height*))) ((null lines))
    (front-text (car lines) 2 y *buffer-array*)))

(defun front-clear ()
  "Black the whole play window: the next frame of play draws the status
bar again."
  (let ((w *play-window*))
    (tv:prepare-sheet (w)
      (sys:%draw-rectangle (tv:sheet-inside-width w) (tv:sheet-inside-height w) 0 0 tv:alu-ior w)))
  (setq *status-drawn* nil))

(defun front-centred (lines &optional block)
  "Draw LINES centred on the view, as M_Drawer draws a question; with
BLOCK true, left-aligned as a block centred by its widest line, so
columns line up."
  (let ((widest (apply (function max) (mapcar (function text-width) lines))))
    (do ((lines lines (cdr lines))
         (y (- (+ *view-top* (truncate (* *view-height* *pixel*) 2)) (truncate (* (length lines) *line-height*) 2))
            (+ y *line-height*)))
        ((null lines))
      (front-text (car lines)
                  (+ *view-left* (truncate (- *screen-width* (if block widest (text-width (car lines)))) 2))
                  y *play-window*))))

;;; Keys

(defconst *key-return* 141) (defconst *key-rubout* 135) (defconst *key-tab* 137)
(defconst *key-altmode* 27)

(defun key-up-p (c) (memq c '(#/w #/W #/i #/I)))
(defun key-down-p (c) (memq c '(#/s #/S #/k #/K)))
(defun key-choose-p (c) (memq c (list *key-return* 32 #/e #/E)))
(defun key-back-p (c) (memq c (list *key-tab* *key-rubout* *key-altmode*)))

(defun front-key (&optional blink)
  "Wait for a character typed on the play window and return it. While
waiting, call BLINK, when given, with T and NIL in turn every 8 tics
(the skull's blink)."
  (do ((c nil) (last (time:microsecond-time)) (on nil)) (c c)
    (setq c (send *play-window* ':tyi-no-hang))
    (when (and (null c) blink)
      (let ((elapsed (- (time:microsecond-time) last)))
        (when (or (minusp elapsed) (>= elapsed (* 8 *tic-microseconds*)))
          (setq last (time:microsecond-time) on (not on))
          (funcall blink on))))))

(defun front-ask (lines)
  "Show the question LINES over the view and return T for Y, NIL for any
other key."
  (front-background)
  (front-centred lines)
  (memq (front-key) '(#/y #/Y)))

;;; The title and the menus

(defvar *menu-in-game* nil "True while the menu is over a paused game.")

(defmacro front-view-right () `(+ *view-left* *screen-width*))
(defmacro front-view-bottom () `(+ *view-top* (* *view-height* *pixel*)))

(defun front-background (&optional (x0 *view-left*) (y0 *view-top*) (x1 (front-view-right)) (y1 (front-view-bottom)))
  "Draw what the menu stands on, the paused game's last view or the
title, in the box from X0, Y0 to X1, Y1 of the play window: the whole
view by default. The box lies within the view."
  (cond (*menu-in-game*
         (blit-clipped tv:alu-seta *buffer-array* *screen-width* (* *view-height* *pixel*)
                       *view-left* *view-top* *play-window* x0 y0 x1 y1))
        (t (tv:prepare-sheet (*play-window*)
             (sys:%draw-rectangle (- x1 x0) (- y1 y0) x0 y0 tv:alu-ior *play-window*))
           (let ((p (pic titlepic)))
             (blit-clipped tv:alu-andca (aref *front-image* p) (aref *fr-width* p) (aref *fr-height* p)
                           (- (doom-x 0) (aref *fr-left* p)) (- (doom-y 0) (aref *fr-top* p))
                           *play-window* x0 y0 x1 y1)))))

(defun front-uncover (p x y)
  "Draw the background again under picture P and its halo as FRONT-PICTURE
places it at Doom's (X,Y): what the blinking skull covered."
  (let* ((halo (aref *fr-halo* p))
         (left (- (doom-x x) (aref *fr-left* p) halo)) (top (- (doom-y y) (aref *fr-top* p) halo))
         (x0 (max left *view-left*)) (y0 (max top *view-top*))
         (x1 (min (+ left (aref *fr-width* p) halo halo) (front-view-right)))
         (y1 (min (+ top (aref *fr-height* p) halo halo) (front-view-bottom))))
    (when (and (< x0 x1) (< y0 y1))
      (front-background x0 y0 x1 y1))))

(defun title-screen ()
  "D_PageDrawer with the title: show it until a key is typed."
  (front-clear)
  (setq *menu-in-game* nil)
  (front-background)
  (front-key))

;;; A menu: its title pictures with their places, its items' pictures,
;;; and where the first item goes; items are 16 of Doom's pixels apart
;;; (LINEHEIGHT), the skull 32 to the left and 5 up (SKULLXOFF).
(defconst *menus*
  '((main ((m_doom 94 2)) (m_ngame m_option m_rdthis m_quitg) 97 64)
    (skill ((m_newg 96 14) (m_skill 54 38)) (m_jkill m_rough m_hurt m_ultra m_nmare) 48 63)
    (options ((m_optttl 108 15)) (m_endgam m_messg) 60 37)))

(defun menu-titles (m) (first m))
(defun menu-items (m) (second m))
(defun menu-x (m) (third m))
(defun menu-y (m) (fourth m))

(defun draw-menu (menu item)
  "The menu MENU over its background, with the skull at ITEM."
  (front-background)
  (let ((m (cdr (assq menu *menus*))))
    (dolist (title (menu-titles m))
      (front-picture (find-position-in-list (first title) *front-names*) (second title) (third title)))
    (do ((items (menu-items m) (cdr items)) (y (menu-y m) (+ y 16))) ((null items))
      (front-picture (find-position-in-list (car items) *front-names*) (menu-x m) y))
    (when (eq menu 'options)
      (front-picture (if *messages-on* (pic m_msgon) (pic m_msgoff)) (+ (menu-x m) 120) (+ (menu-y m) 16)))
    (draw-skull menu item nil)))

(defun draw-skull (menu item lit)
  "The skull by ITEM of MENU: M_SKULL2 when LIT, else M_SKULL1, on the
background uncovered from under either. Nothing else of the menu lies
under the skulls' boxes (their halos included) at *MENUS*' places."
  (let* ((m (cdr (assq menu *menus*))) (x (- (menu-x m) 32)) (y (+ (menu-y m) -5 (* 16 item))))
    (front-uncover (pic m_skull1) x y)
    (front-uncover (pic m_skull2) x y)
    (front-picture (if lit (pic m_skull2) (pic m_skull1)) x y)))

(defconst *help-lines*
  '("KEYS" ""
    "W  S        FORWARD, BACK"
    "A  D        TURN LEFT, RIGHT"
    ",  .        STEP LEFT, RIGHT"
    "E OR SPACE  OPEN A DOOR, PRESS A SWITCH"
    "F           FIRE"
    "TAB         THE MENU"
    "Q           QUIT TO THE LISTENER" ""
    "IN THE MENU: W S MOVE, RETURN CHOOSES,"
    "TAB OR BACKSPACE GOES BACK." ""
    "PRESS A KEY."))

(defun help-screen ()
  "Read This!: the keys, until a key is typed."
  (tv:prepare-sheet (*play-window*)
    (sys:%draw-rectangle *screen-width* (* *view-height* *pixel*) *view-left* *view-top* tv:alu-ior *play-window*))
  (front-centred *help-lines* t)
  (front-key))

(defvar *skull-menu* 'main) (defvar *skull-item* 0)

(defun blink-skull (lit)
  "FRONT-KEY's BLINK for the menu: the skull of *SKULL-MENU* by *SKULL-ITEM*."
  (draw-skull *skull-menu* *skull-item* lit))

(defconst *menu-default* '((main . 0) (skill . 2) (options . 1)) "itemOn when a menu opens.")

(defun run-menu (in-game)
  "The menu, over the paused game when IN-GAME, else over the title.
Return RESUME (close it in a game), TITLE (close it outside one, or End
Game), NEW (a skill was chosen: *SKILL* holds it) or QUIT (Quit Game)."
  (setq *menu-in-game* in-game)
  (do ((menu 'main) (item 0) (result nil) (redraw t))
      (result result)
    (when redraw (draw-menu menu item) (setq redraw nil))
    (setq *skull-menu* menu *skull-item* item)
    (let ((c (front-key 'blink-skull))
          (count (length (menu-items (cdr (assq menu *menus*))))))
      (setq redraw t)
      (cond ((key-up-p c) (setq item (if (zerop item) (1- count) (1- item))))
            ((key-down-p c) (setq item (if (= item (1- count)) 0 (1+ item))))
            ((key-back-p c)
             (if (eq menu 'main)
                 (setq result (if in-game 'resume 'title))
                 (setq item (if (eq menu 'skill) 0 1) menu 'main)))
            ((key-choose-p c)
             (selectq menu
               (main (selectq item
                       (0 (setq menu 'skill item (cdr (assq 'skill *menu-default*))))
                       (1 (setq menu 'options item (cdr (assq 'options *menu-default*))))
                       (2 (help-screen))
                       (3 (if (front-ask '("ARE YOU SURE YOU WANT TO" "QUIT THIS GREAT GAME?" ""
                                           "(PRESS Y TO QUIT TO THE LISTENER.)"))
                              (setq result 'quit)))))
               (skill (when (or (< item 4)
                                (front-ask '("ARE YOU SURE? THIS SKILL LEVEL" "ISN'T EVEN REMOTELY FAIR." ""
                                             "PRESS Y OR N.")))
                        (setq *skill* item result 'new)))
               (options (selectq item
                          (0 (if (and in-game (front-ask '("ARE YOU SURE YOU WANT" "TO END THE GAME?" ""
                                                           "PRESS Y OR N.")))
                                 (setq result 'title)))
                          (1 (setq *messages-on* (not *messages-on*)))))))
            (t (setq redraw nil))))))
