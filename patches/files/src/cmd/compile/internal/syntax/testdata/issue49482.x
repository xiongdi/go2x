// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

// these need a comma to disambiguate
struct _<P: &T,> {}
struct _<P: &T, _: any> {}
struct _<P: (&T),> {}
struct _<P: (&T), _: any> {}
struct _<P: (T),> {}
struct _<P: (T), _: any> {}

// these parse as name followed by type
struct _<P: &struct {}> {}
struct _<P: (&struct {})> {}
struct _<P: ([integer])> {}

// array declarations
newtype _ = [struct {}; P(T)]
newtype _ = [struct {}; P((T))]
newtype _ = [struct {}; P * *T] // this could be a name followed by a type but it makes the rules more complicated
newtype _ = [struct {}; P * T]
newtype _ = [struct {}; P(*T)]
newtype _ = [struct {}; P(**T)]
newtype _ = [struct {}; P * T - T]
newtype _ = [struct {}; P*T-T /* ERROR unexpected comma */ ,]
newtype _ = [struct {}; 10 /* ERROR unexpected comma */ ,]
