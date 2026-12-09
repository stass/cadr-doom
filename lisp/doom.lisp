;;; -*- Mode:LISP; Package:USER; Base:10 -*-
;;; SPDX-License-Identifier: GPL-2.0-only
;;; Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
;;;
;;; Wireframe Doom in one form: upload render.lisp, world.lisp, things.lisp, sprites.lisp,
;;; play.lisp, this file, e1m1.map (tools/wad2map) and e1m1.spr (tools/wad2sprites), then
;;;   (load "OZ: //upload//doom.lisp")
;;; loads the renderer and the map and starts walking (see play.lisp for
;;; the keys; Q gives the Listener back).

(load "OZ: //upload//render.lisp")
(load "OZ: //upload//world.lisp")
(load "OZ: //upload//things.lisp")
(load "OZ: //upload//sprites.lisp")
(load "OZ: //upload//play.lisp")
(doom-load "OZ: //upload//e1m1.map" nil)
(sprites-load "OZ: //upload//e1m1.spr")
(doom-play)
