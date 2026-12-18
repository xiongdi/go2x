// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types2

import cmd.compile.internal.syntax
import strings
import sync
import sync.atomic
import unsafe as _

// A Named represents a named (defined) type.
//
// A declaration such as:
//
//	type S struct { ... }
//
// creates a defined type whose underlying type is a struct,
// and binds this type to the object S, a [TypeName].
// Use [Named.Underlying] to access the underlying type.
// Use [Named.Obj] to obtain the object S.
//
// Before type aliases (Go 1.9), the spec called defined types "named types".
export struct Named {
    check: &Checker,
    obj_field: &TypeName,
    allow_nil_rhs: boolean,
    inst: &Instance_inner,
    mu: sync::Mutex,
    state_: uint32,
    from_rhs: Type,
    tparams: &TypeParamList,
    underlying_field: Type,
    var_size: boolean,
    methods: [&Func],
    loader: (&Named) -> ([&TypeParam], Type, [&Func], [() -> unit]),
}

// instance holds information that is only necessary for instantiated named
// types.
struct Instance_inner {
    orig: &Named,
    targs: &TypeList,
    expanded_methods: integer,
    ctxt: &Context,
}

// stateMask represents each state in the lifecycle of a named type.
//
// Each named type begins in the initial state. A named type may transition to a new state
// according to the below diagram:
//
//	initial
//	lazyLoaded
//	unpacked
//	└── hasMethods
//	└── hasUnder
//	└── hasVarSize
//
// That is, descent down the tree is mostly linear (initial through unpacked), except upon
// reaching the leaves (hasMethods, hasUnder, and hasVarSize). A type may occupy any
// combination of the leaf states at once (they are independent states).
//
// To represent this independence, the set of active states is represented with a bit set. State
// transitions are monotonic. Once a state bit is set, it remains set.
//
// The above constraints significantly narrow the possible bit sets for a named type. With bits
// set left-to-right, they are:
//
//	00000 | initial
//	10000 | lazyLoaded
//	11000 | unpacked, which implies lazyLoaded
//	11100 | hasMethods, which implies unpacked (which in turn implies lazyLoaded)
//	11010 | hasUnder, which implies unpacked ...
//	11001 | hasVarSize, which implies unpacked ...
//	11110 | both hasMethods and hasUnder which implies unpacked ...
//	...   | (other combinations of leaf states)
//
// To read the state of a named type, use [Named.stateHas]; to write, use [Named.setState].
newtype StateMask = uint32

// initially, type parameters, RHS, underlying, and methods might be unavailable
const LAZY_LOADED: StateMask = 1 << 0
const UNPACKED: StateMask = 1 << 1
const HAS_METHODS: StateMask = 1 << 2
const HAS_UNDER: StateMask = 1 << 3
const HAS_VAR_SIZE: StateMask = 1 << 4

//x:linkname new_named cmd/compile/internal/types2.NewNamed
// NewNamed returns a new named type for the given type name, underlying type, and associated methods.
// If the given type name obj doesn't have a type yet, its type is set to the returned named type.
// The underlying type must not be a *Named.
export function new_named(obj: &TypeName, underlying: Type, methods: [&Func]) -> &Named {
    if as_named(underlying) != nil {
        panic("underlying type must not be *Named")
    }
    let n = (nil as (&Checker)).new_named(obj, underlying, methods)
    if underlying == nil {
        n.allow_nil_rhs = true
    } else {
        n.set_underlying(underlying)
    }
    return n
}

