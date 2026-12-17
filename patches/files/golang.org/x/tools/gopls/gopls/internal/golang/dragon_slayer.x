// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module golang

import context
import fmt
import x.ast
import x.token
import "golang.org/x/tools/gopls/internal/protocol"
import "golang.org/x/tools/gopls/internal/protocol/command"

// dragonPos is a position on the map: x grows eastward, y grows northward.
struct DragonPos {
    x: integer,
    y: integer,
}

let dragon_sword = DragonPos { x: 0, y: 1 }
let dragon_lair = DragonPos { x: 1, y: 1 }

// dragonMoveQuestion asks which way the slayer goes next.
let dragon_move_question = FormQuestion<string, DragonPos> { id: "move", description: "Which way? The dragon's roar echoes from the north-east.", required: true, types: ([any]) { protocol::FormFieldTypeEnum { kind: protocol::FORM_FIELD_KIND_ENUM, entries: ([protocol::FormEnumEntry]) { protocol::FormEnumEntry { value: "north", description: "Go North" }, protocol::FormEnumEntry { value: "south", description: "Go South" }, protocol::FormEnumEntry { value: "east", description: "Go East" }, protocol::FormEnumEntry { value: "west", description: "Go West" } } } }, convert: function(answer: string) -> (DragonPos, Error) {
    when answer is {
        "north" => {
            return (DragonPos { x: 0, y: 1 }, nil)
        }
        "south" => {
            return (DragonPos { x: 0, y: -1 }, nil)
        }
        "east" => {
            return (DragonPos { x: 1, y: 0 }, nil)
        }
        "west" => {
            return (DragonPos { x: -1, y: 0 }, nil)
        }
    }
    return (DragonPos {}, fmt::errorf("you cannot %q here", answer))
} }
// dragonPickupSwordQuestion asks whether the slayer picks up the sword.
let dragon_pickup_sword_question = FormQuestion<string, boolean> { id: "pickup", description: "A sword lies on the ground. Its blade is engraved: \"dragonSlayer. Strike the belly.\"", required: true, types: ([any]) { protocol::FormFieldTypeEnum { kind: protocol::FORM_FIELD_KIND_ENUM, entries: ([protocol::FormEnumEntry]) { protocol::FormEnumEntry { value: "yes", description: "Pick up the sword" }, protocol::FormEnumEntry { value: "no", description: "Leave it" } } } }, convert: function(s: string) -> (boolean, Error) {
    when s is {
        "yes" => {
            return (true, nil)
        }
        "no" => {
            return (false, nil)
        }
    }
    return (false, fmt::errorf("pickup doesn't accept answer: %s", s))
} }
// dragonArmedAttackQuestion asks an armed slayer how to attack.
let dragon_armed_attack_question = FormQuestion<string, string> { id: "attack", description: "You are in the dragon's lair! How do you attack?", required: true, types: ([any]) { protocol::FormFieldTypeEnum { kind: protocol::FORM_FIELD_KIND_ENUM, entries: ([protocol::FormEnumEntry]) { protocol::FormEnumEntry { value: "sword", description: "With the sword" }, protocol::FormEnumEntry { value: "fists", description: "With your bare hands" } } } } }
// dragonUnarmedAttackQuestion asks an unarmed slayer how to attack.
let dragon_unarmed_attack_question = FormQuestion<string, string> { id: "attack", description: "You are in the dragon's lair! (If only you had a sword...) How do you attack?", required: true, types: ([any]) { protocol::FormFieldTypeEnum { kind: protocol::FORM_FIELD_KIND_ENUM, entries: ([protocol::FormEnumEntry]) { protocol::FormEnumEntry { value: "fists", description: "With your bare hands" } } } } }
// dragonTargetQuestion asks where the slayer strikes.
let dragon_target_question = FormQuestion<string, string> { id: "target", description: "Where do you strike?", required: true, types: ([any]) { protocol::FormFieldTypeEnum { kind: protocol::FORM_FIELD_KIND_ENUM, entries: ([protocol::FormEnumEntry]) { protocol::FormEnumEntry { value: "head", description: "The head" }, protocol::FormEnumEntry { value: "wing", description: "A wing" }, protocol::FormEnumEntry { value: "belly", description: "The belly" } } } } }
let dragon_slayer_questions = ([Question]) { dragon_move_question, dragon_pickup_sword_question, dragon_armed_attack_question, dragon_unarmed_attack_question, dragon_target_question }

// DragonSlayer plays the game, asking the questions through d.
//
// It returns [command.ErrPendingAnswer] (or a client protocol error) while
// the game is still in progress. Once the game is over, it reports whether
// the dragon was slain, and a message describing the outcome.
export function dragon_slayer(d: &Dialog) -> (boolean, string, Error) {
    let mutable pos: DragonPos = DragonPos {}
    let mutable armed: boolean = false
    {
        let mutable moves = 0
        while pos != dragon_lair {
            if moves == 6 {
                return (false, "You wandered for too long, and the dragon flew away.", nil)
            }
            let delta = dialog_ask(d, dragon_move_question)
            {
                let err_1 = d.check()
                if err_1 != nil {
                    return (false, "", err_1)
                }
            }
            pos = DragonPos { x: pos.x + delta.x, y: pos.y + delta.y }
            if (pos == dragon_sword) and not armed {
                armed = dialog_ask(d, dragon_pickup_sword_question)
                {
                    let err_2 = d.check()
                    if err_2 != nil {
                        return (false, "", err_2)
                    }
                }
            }
            moves += 1
        }
    }
    let attack_method = dialog_ask(d, cond(armed, dragon_armed_attack_question, dragon_unarmed_attack_question))
    let attack_target = dialog_ask(d, dragon_target_question)
    {
        let err_3 = d.check()
        if err_3 != nil {
            return (false, "", err_3)
        }
    }
    when {
        (attack_method == "fists") => {
            return (false, fmt::sprintf("You punch the dragon's %s. It is not impressed, and has you for lunch.", attack_target), nil)
        }
        (attack_target != "belly") => {
            return (false, fmt::sprintf("Your sword glances off the dragon's %s. It has you for lunch.", attack_target), nil)
        }
        _ => {
            return (true, "Victory! The dragon is slain.", nil)
        }
    }
}

// goplsDragonSlayer produces the "Slay the dragon" code action, offered only
// on the name of a package-level variable named dragonSlayer.
// See [server.commandHandler.DragonSlayer] for command implementation.
function gopls_dragon_slayer(_: context::Context, req: &CodeActionsRequest) -> Error {
    if not supports_dialog(req.snapshot.options().ClientOptions, dragon_slayer_questions) {
        return nil
    }
    for decl in req.pgf.file.decls {
        let (decl_1, ok) = try_as<&ast::GenDecl>(decl)
        if not ok or (decl_1.tok != token::VAR) {
            continue
        }
        for spec in decl_1.specs {
            for id in assert_as<&ast::ValueSpec>(spec).names {
                if (id.name == "dragonSlayer") and (id.pos() <= req.start) and (req.end <= id.end()) {
                    let cmd = command::new_dragon_slayer_command("Slay the dragon", command::DragonSlayerArgs { location: req.loc })
                    req.add_command_action(cmd, false)
                    return nil
                }
            }
        }
    }
    return nil
}
