// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file defines types for an experimental feature (golang/go#76331,
// microsoft/language-server-protocol#1164). As an experimental feature,
// these types are not yet included in tsprotocol.go.

module protocol

import encoding.json
import fmt

// InteractiveResolveOptions represents the server capabilities for interactive
// resolve.
export struct InteractiveResolveOptions {
    export kinds: [string] `json:"kinds" xml:"Kinds,xdefault"`,
}

// FormFieldKind represents the supported input kinds for form fields.
export type FormFieldKind = string

export const FORM_FIELD_KIND_STRING: FormFieldKind = "string"
export const FORM_FIELD_KIND_FILE: FormFieldKind = "file"
export const FORM_FIELD_KIND_BOOL: FormFieldKind = "bool"
export const FORM_FIELD_KIND_NUMBER: FormFieldKind = "number"
export const FORM_FIELD_KIND_ENUM: FormFieldKind = "enum"
export const FORM_FIELD_KIND_LAZY_ENUM: FormFieldKind = "lazyEnum"
export const FORM_FIELD_KIND_LIST: FormFieldKind = "list"

// InteractiveResolveClientCapabilities represents the client capabilities for
// interactive resolve.
export struct InteractiveResolveClientCapabilities {
    export input_types: [FormFieldKind] `json:"inputTypes" xml:"InputTypes,xdefault"`,
}

// FormFieldTypeString defines a text input.
//
// It is defined as a struct to allow for future extensibility, such as
// adding regex validation or file URI constraints.
export struct FormFieldTypeString {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
}

// FileExistence whether the file denoted by a DocumentURI exists.
//
// It is a bit set allowing combinations of existence states. For
// example, New|Existing allows either state.
export type FileExistence = uint32

// New indicates that file has not yet been created.
export const FILE_EXISTENCE_NEW: FileExistence = 1 << 0
// Existing indicates that the file exists already.
export const FILE_EXISTENCE_EXISTING: FileExistence = 1 << 1

// FileType represents the expected filesystem resource type.
//
// It is a bit set allowing combinations of file types. For example, Regular|Directory
// allows either types.
export type FileType = uint32

// Regular indicates the resource could be a regular file.
export const FILE_TYPE_REGULAR: FileType = 1 << 0
// Directory indicates the resource could be a directory.
export const FILE_TYPE_DIRECTORY: FileType = 1 << 1

// FormFieldTypeFile defines an input for a file or directory URI.
//
// The client determines the best mechanism to collect this information from
// the user (e.g., a graphical file picker, a text input with autocomplete, etc).
//
// The value returned by the client must be a valid "DocumentUri" as defined
// in the LSP specification:
// https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#documentUri
export struct FormFieldTypeFile {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
    export existence: FileExistence `json:"existence" xml:"Existence,xdefault"`,
    export type: FileType `json:"type" xml:"Type,xdefault"`,
    export filters: [string] `json:"filters" xml:"Filters,xdefault"`,
}

// FormFieldTypeBool defines a boolean input.
export struct FormFieldTypeBool {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
}

// FormFieldTypeNumber defines a numeric input.
//
// It is defined as a struct to allow for future extensibility, such as
// adding range constraints (min/max) or precision requirements.
export struct FormFieldTypeNumber {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
}

// FormEnumEntry represents a single option in an enumeration.
export struct FormEnumEntry {
    export value: string `json:"value" xml:"Value,xdefault"`,
    export description: string `json:"description" xml:"Description,xdefault"`,
}

// FormFieldTypeEnum defines a selection from a set of values.
//
// Use this type when:
// - The number of options is small (e.g., < 20).
// - All options are known at the time the form is created.
export struct FormFieldTypeEnum {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
    export entries: [FormEnumEntry] `json:"entries" xml:"Entries,xdefault"`,
}

// FormFieldTypeLazyEnum defines a selection from a large or dynamic enum entry set.
//
// Use this type when:
//  1. The dataset is too large to send efficiently in a single payload
//     (e.g., thousands of workspace symbols, file uri or cloud resources).
//  2. The available options depend on the user's input (e.g., semantic search).
//  3. Generating the list is expensive and should only be done if requested.
//
// The client is expected to render a search interface (e.g., a combo box with
// a text input) and query the server via 'interactive/listEnum' as the user types.
export struct FormFieldTypeLazyEnum {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
    export source: string `json:"source" xml:"Source,xdefault"`,
    export config: json::RawMessage `json:"config,omitempty" xml:"Config,xdefault"`,
}

// FormFieldTypeList defines a homogeneous list of items.
export struct FormFieldTypeList {
    export kind: FormFieldKind `json:"kind" xml:"Kind,xdefault"`,
    export element_type: any `json:"elementType" xml:"ElementType,xdefault"`,
}

