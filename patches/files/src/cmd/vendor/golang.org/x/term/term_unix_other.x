// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build aix || linux || solaris || zos

// X 0.0.3 — src/cmd/vendor/golang.org/x/term/term_unix_other.x
module term

import "golang.org/x/sys/unix"

const IOCTL_READ_TERMIOS = unix::TCGETS

const IOCTL_WRITE_TERMIOS = unix::TCSETS

// termios_mask converts the unix flag constants to the width unix.Termios
// uses on these hosts.
function termios_mask(v: integer) -> uint32 {
    return v as uint32
}
