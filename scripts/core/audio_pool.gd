class_name AudioPool
extends Node

## Owns the sound-effect voices, one pool per scene that can make noise. Sfx is static so the
## gate can parse every script on its own, but a static cache of nodes outlives the tree and
## showed up as leaked audio at exit; the voices therefore live under this node instead, and
## are stopped with it.

func _ready() -> void:
	Sfx.attach(self)

func _exit_tree() -> void:
	Sfx.stop_all()
