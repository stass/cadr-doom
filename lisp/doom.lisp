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

(load "OZ: //upload//render.lisp")
(load "OZ: //upload//world.lisp")
(load "OZ: //upload//things.lisp")
(load "OZ: //upload//sprites.lisp")
(load "OZ: //upload//play.lisp")
(load "OZ: //upload//menu.lisp")
(load "OZ: //upload//level.lisp")
(front-load "OZ: //upload//front.pic")
(doom-main)
