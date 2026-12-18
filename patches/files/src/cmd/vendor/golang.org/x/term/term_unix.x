// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build aix || darwin || dragonfly || freebsd || linux || netbsd || openbsd || solaris || zos

// X 0.0.3 — src/cmd/vendor/golang.org/x/term/term_unix.x
module term

import "golang.org/x/sys/unix"

struct State_inner {
    termios: unix::Termios,
}

function is_terminal_inner(fd: integer) -> boolean {
    let (_, err) = unix::ioctl_get_termios(fd, IOCTL_READ_TERMIOS)
    return err == nil
}

function make_raw_inner(fd: integer) -> (&State, Error) {
    let (mutable termios, err) = unix::ioctl_get_termios(fd, IOCTL_READ_TERMIOS)
    if err != nil {
        return (nil, err)
    }
    let mutable old_state = State { state: State_inner { termios: *termios } }
    termios.iflag &= ~termios_mask(unix::IGNBRK | unix::BRKINT | unix::PARMRK | unix::ISTRIP | unix::INLCR | unix::IGNCR | unix::ICRNL | unix::IXON)
    termios.oflag &= ~termios_mask(unix::OPOST)
    termios.lflag &= ~termios_mask(unix::ECHO | unix::ECHONL | unix::ICANON | unix::ISIG | unix::IEXTEN)
    termios.cflag &= ~termios_mask(unix::CSIZE | unix::PARENB)
    termios.cflag |= unix::CS8
    termios.cc[unix::VMIN] = 1
    termios.cc[unix::VTIME] = 0
    {
        let err = unix::ioctl_set_termios(fd, IOCTL_WRITE_TERMIOS, termios)
        if err != nil {
            return (nil, err)
        }
    }
    return (&old_state, nil)
}

function get_state_inner(fd: integer) -> (&State, Error) {
    let (termios, err) = unix::ioctl_get_termios(fd, IOCTL_READ_TERMIOS)
    if err != nil {
        return (nil, err)
    }
    return (&State { state: State_inner { termios: *termios } }, nil)
}

function restore_inner(fd: integer, mutable state: &State) -> Error {
    return unix::ioctl_set_termios(fd, IOCTL_WRITE_TERMIOS, &state.state.termios)
}

function get_size_inner(fd: integer) -> (integer, integer, Error) {
    let mutable err: Error = nil
    let (ws, _re_0_1) = unix::ioctl_get_winsize(fd, unix::TIOCGWINSZ)
    err = _re_0_1
    if err != nil {
        return (0, 0, err)
    }
    return (ws.col as integer, ws.row as integer, nil)
}

// PasswordReader is an io.Reader that reads from a specific file descriptor.
newtype PasswordReader = integer

export function (r: PasswordReader).read(buf: [byte]) -> (integer, Error) {
    return unix::read(r as integer, buf)
}

function read_password_inner(fd: integer) -> ([byte], Error) {
    let (termios, err) = unix::ioctl_get_termios(fd, IOCTL_READ_TERMIOS)
    if err != nil {
        return (nil, err)
    }
    let mutable new_state = *termios
    new_state.lflag &= ~termios_mask(unix::ECHO)
    new_state.lflag |= unix::ICANON | unix::ISIG
    new_state.iflag |= unix::ICRNL
    {
        let err = unix::ioctl_set_termios(fd, IOCTL_WRITE_TERMIOS, &new_state)
        if err != nil {
            return (nil, err)
        }
    }
    defer unix::ioctl_set_termios(fd, IOCTL_WRITE_TERMIOS, termios)
    return read_password_line(fd as PasswordReader)
}