// unpack populates the type parameters, methods, and RHS of n.
//
// For the purposes of unpacking, there are three categories of named types:
//  1. Lazy loaded types
//  2. Instantiated types
//  3. All others
//
// Note that the above form a partition.
//
// Lazy loaded types:
// Type parameters, methods, and RHS of n become accessible and are fully
// expanded.
//
// Instantiated types:
// Type parameters, methods, and RHS of n become accessible, though methods
// are lazily populated as needed.
//
// All others:
// Effectively, nothing happens.
function (n: &Named).unpack() -> &Named {
    if n.state_has(LAZY_LOADED | UNPACKED) {
        return n
    }
    n.mu.lock()
    defer n.mu.unlock()
    if n.state_has(LAZY_LOADED | UNPACKED) {
        return n
    }
    if n.inst != nil {
        assert(n.from_rhs == nil)
        assert(n.loader == nil)
        let orig = n.inst.orig
        orig.unpack()
        n.from_rhs = n.expand_rhs()
        n.tparams = orig.tparams
        if orig.methods.length() == 0 {
            n.set_state(LAZY_LOADED | UNPACKED | HAS_METHODS)
            n.inst.ctxt = nil
        } else {
            n.set_state(LAZY_LOADED | UNPACKED)
        }
        assert(not n.state_has(HAS_UNDER))
        return n
    }
    if n.loader != nil {
        assert(n.from_rhs == nil)
        assert(n.inst == nil)
        let (tparams, underlying, methods, delayed) = n.loader(n)
        n.loader = nil
        n.tparams = bind_t_params(tparams)
        n.underlying_field = underlying
        n.from_rhs = underlying
        n.methods = methods
        n.set_state(LAZY_LOADED | UNPACKED | HAS_METHODS | HAS_UNDER)
        for f in delayed {
            f()
        }
        return n
    }
    n.set_state(LAZY_LOADED | UNPACKED | HAS_METHODS)
    assert(not n.state_has(HAS_UNDER))
    return n
}

// stateHas atomically determines whether the current state includes any active bit in sm.
function (n: &Named).state_has(m: StateMask) -> boolean {
    return ((atomic::load_uint32(&n.state_) as StateMask) & m) != 0
}

// setState atomically sets the current state to include each active bit in sm.
// Must only be called while holding n.mu.
function (n: &Named).set_state(m: StateMask) {
    atomic::or_uint32(&n.state_, (m as uint32))
    if DEBUG {
        let m_inner = (atomic::load_uint32(&n.state_) as StateMask)
        let u = (m_inner & UNPACKED) != 0
        if u {
            assert((m_inner & LAZY_LOADED) != 0)
        }
        if (m_inner & HAS_METHODS) != 0 {
            assert(u)
        }
        if (m_inner & HAS_UNDER) != 0 {
            assert(u)
        }
        if (m_inner & HAS_VAR_SIZE) != 0 {
            assert(u)
        }
    }
}

// newNamed is like NewNamed but with a *Checker receiver.
function (check: &Checker).new_named(obj: &TypeName, from_rhs: Type, methods: [&Func]) -> &Named {
    let typ_inner = &Named { check: check, obj_field: obj, from_rhs: from_rhs, methods: methods }
    if obj.object.typ == nil {
        obj.object.typ = typ_inner
    }
    if check != nil {
        check.needs_cleanup(typ_inner)
    }
    return typ_inner
}

// newNamedInstance creates a new named instance for the given origin and type
// arguments, recording pos as the position of its synthetic object (for error
// reporting).
//
// If set, expanding is the named type instance currently being expanded, that
// led to the creation of this instance.
function (check: &Checker).new_named_instance(pos: syntax::Pos, orig: &Named, targs: [Type], expanding: &Named) -> &Named {
    assert(targs.length() > 0)
    let obj = new_type_name(pos, orig.obj_field.object.pkg_field, orig.obj_field.object.name_field, nil)
    let inst = &Instance_inner { orig: orig, targs: new_type_list(targs) }
    if (expanding != nil) and (expanding.obj().object.pkg_field == obj.object.pkg_field) {
        inst.ctxt = expanding.inst.ctxt
    }
    let typ_inner = &Named { check: check, obj_field: obj, inst: inst }
    obj.object.typ = typ_inner
    if check != nil {
        check.needs_cleanup(typ_inner)
    }
    return typ_inner
}

function (n: &Named).cleanup() {
    if n.inst == nil {
        n.underlying()
    }
    n.check = nil
}

