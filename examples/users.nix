# One NixOS machine whose users have their own purposes, selected in users.dsl.
# Pass compile from `inputs.purposes.lib.forSystem system`, then import
# `plan.nixos "workstation"` beside Home Manager's NixOS module.
{ compile }:
compile { from = [ ./users.dsl ]; }
