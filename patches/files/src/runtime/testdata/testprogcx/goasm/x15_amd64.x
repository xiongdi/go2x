// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package goasm contains Go assembly functions used by testprogcx because
// packages using cx can't also contain Go assembly.

module goasm

// ReadX15 returns the lower 64-bits of X15.
extern export function readx15() -> uint64
