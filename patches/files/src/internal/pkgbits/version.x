// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module pkgbits

// Version indicates a version of a unified IR bitstream.
// Each Version indicates the addition, removal, or change of
// new data in the bitstream.
//
// These are serialized to disk and the interpretation remains fixed.
export newtype Version = uint32

// V0: initial prototype.
//
// All data that is not assigned a Field is in version V0
// and has not been deprecated.
export const V0: Version = 0
// V1: adds the Flags uint32 word
export const V1: Version = 1
// V2: removes unused legacy fields and supports type parameters for aliases.
// - remove the legacy "has init" bool from the public root
// - remove obj's "derived func instance" bool
// - add a TypeParamNames field to ObjAlias
// - remove derived info "needed" bool
export const V2: Version = 2
// V3: introduces a more compact format for composite literal element lists
// - negative lengths indicate that (some) elements may have keys
// - positive lengths indicate that no element has a key
// - a negative struct field index indicates an embedded field
export const V3: Version = 3
// V4: encodes generic methods as standalone function objects
export const V4: Version = 4
// V5: encodes the index of methods to preserve relative order
// of nongeneric and generic methods (go.dev/issue/81188).
export const V5: Version = 5
// V6: encodes explicit export visibility bit on objects and selectors (for .x).
export const V6: Version = 6
const NUM_VERSIONS = 7

// Field denotes a unit of data in the serialized unified IR bitstream.
// It is conceptually a like field in a structure.
//
// We only really need Fields when the data may or may not be present
// in a stream based on the Version of the bitstream.
//
// Unlike much of pkgbits, Fields are not serialized and
// can change values as needed.
export newtype Field = integer

// Flags in a uint32 in the header of a bitstream
// that is used to indicate whether optional features are enabled.
export const FLAGS: Field = 0
// Deprecated: HasInit was a bool indicating whether a package
// has any init functions.
export const HAS_INIT: Field = 1
// Deprecated: DerivedFuncInstance was a bool indicating
// whether an object was a function instance.
export const DERIVED_FUNC_INSTANCE: Field = 2
// ObjAlias has a list of TypeParamNames.
export const ALIAS_TYPE_PARAM_NAMES: Field = 3
// Deprecated: DerivedInfoNeeded was a bool indicating
// whether a type was a derived type.
export const DERIVED_INFO_NEEDED: Field = 4
// Composite literals use a more compact format for element lists.
export const COMPACT_COMP_LITERALS: Field = 5
// Generic methods may appear as standalone function objects.
export const GENERIC_METHODS: Field = 6
// Method index is encoded to preserve relative order of
// nongeneric and generic methods.
export const PRESERVE_METHOD_ORDER: Field = 7
// Explicit export bit is encoded on SectionName and SyncSelector.
export const EXPLICIT_EXPORT: Field = 8
const NUM_FIELDS = 9

// introduced is the version a field was added.
let introduced = ([Version; NUM_FIELDS]) { FLAGS: V1, ALIAS_TYPE_PARAM_NAMES: V2, COMPACT_COMP_LITERALS: V3, GENERIC_METHODS: V4, PRESERVE_METHOD_ORDER: V5, EXPLICIT_EXPORT: V6 }

// removed is the version a field was removed in or 0 for fields
// that have not yet been deprecated.
// (So removed[f]-1 is the last version it is included in.)
let removed = ([Version; NUM_FIELDS]) { HAS_INIT: V2, DERIVED_FUNC_INSTANCE: V2, DERIVED_INFO_NEEDED: V2 }

// Has reports whether field f is present in a bitstream at version v.
export function (v: Version).has(f: Field) -> boolean {
    return (introduced[f] <= v) and ((v < removed[f]) or (removed[f] == V0))
}