// Obj returns the type name for the declaration defining the named type t. For
// instantiated types, this is same as the type name of the origin type.
export function (t: &Named).obj() -> &TypeName {
    if t.inst == nil {
        return t.obj_field
    }
    return t.inst.orig.obj_field
}

// Origin returns the generic type from which the named type t is
// instantiated. If t is not an instantiated type, the result is t.
export function (t: &Named).origin() -> &Named {
    if t.inst == nil {
        return t
    }
    return t.inst.orig
}

// TypeParams returns the type parameters of the named type t, or nil.
// The result is non-nil for an (originally) generic type even if it is instantiated.
export function (t: &Named).type_params() -> &TypeParamList {
    return t.unpack().tparams
}

// SetTypeParams sets the type parameters of the named type t.
// t must not have type arguments.
export function (t: &Named).set_type_params(tparams: [&TypeParam]) {
    assert(t.inst == nil)
    t.unpack().tparams = bind_t_params(tparams)
}

// TypeArgs returns the type arguments used to instantiate the named type t.
export function (t: &Named).type_args() -> &TypeList {
    if t.inst == nil {
        return nil
    }
    return t.inst.targs
}

// NumMethods returns the number of explicit methods defined for t.
export function (t: &Named).num_methods() -> integer {
    return t.origin().unpack().methods.length()
}

// Method returns the i'th method of named type t for 0 <= i < t.NumMethods().
//
// For an ordinary or instantiated type t, the receiver base type of this method
// is the named type t. The returned Func's Signature will not have receiver
// type parameters.
//
// For an uninstantiated generic type t, each method receiver is instantiated with
// its receiver type parameters. The returned Func's Signature will have the
// receiver type parameters used to instantiate the receiver.
//
// Methods are numbered deterministically: given the same list of source files
// presented to the type checker, or the same sequence of NewMethod and AddMethod
// calls, the mapping from method index to corresponding method remains the same.
// But the specific ordering is not specified and must not be relied on as it may
// change in the future.
export function (t: &Named).method(i: integer) -> &Func {
    t.unpack()
    if t.state_has(HAS_METHODS) {
        return t.methods[i]
    }
    assert(t.inst != nil)
    let orig = t.inst.orig
    t.mu.lock()
    defer t.mu.unlock()
    if t.methods.length() != orig.methods.length() {
        assert(t.methods.length() == 0)
        t.methods = ([&Func])::with_length(orig.methods.length())
    }
    if t.methods[i] == nil {
        assert(t.inst.ctxt != nil)
        t.methods[i] = t.expand_method(i)
        t.inst.expanded_methods += 1
        if t.inst.expanded_methods == orig.methods.length() {
            t.set_state(HAS_METHODS)
            t.inst.ctxt = nil
        }
    }
    return t.methods[i]
}

// expandMethod substitutes type arguments in the i'th method for an
// instantiated receiver. A returned Func's Signature never has
// receiver type parameters.
function (t: &Named).expand_method(i: integer) -> &Func {
    let orig = t.inst.orig.method(i)
    assert(orig != nil)
    let check = t.check
    if check != nil {
        check.obj_decl(orig)
    }
    let old_sig = assert_as<&Signature>(orig.object.typ)
    let rtpars = old_sig.rparams.list()
    let rtargs = t.inst.targs.list()
    let mutable new_sig = old_sig
    if rtpars.length() == rtargs.length() {
        let smap = make_subst_map(rtpars, rtargs)
        let mutable ctxt: &Context = nil
        if check != nil {
            ctxt = check.context()
        }
        new_sig = assert_as<&Signature>(check.subst(orig.object.pos_field, old_sig, smap, t, ctxt))
    }
    if new_sig == old_sig {
        let copy_inner = *old_sig
        new_sig = &copy_inner
    }
    let mutable rtyp: Type = nil
    if orig.has_ptr_recv() {
        rtyp = new_pointer(t)
    } else {
        rtyp = t
    }
    new_sig.recv_field = clone_var(old_sig.recv_field, rtyp)
    new_sig.rparams = nil
    return clone_func(orig, new_sig)
}