// FormField describes a single question in a form and its validation state.
export struct FormField {
    export id: string `json:"id" xml:"ID,xdefault"`,
    export description: string `json:"description" xml:"Description,xdefault"`,
    export type: any `json:"type" xml:"Type,xdefault"`,
    export required: boolean `json:"required" xml:"Required,xdefault"`,
    export default: any `json:"default,omitempty" xml:"Default,xdefault"`,
    export error: string `json:"error,omitempty" xml:"Error,xdefault"`,
}

// FormAnswer describes a single answer to a FormField, identified by its unique
// ID.
export struct FormAnswer {
    export id: string `json:"id" xml:"ID,xdefault"`,
    export value: any `json:"value" xml:"Value,xdefault"`,
}

// Answer returns the answer with the given ID, converted to T.
//
// An absent answer is not an error: exist reports whether the form has one,
// and its absence is for the caller to interpret, since the question may be
// unanswered or simply optional.
//
// An error means the answer is unusable, because the client sent a value that
// is not a T, or answered the same question more than once. Answer reports
// these rather than panicking, as the answers come from the client and may not
// be trusted.
export function interactive_answer<T>(p: &InteractiveParams, id: string) -> (T, boolean, Error) {
    let mutable v: T = T::zero()
    _ = v
    let mutable matches = 0
    for ans in p.form_answers {
        if ans.id == id {
            matches += 1
            let (val, ok) = try_as<T>(ans.value)
            if not ok {
                return (v, true, fmt::errorf("form answer %q has unexpected type %T, want %T", id, ans.value, v))
            }
            v = val
        }
    }
    if matches == 0 {
        return (v, false, nil)
    } else if matches > 1 {
        return (v, true, fmt::errorf("form contains duplicate answer %q", id))
    }
    return (v, true, nil)
}

// InteractiveParams facilitates a multi-step, interactive dialogue between the
// client and server during a Language Server Protocol (LSP) request.
//
// It implements a non-standard protocol extension microsoft/language-server-protocol#1164
// . By embedding this type into standard request parameters (such as
// [ExecuteCommandParams] or [RenameParams]) and pairing them with dedicated
// resolution methods (like [Server.ResolveCommand] or other ResolveXXX handlers),
// standard operations can be transformed into interactive workflows.
//
// Standard LSP resolution methods (like "codeAction/resolve") cannot be used
// for these interactive forms because editors often trigger them eagerly to
// render previews, which would prematurely present UI forms to the user.
// The dedicated ResolveXXX pattern ensures the interactive dialogue strictly
// begins only *after* the user has explicitly indicated intent (for example,
// by clicking a specific Code Action).
//
// The following sequence illustrates the typical handshake, using a code action
// that resolves to a command as an example:
//
//  1. The client requests code actions for the current text selection.
//  2. The server responds with a code action containing a standard LSP Command
//     (title, command, and arguments).
//  3. The client calls [Server.ResolveCommand] with the initial command details
//     wrapped in an [ExecuteCommandParams] to determine if the execution requires
//     interactive input.
//  4. The server responds with an [ExecuteCommandParams]. If user input is
//     required, the server populates the FormFields array with the required schema.
//  5. The client observes the non-empty FormFields and presents a corresponding
//     user interface.
//  6. The user submits their input, and the client issues another
//     [Server.ResolveCommand] request, this time populating the FormAnswers array.
//  7. The server validates the answers. If invalid, it returns a form with error
//     messages attached to specific FormFields. Steps 5-7 repeat until the server
//     omits FormFields entirely, indicating the answers are valid and complete.
//  8. The client calls [Server.ExecuteCommand] with the finalized FormAnswers to
//     execute the action.
//
// The server populates FormFields to define the input schema. If FormFields is
// omitted or empty, the interactive phase is considered complete and the provided
// FormAnswers have been fully validated.
//
// The server may optionally populate FormAnswers alongside FormFields to preserve
// previous user input or provide default values for the client to render.
export struct InteractiveParams {
    export form_fields: [FormField] `json:"formFields,omitempty" xml:"FormFields,xdefault"`,
    export form_answers: [FormAnswer] `json:"formAnswers,omitempty" xml:"FormAnswers,xdefault"`,
}

// InteractiveListEnumParams defines the parameters for the
// 'interactive/listEnum' request.
export struct InteractiveListEnumParams {
    export source: string `json:"source" xml:"Source,xdefault"`,
    export config: json::RawMessage `json:"config,omitempty" xml:"Config,xdefault"`,
    export query: string `json:"query" xml:"Query,xdefault"`,
}
