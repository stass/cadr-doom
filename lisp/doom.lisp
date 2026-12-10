;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Outline Doom in one form: upload render.lisp, world.lisp, things.lisp,
;;; sprites.lisp, play.lisp, menu.lisp, level.lisp, this file, the front
;;; end's pictures front.pic (tools/wad2front) and a map file and sprite
;;; file per map, e1m1.map and e1m1.spr and so on (tools/wad2map,
;;; tools/wad2sprites), then
;;;   (load "OZ: //upload//doom.lisp")
;;; loads the game and shows the title; a key opens the menu (see
;;; menu.lisp for its keys and play.lisp for play's; Quit Game or Q gives
;;; the Listener back).
;;;
;;; Each file is loaded without a type: System 100's LOAD opens
;;; NAME.qfasl when there is one and NAME.lisp otherwise. Uploading the
;;; QFASL files tools/compile-qfasl makes, as the webcadr page does,
;;; skips reading and compiling the sources; uploading its front.qfasl,
;;; the pictures of front.pic as FRONT-LOAD leaves them, skips reading
;;; front.pic (FRONT-RESTORE).

(load "OZ: //upload//render")
(load "OZ: //upload//world")
(load "OZ: //upload//things")
(load "OZ: //upload//sprites")
(load "OZ: //upload//play")
(load "OZ: //upload//menu")
(load "OZ: //upload//level")
(front-restore "OZ: //upload//front.qfasl" "OZ: //upload//front.pic")
(doom-main)