// SetUnderlying sets the underlying type and marks t as complete.
// t must not have type arguments.
export function (t: &Named).set_underlying(u: Type) {
    assert(t.inst == nil)
    if u == nil {
        panic("underlying type must not be nil")
    }
    if as_named(u) != nil {
        panic("underlying type must not be *Named")
    }
    t.mu.lock()
    defer t.mu.unlock()
    t.from_rhs = u
    t.allow_nil_rhs = false
    t.set_state(LAZY_LOADED | UNPACKED | HAS_METHODS)
    t.underlying_field = u
    t.set_state(HAS_UNDER)
}

// AddMethod adds method m unless it is already in the method list.
// The method must be in the same package as t, and t must not have
// type arguments.
export function (t: &Named).add_method(m: &Func) {
    assert(same_pkg(t.obj_field.object.pkg_field, m.object.pkg_field))
    assert(t.inst == nil)
    t.unpack()
    if t.method_index(m.object.name_field, false) < 0 {
        t.methods = t.methods.appending(m)
    }
}

// methodIndex returns the index of the method with the given name.
// If foldCase is set, capitalization in the name is ignored.
// The result is negative if no such method exists.
function (t: &Named).method_index(name: string, fold_case: boolean) -> integer {
    if name == "_" {
        return -1
    }
    if fold_case {
        for (i, m) in t.methods {
            if strings::equal_fold(m.object.name_field, name) {
                return i
            }
        }
    } else {
        for (i_inner, m_inner) in t.methods {
            if m_inner.object.name_field == name {
                return i_inner
            }
        }
    }
    return -1
}

// rhs returns [Named.fromRHS].
//
// In debug mode, it also asserts that n is in an appropriate state.
function (n: &Named).rhs() -> Type {
    if DEBUG {
        assert(n.state_has(LAZY_LOADED | UNPACKED))
    }
    return n.from_rhs
}

// Underlying returns the [underlying type] of the named type t, resolving all
// forwarding declarations. Underlying types are never Named, TypeParam, or
// Alias types.
//
// [underlying type]: https://go.dev/ref/spec#Underlying_types.
export function (n: &Named).underlying() -> Type {
    n.unpack()
    if n.rhs() == nil {
        assert(n.allow_nil_rhs)
        return nil
    }
    if not n.state_has(HAS_UNDER) {
        n.resolve_underlying()
    }
    return n.underlying_field
}

export function (t: &Named).string() -> string {
    return type_string(t, nil)
}

// resolveUnderlying computes the underlying type of n. If n already has an
// underlying type, nothing happens.
//
// It does so by following RHS type chains for alias and named types. If any
// other type T is found, each named type in the chain has its underlying
// type set to T. Aliases are skipped because their underlying type is
// not memoized.
//
// resolveUnderlying assumes that there are no direct cycles; if there were
// any, they were broken (by setting the respective types to invalid) during
// the directCycles check phase.
function (n: &Named).resolve_underlying() {
    assert(n.state_has(LAZY_LOADED | UNPACKED))
    let mutable seen: {&Named: boolean} = nil
    if DEBUG {
        seen = ({&Named: boolean})::new()
    }
    let mutable path: [&Named] = nil
    let mutable u: Type = nil
    {
        let mutable rhs = (n as Type)
        while u == nil {
            when rhs is type {
                &Alias as t => {
                    rhs = unalias_inner(t)
                }
                &Named as t => {
                    if DEBUG {
                        assert(not seen[t])
                        seen[t] = true
                    }
                    if t.state_has(HAS_UNDER) {
                        u = t.underlying_field
                        break
                    }
                    if DEBUG {
                        seen[t] = true
                    }
                    path = path.appending(t)
                    t.unpack()
                    rhs = t.rhs()
                    assert(rhs != nil)
                }
                _ => {
                    u = rhs
                }
            }
        }
    }
    for t_inner in path {
        function() {
            t_inner.mu.lock()
            defer t_inner.mu.unlock()
            if not t_inner.state_has(HAS_UNDER) {
                t_inner.underlying_field = u
                t_inner.set_state(HAS_UNDER)
            }
        }()
    }
}

