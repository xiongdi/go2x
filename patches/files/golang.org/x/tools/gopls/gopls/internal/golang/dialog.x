// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module golang

import errors
import fmt
import "golang.org/x/tools/gopls/internal/protocol"
import "golang.org/x/tools/gopls/internal/protocol/command"
import "golang.org/x/tools/gopls/internal/settings"

// Dialog manages the collection, client capability negotiation, and validation
// of interactive form fields for a command.
//
// It reads client answers from params.FormAnswers and populates
// params.FormFields as the output parameter when [command.ErrPendingAnswer]
// is returned.
export struct Dialog {
    options: settings::ClientOptions,
    params: &protocol::InteractiveParams,
    seen: {string: integer},
    pending: boolean,
    err: Error,
}

// NewDialog returns a new [Dialog] for negotiating and validating interactive
// form fields with the client.
export function new_dialog(options: settings::ClientOptions, mutable params: &protocol::InteractiveParams) -> &Dialog {
    params.form_fields = nil
    return &Dialog { options: options, params: params, seen: ({string: integer})::new() }
}

// Ask adds the best client-supported candidate for q to the dialog form,
// validates and converts the user's answer (if provided), and returns the
// converted value. If the same question ID is asked multiple times, subsequent
// fields are suffixed with 1, 2, etc.
//
// If the answer is missing or fails validation, Ask marks the dialog as pending
// (and attaches any validation error to the field). If the answer is malformed,
// Ask records the client error to be returned by [Dialog.Check].
export function dialog_ask<In, Out>(mutable d: &Dialog, q: FormQuestion<In, Out>) -> Out {
    let mutable res: Out = Out::zero()
    function() {
        let mutable field = q.best_field(d.options)
        {
            let n = d.seen[q.id]
            if n > 0 {
                field.id = fmt::sprintf("%s%d", q.id, n)
            }
        }
        d.seen[q.id] += 1
        defer function() {
            d.params.form_fields = d.params.form_fields.appending(field)
        }()
        let (raw, exists, mutable err) = protocol::interactive_answer<In>(d.params, field.id)
        if err != nil {
            d.err = errors::join(d.err, err)
            res = res
            return
        }
        if not exists {
            d.pending = true
            res = res
            return
        }
        if q.convert == nil {
            res = assert_as<Out>((raw as any))
            return
        }
        let (val, _tmp) = q.convert(raw)
        err = _tmp
        if err != nil {
            field.error = err.error()
            d.pending = true
            res = res
            return
        }
        res = val
        return
    }()
    return res
}

// Check reports whether all questions asked so far have valid answers.
// It returns any client protocol errors first, or [command.ErrPendingAnswer]
// if any question is missing an answer or failed validation.
export function (d: &Dialog).check() -> Error {
    if d.err != nil {
        return d.err
    }
    if d.pending {
        return command::err_pending_answer
    }
    return nil
}

// formQuestion defines a question in an interactive dialog.
//
// In is the raw JSON answer type sent by the client (e.g., string), and Out is
// the validated and converted Go value returned to the caller.
struct FormQuestion<In, Out> {
    export id: string `json:"ID" xml:"ID,xdefault"`,
    export description: string `json:"Description" xml:"Description,xdefault"`,
    export required: boolean `json:"Required" xml:"Required,xdefault"`,
    export default: any `json:"Default" xml:"Default,xdefault"`,
    export types: [any] `json:"Types" xml:"Types,xdefault"`,
    convert: (In) -> (Out, Error),
}

// WithConvert returns a copy of q with the given convert function.
export function (mutable q: FormQuestion<In, Out>).with_convert(fn: (In) -> (Out, Error)) -> FormQuestion<In, Out> {
    q.convert = fn
    return q
}

// bestField returns a [protocol.FormField] using the most preferred candidate
// type in q.Types that the client supports, or the zero FormField if the client
// supports none of them.
function (q: FormQuestion<In, Out>).best_field(options: settings::ClientOptions) -> protocol::FormField {
    if q.types.length() == 0 {
        panic(fmt::sprintf("question %q has no candidate types", q.id))
    }
    for typ in q.types {
        if options.supported_interactive_input_types.contains(form_field_input_kind(typ)) {
            return protocol::FormField { id: q.id, description: q.description, type: typ, required: q.required, default: q.default }
        }
    }
    return protocol::FormField {}
}

// question erases the [In, Out] type parameters of [formQuestion] so questions
// with different output types can be grouped in a slice for [supportsDialog].
interface Question {
    private function best_field(settings::ClientOptions) -> protocol::FormField
}

// supportsDialog reports whether the client has sufficient protocol capabilities
// to participate in an interactive dialog for the given questions.
//
// The client must support at least one candidate input type for every question;
// otherwise supportsDialog returns false.
//
// If questions is empty or any question has no candidate types, supportsDialog panics.
function supports_dialog(options: settings::ClientOptions, questions: [Question]) -> boolean {
    if questions.length() == 0 {
        panic("supportsDialog called with empty questions")
    }
    for q in questions {
        if q.best_field(options) == (protocol::FormField {}) {
            return false
        }
    }
    return true
}

// formFieldInputKind extracts the interactive input type from a
// protocol.FormFieldType*.
//
// It panics if the type is unknown, as forms are generated internally by gopls.
function form_field_input_kind(typ: any) -> protocol::FormFieldKind {
    when typ is {
        protocol::FormFieldTypeString as t => {
            return t.kind
        }
        protocol::FormFieldTypeFile as t => {
            return t.kind
        }
        protocol::FormFieldTypeBool as t => {
            return t.kind
        }
        protocol::FormFieldTypeNumber as t => {
            return t.kind
        }
        protocol::FormFieldTypeEnum as t => {
            return t.kind
        }
        protocol::FormFieldTypeLazyEnum as t => {
            return t.kind
        }
        protocol::FormFieldTypeList as t => {
            return t.kind
        }
        _ => {
            panic(fmt::sprintf("gopls bug: unhandled FormFieldType %T", typ))
        }
    }
}