function (n: &Named).lookup_method(pkg: &Package, name: string, fold_case: boolean) -> (integer, &Func) {
    n.unpack()
    {
        let i = n.origin().method_index(name, fold_case)
        if i >= 0 {
            let mutable m = n.method(i)
            if same_pkg(n.obj_field.object.pkg_field, pkg) or m.object.exported() or fold_case {
                return (i, m)
            }
        }
    }
    return (-1, nil)
}

// context returns the type-checker context.
function (check: &Checker).context() -> &Context {
    if check.ctxt == nil {
        check.ctxt = new_context()
    }
    return check.ctxt
}

// expandRHS crafts a synthetic RHS for an instantiated type using the RHS of
// its origin type (which must be a generic type).
//
// Suppose that we had:
//
//	type T[P any] struct {
//	  f P
//	}
//
//	type U T[int]
//
// When we go to U, we observe T[int]. Since T[int] is an instantiation, it has no
// declaration. Here, we craft a synthetic RHS for T[int] as if it were declared,
// somewhat similar to:
//
//	type T[int] struct {
//	  f int
//	}
//
// And note that the synthetic RHS here is the same as the underlying for U. Now,
// consider:
//
//	type T[_ any] U
//	type U int
//	type V T[U]
//
// The synthetic RHS for T[U] becomes:
//
//	type T[U] U
//
// Whereas the underlying of V is int, not U.
function (n: &Named).expand_rhs() -> Type {
    let mutable rhs: Type = nil
    _ = rhs
    function() {
        let check = n.check
        if (check != nil) and check.conf.trace {
            check.trace(n.obj_field.object.pos_field, "-- Named.expandRHS %s", n)
            check.indent += 1
            defer function() {
                check.indent -= 1
                check.trace(n.obj_field.object.pos_field, "=> %s (rhs = %s)", n, rhs)
            }()
        }
        assert(not n.state_has(UNPACKED))
        assert(n.inst.orig.state_has(LAZY_LOADED | UNPACKED))
        if n.inst.ctxt == nil {
            n.inst.ctxt = new_context()
        }
        let mutable ctxt = n.inst.ctxt
        let orig = n.inst.orig
        let targs = n.inst.targs
        let tpars = orig.tparams
        if targs.len() != tpars.len() {
            rhs = typ[INVALID]
            return
        }
        let h = ctxt.instance_hash(orig, targs.list())
        let u = ctxt.update(h, orig, targs.list(), n)
        assert(n == u)
        let m = make_subst_map(tpars.list(), targs.list())
        if check != nil {
            ctxt = check.context()
        }
        rhs = check.subst(n.obj_field.object.pos_field, orig.rhs(), m, n, ctxt)
        {
            let (mutable iface, _) = try_as<&Interface>(rhs)
            if iface != nil {
                {
                    let (methods, copied) = replace_recv_type(iface.methods, orig, n)
                    if copied {
                        if iface == orig.rhs() {
                            assert(iface.complete)
                            let crafted = check.new_interface()
                            crafted.complete = true
                            crafted.implicit = false
                            crafted.embeddeds = iface.embeddeds
                            iface = crafted
                        }
                        iface.methods = methods
                        iface.tset = nil
                        if check == nil {
                            iface.type_set()
                        }
                        rhs = iface
                        return
                    }
                }
            }
        }
        rhs = rhs
        return
    }()
    return rhs
}

//x:linkname safe_underlying cmd/compile/internal/types2.safeUnderlying
// safeUnderlying returns the underlying type of typ without expanding
// instances, to avoid infinite recursion.
//
// TODO(rfindley): eliminate this function or give it a better name.
function safe_underlying(typ_inner: Type) -> Type {
    {
        let t = as_named(typ_inner)
        if t != nil {
            return t.underlying_field
        }
    }
    return typ_inner.underlying()
}
