// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Windows system calls.

// X 0.0.3 — src/syscall/syscall_windows.x
module syscall

import errors as errorspkg
import internal.asan
import internal.bytealg
import internal.msan
import internal.oserror
import internal.race
import internal.strconv
import sync
import unsafe

export newtype Handle = uintptr

export const INVALID_HANDLE = ~(0 as Handle)

//x:linkname string_to_utf16 syscall.StringToUTF16
// string_to_utf16 returns the UTF-16 encoding of the UTF-8 string s,
// with a terminating NUL added. If s contains a NUL byte this
// function panics instead of returning an error.
// Deprecated: Use `utf16_from_string` instead.
export function string_to_utf16(s: string) -> [uint16] {
    let (a, err) = utf16_from_string(s)
    if err != nil {
        panic("syscall: string with NUL passed to StringToUTF16")
    }
    return a
}

//x:linkname utf16_from_string syscall.UTF16FromString
// utf16_from_string returns the UTF-16 encoding of the UTF-8 string
// s, with a terminating NUL added. If s contains a NUL byte at any
// location, it returns (nil, `EINVAL`). Unpaired surrogates
// are encoded using WTF-8.
export function utf16_from_string(s: string) -> ([uint16], Error) {
    if bytealg::index_byte_string(s, 0) != -1 {
        return (nil, EINVAL)
    }
    let mutable buf = ([uint16])::with_capacity(s.length() + 1)
    buf = encode_wtf16(s, buf)
    return (buf.appending(0), nil)
}

//x:linkname utf16_to_string syscall.UTF16ToString
// utf16_to_string returns the UTF-8 encoding of the UTF-16 sequence s,
// with a terminating NUL removed. Unpaired surrogates are decoded
// using WTF-8 instead of UTF-8 encoding.
export function utf16_to_string(mutable s: [uint16]) -> string {
    let mutable max_len = 0
    for (i, v) in s {
        if v == 0 {
            s = s[0..<i]
            break
        }
        when {
            v <= RUNE1_MAX => {
                max_len += 1
            }
            v <= RUNE2_MAX => {
                max_len += 2
            }
            _ => {
                max_len += 3
            }
        }
    }
    let buf = decode_wtf16(s, ([byte])::with_capacity(max_len))
    return unsafe::string(unsafe::slice_data(buf), buf.length())
}

//x:linkname utf16_ptr_to_string syscall.utf16PtrToString
// utf16_ptr_to_string is like UTF16ToString, but takes *uint16
// as a parameter instead of []uint16.
function utf16_ptr_to_string(p: &uint16) -> string {
    if p == nil {
        return ""
    }
    let mutable end = p as unsafe::Pointer
    let mutable n = 0
    while *(end as &uint16) != 0 {
        end = ((end as uintptr) + unsafe::sizeof(*p)) as unsafe::Pointer
        n += 1
    }
    return utf16_to_string(unsafe::slice(p, n))
}

//x:linkname string_to_utf16_ptr syscall.StringToUTF16Ptr
// string_to_utf16_ptr returns pointer to the UTF-16 encoding of
// the UTF-8 string s, with a terminating NUL added. If s
// contains a NUL byte this function panics instead of
// returning an error.
// Deprecated: Use `utf16_ptr_from_string` instead.
export function string_to_utf16_ptr(s: string) -> &uint16 {
    return &string_to_utf16(s)[0]
}

//x:linkname utf16_ptr_from_string syscall.UTF16PtrFromString
// utf16_ptr_from_string returns pointer to the UTF-16 encoding of
// the UTF-8 string s, with a terminating NUL added. If s
// contains a NUL byte at any location, it returns (nil, EINVAL).
// Unpaired surrogates are encoded using WTF-8.
export function utf16_ptr_from_string(s: string) -> (&uint16, Error) {
    let (mutable a, err) = utf16_from_string(s)
    if err != nil {
        return (nil, err)
    }
    return (&a[0], nil)
}

// Errno is the Windows error number.
// Errno values can be tested against error values using `errorspkg::is`.
// For example:
// _, _, err := syscall.Syscall(...)
// if errors.Is(err, fs.ErrNotExist) ...
export newtype Errno = uintptr

function langid(pri: uint16, sub: uint16) -> uint32 {
    return ((sub as uint32) << 10) | (pri as uint32)
}

//x:linkname format_message syscall.FormatMessage
// format_message is deprecated (msgsrc should be uintptr, not uint32, but can
// not be changed due to the Go 1 compatibility guarantee).
// Deprecated: Use FormatMessage from golang.org/x/sys/windows instead.
export function format_message(flags: uint32, msgsrc: uint32, msgid: uint32, langid: uint32, buf: [uint16], args: &byte) -> (uint32, Error) {
    return format_message_inner(flags, msgsrc as uintptr, msgid, langid, buf, args)
}

//x:linkname errno_error_cache syscall.errnoErrorCache
let mutable errno_error_cache: sync::Map

export function (e: Errno).error() -> string {
    let idx = (e - APPLICATION_ERROR) as integer
    if 0 <= idx and idx < errors.length() {
        return errors[idx]
    }
    let mutable cache = false
    when e is {
        ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND => {
            {
                let (cached, ok) = errno_error_cache.load(e)
                if ok {
                    return assert_as<string>(cached)
                }
            }
            cache = true
        }
    }
    let result = e.error_inner()
    if cache {
        errno_error_cache.store(e, result)
    }
    return result
}

function (e: Errno).error_inner() -> string {
    let flags: uint32 = FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_ARGUMENT_ARRAY | FORMAT_MESSAGE_IGNORE_INSERTS
    let b = ([uint16])::with_length(300)
    let (mutable n, mutable err) = format_message_inner(flags, 0, e as uint32, langid(LANG_ENGLISH, SUBLANG_ENGLISH_US), b, nil)
    if err != nil {
        (n, err) = format_message_inner(flags, 0, e as uint32, 0, b, nil)
        if err != nil {
            return "winapi error #" + strconv::itoa(e as integer)
        }
    }
    while n > 0 and (b[n - 1] == '\n' or b[n - 1] == '\r') {
        n -= 1
    }
    return utf16_to_string(b[..<n])
}

const ERROR_NOT_ENOUGH_MEMORY = 8 as Errno

const ERROR_NOT_SUPPORTED = 50 as Errno

const ERROR_BAD_NETPATH = 53 as Errno

const ERROR_CALL_NOT_IMPLEMENTED = 120 as Errno

export function (e: Errno).is(target: Error) -> boolean {
    when target is {
        oserror::err_permission => {
            return e == ERROR_ACCESS_DENIED or e == EACCES or e == EPERM or e == WSAEACCES
        }
        oserror::err_exist => {
            return e == ERROR_ALREADY_EXISTS or e == ERROR_DIR_NOT_EMPTY or e == ERROR_FILE_EXISTS or e == EEXIST or e == ENOTEMPTY
        }
        oserror::err_not_exist => {
            return e == ERROR_FILE_NOT_FOUND or e == ERROR_BAD_NETPATH or e == ERROR_PATH_NOT_FOUND or e == ENOENT
        }
        errorspkg::err_unsupported => {
            return e == ERROR_NOT_SUPPORTED or e == ERROR_CALL_NOT_IMPLEMENTED or e == ENOSYS or e == ENOTSUP or e == EOPNOTSUPP or e == EWINDOWS
        }
    }
    return false
}

export function (e: Errno).temporary() -> boolean {
    return e == EINTR or e == EMFILE or e.timeout()
}

export function (e: Errno).timeout() -> boolean {
    return e == EAGAIN or e == EWOULDBLOCK or e == ETIMEDOUT
}

//x:linkname compile_callback syscall.compileCallback
// Implemented in runtime/syscall_windows.go.
extern function compile_callback(fn: any, cleanstack: boolean) -> uintptr

//x:linkname new_callback syscall.NewCallback
// new_callback converts a Go function to a function pointer conforming to the stdcall calling convention.
// This is useful when interoperating with Windows code requiring callbacks.
// The argument is expected to be a function with one uintptr-sized result. The function must not have arguments with size larger than the size of uintptr.
// Only a limited number of callbacks may be created in a single Go process, and any memory allocated
// for these callbacks is never released.
// Between NewCallback and NewCallbackCDecl, at least 1024 callbacks can always be created.
export function new_callback(fn: any) -> uintptr {
    return compile_callback(fn, true)
}

//x:linkname new_callback_c_decl syscall.NewCallbackCDecl
// new_callback_c_decl converts a Go function to a function pointer conforming to the cdecl calling convention.
// This is useful when interoperating with Windows code requiring callbacks.
// The argument is expected to be a function with one uintptr-sized result. The function must not have arguments with size larger than the size of uintptr.
// Only a limited number of callbacks may be created in a single Go process, and any memory allocated
// for these callbacks is never released.
// Between NewCallback and NewCallbackCDecl, at least 1024 callbacks can always be created.
export function new_callback_c_decl(fn: any) -> uintptr {
    return compile_callback(fn, false)
}

//x:linkname make_inherit_sa syscall.makeInheritSa
function make_inherit_sa() -> &SecurityAttributes {
    let mutable sa = SecurityAttributes {}
    sa.length = unsafe::sizeof(sa) as uint32
    sa.inherit_handle = 1
    return &sa
}

//x:linkname open syscall.Open
export function open(name: string, flag: integer, perm: uint32) -> (Handle, Error) {
    let mutable err: Error = nil
    if name.length() == 0 {
        return (INVALID_HANDLE, ERROR_FILE_NOT_FOUND)
    }
    let (namep, _re_0_1) = utf16_ptr_from_string(name)
    err = _re_0_1
    if err != nil {
        return (INVALID_HANDLE, err)
    }
    let access_flags = flag & (O_RDONLY | O_WRONLY | O_RDWR)
    let mutable access: uint32 = 0
    when access_flags is {
        O_RDONLY => {
            access = GENERIC_READ
        }
        O_WRONLY => {
            access = GENERIC_WRITE
        }
        O_RDWR => {
            access = GENERIC_READ | GENERIC_WRITE
        }
    }
    if flag & O_CREAT != 0 {
        access |= GENERIC_WRITE
    }
    if flag & O_APPEND != 0 {
        if flag & O_TRUNC == 0 {
            access &= ~(GENERIC_WRITE as uint32)
        }
        access |= FILE_APPEND_DATA | FILE_WRITE_ATTRIBUTES | FILE_WRITE_EA | STANDARD_RIGHTS_WRITE | SYNCHRONIZE
    }
    let sharemode = (FILE_SHARE_READ | FILE_SHARE_WRITE) as uint32
    let mutable sa: &SecurityAttributes = nil
    if flag & O_CLOEXEC == 0 {
        sa = make_inherit_sa()
    }
    let mutable attrs: uint32 = FILE_ATTRIBUTE_NORMAL
    if perm & S_IWRITE == 0 {
        attrs = FILE_ATTRIBUTE_READONLY
    }
    {
        let file_flags = (flag as uint32) & FILE_FLAGS_MASK
        if file_flags & ~(VALID_FILE_FLAGS_MASK as uint32) == 0 {
            attrs |= file_flags
        } else {
            return (INVALID_HANDLE, oserror::err_invalid)
        }
    }
    when access_flags is {
        O_WRONLY, O_RDWR => {
        }
        _ => {
            attrs |= FILE_FLAG_BACKUP_SEMANTICS
        }
    }
    if flag & O_SYNC != 0 {
        attrs |= FILE_FLAG_WRITE_THROUGH
    }
    let mutable createmode: uint32 = 0
    when {
        flag & (O_CREAT | O_EXCL) == (O_CREAT | O_EXCL) => {
            createmode = CREATE_NEW
            attrs |= FILE_FLAG_OPEN_REPARSE_POINT
        }
        flag & O_CREAT == O_CREAT => {
            createmode = OPEN_ALWAYS
        }
        _ => {
            createmode = OPEN_EXISTING
        }
    }
    let (h, _re_1_1) = create_file_inner(namep, access, sharemode, sa, createmode, attrs, 0)
    err = _re_1_1
    if h == INVALID_HANDLE {
        if err == ERROR_ACCESS_DENIED and attrs & FILE_FLAG_BACKUP_SEMANTICS == 0 {
            let (fa, e1) = get_file_attributes(namep)
            if e1 == nil and fa & FILE_ATTRIBUTE_DIRECTORY != 0 {
                err = EISDIR
            }
        }
        return (h, err)
    }
    if flag & O_DIRECTORY_inner != 0 {
        let mutable fi = ByHandleFileInformation {}
        {
            let err = get_file_information_by_handle(h, &fi)
            if err != nil {
                close_handle(h)
                return (INVALID_HANDLE, err)
            }
        }
        if fi.file_attributes & FILE_ATTRIBUTE_DIRECTORY == 0 {
            close_handle(h)
            return (INVALID_HANDLE, ENOTDIR)
        }
    }
    if flag & O_TRUNC == O_TRUNC and (createmode == OPEN_EXISTING or (createmode == OPEN_ALWAYS and err == ERROR_ALREADY_EXISTS)) {
        err = ftruncate(h, 0)
        if err == ERROR_INVALID_PARAMETER {
            {
                let (t, err1) = get_file_type(h)
                if err1 == nil and (t == FILE_TYPE_PIPE or t == FILE_TYPE_CHAR) {
                    err = nil
                }
            }
        }
        if err != nil {
            close_handle(h)
            return (INVALID_HANDLE, err)
        }
    }
    return (h, nil)
}

//x:linkname read syscall.Read
export function read(fd: Handle, p: [byte]) -> (integer, Error) {
    let mutable done: uint32 = 0
    let e = read_file(fd, p, &done, nil)
    if e != nil {
        if e == ERROR_BROKEN_PIPE {
            return (0, nil)
        }
        return (0, e)
    }
    return (done as integer, nil)
}

//x:linkname write syscall.Write
export function write(fd: Handle, p: [byte]) -> (integer, Error) {
    let mutable done: uint32 = 0
    let e = write_file(fd, p, &done, nil)
    if e != nil {
        return (0, e)
    }
    return (done as integer, nil)
}

//x:linkname read_file syscall.ReadFile
export function read_file(fd: Handle, mutable p: [byte], done: &uint32, overlapped: &Overlapped) -> Error {
    let err = read_file_inner(fd, p, done, overlapped)
    if race::ENABLED {
        if *done > 0 {
            race::write_range((&p[0]) as unsafe::Pointer, (*done) as integer)
        }
        race::acquire((&io_sync) as unsafe::Pointer)
    }
    if msan::ENABLED and *done > 0 {
        msan::write((&p[0]) as unsafe::Pointer, (*done) as uintptr)
    }
    if asan::ENABLED and *done > 0 {
        asan::write((&p[0]) as unsafe::Pointer, (*done) as uintptr)
    }
    return err
}

//x:linkname write_file syscall.WriteFile
export function write_file(fd: Handle, mutable p: [byte], done: &uint32, overlapped: &Overlapped) -> Error {
    if race::ENABLED {
        race::release_merge((&io_sync) as unsafe::Pointer)
    }
    let err = write_file_inner(fd, p, done, overlapped)
    if race::ENABLED and *done > 0 {
        race::read_range((&p[0]) as unsafe::Pointer, (*done) as integer)
    }
    if msan::ENABLED and *done > 0 {
        msan::read((&p[0]) as unsafe::Pointer, (*done) as uintptr)
    }
    if asan::ENABLED and *done > 0 {
        asan::read((&p[0]) as unsafe::Pointer, (*done) as uintptr)
    }
    return err
}

//x:linkname io_sync syscall.ioSync
let mutable io_sync: int64

//x:linkname proc_set_file_pointer_ex syscall.procSetFilePointerEx
let mutable proc_set_file_pointer_ex = modkernel32.new_proc("SetFilePointerEx")

const PTR_SIZE = unsafe::sizeof(0 as uintptr)

//x:linkname set_file_pointer_ex syscall.setFilePointerEx
// set_file_pointer_ex calls SetFilePointerEx.
// See https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-setfilepointerex
function set_file_pointer_ex(handle: Handle, dist_to_move: int64, new_file_pointer: &int64, whence: uint32) -> Error {
    let mutable e1: Errno = 0
    if unsafe::sizeof(0 as uintptr) == 8 {
        (_, _, e1) = syscall6(proc_set_file_pointer_ex.addr(), 4, handle as uintptr, dist_to_move as uintptr, new_file_pointer as unsafe::Pointer as uintptr, whence as uintptr, 0, 0)
    } else {
        (_, _, e1) = syscall6(proc_set_file_pointer_ex.addr(), 5, handle as uintptr, dist_to_move as uintptr, (dist_to_move >> 32) as uintptr, new_file_pointer as unsafe::Pointer as uintptr, whence as uintptr, 0)
    }
    if e1 != 0 {
        return errno_err(e1)
    }
    return nil
}

//x:linkname seek syscall.Seek
export function seek(fd: Handle, offset: int64, whence: integer) -> (int64, Error) {
    let mutable newoffset: int64 = 0
    let mutable err: Error = nil
    let mutable w: uint32 = 0
    when whence is {
        0 => {
            w = FILE_BEGIN
        }
        1 => {
            w = FILE_CURRENT
        }
        2 => {
            w = FILE_END
        }
    }
    err = set_file_pointer_ex(fd, offset, &newoffset, w)
    return (newoffset, err)
}

//x:linkname close syscall.Close
export function close(fd: Handle) -> Error {
    return close_handle(fd)
}

//x:linkname STDIN syscall.Stdin
export let mutable STDIN = get_std_handle_inner(STD_INPUT_HANDLE)

//x:linkname STDOUT syscall.Stdout
export let mutable STDOUT = get_std_handle_inner(STD_OUTPUT_HANDLE)

//x:linkname STDERR syscall.Stderr
export let mutable STDERR = get_std_handle_inner(STD_ERROR_HANDLE)

//x:linkname get_std_handle_inner syscall.getStdHandle
function get_std_handle_inner(h: integer) -> Handle {
    let (r, _) = get_std_handle(h)
    return r
}

export const IMPLEMENTS_GETWD = true

//x:linkname getwd syscall.Getwd
export function getwd() -> (string, Error) {
    let mutable b = ([uint16])::with_length(300)
    loop {
        let (n, e) = get_current_directory(b.length() as uint32, &b[0])
        if e != nil {
            return ("", e)
        }
        if n as integer <= b.length() {
            return (utf16_to_string(b[..<n]), nil)
        }
        b = ([uint16])::with_length(n)
    }
}

//x:linkname chdir syscall.Chdir
export function chdir(path: string) -> Error {
    let mutable err: Error = nil
    let (pathp, _re_2_1) = utf16_ptr_from_string(path)
    err = _re_2_1
    if err != nil {
        return err
    }
    return set_current_directory(pathp)
}

//x:linkname mkdir syscall.Mkdir
export function mkdir(path: string, mode: uint32) -> Error {
    let mutable err: Error = nil
    let (pathp, _re_3_1) = utf16_ptr_from_string(path)
    err = _re_3_1
    if err != nil {
        return err
    }
    return create_directory(pathp, nil)
}

//x:linkname rmdir syscall.Rmdir
export function rmdir(path: string) -> Error {
    let mutable err: Error = nil
    let (pathp, _re_4_1) = utf16_ptr_from_string(path)
    err = _re_4_1
    if err != nil {
        return err
    }
    return remove_directory(pathp)
}

//x:linkname unlink syscall.Unlink
export function unlink(path: string) -> Error {
    let mutable err: Error = nil
    let (pathp, _re_5_1) = utf16_ptr_from_string(path)
    err = _re_5_1
    if err != nil {
        return err
    }
    return delete_file(pathp)
}

//x:linkname rename syscall.Rename
export function rename(oldpath: string, newpath: string) -> Error {
    let mutable err: Error = nil
    let (from, _re_6_1) = utf16_ptr_from_string(oldpath)
    err = _re_6_1
    if err != nil {
        return err
    }
    let (to, _re_7_1) = utf16_ptr_from_string(newpath)
    err = _re_7_1
    if err != nil {
        return err
    }
    return move_file(from, to)
}

//x:linkname computer_name syscall.ComputerName
export function computer_name() -> (string, Error) {
    let mutable n: uint32 = MAX_COMPUTERNAME_LENGTH + 1
    let mutable b = ([uint16])::with_length(n)
    let e = get_computer_name(&b[0], &n)
    if e != nil {
        return ("", e)
    }
    return (utf16_to_string(b[..<n]), nil)
}

//x:linkname ftruncate syscall.Ftruncate
export function ftruncate(fd: Handle, length: int64) -> Error {
    struct FILE_END_OF_FILE_INFO {
        export end_of_file: int64,
    }
    const FILE_END_OF_FILE_INFO_1 = 6
    let mutable info = FILE_END_OF_FILE_INFO {}
    info.end_of_file = length
    return set_file_information_by_handle(fd, FILE_END_OF_FILE_INFO_1, (&info) as unsafe::Pointer, unsafe::sizeof(info) as uint32)
}

//x:linkname gettimeofday syscall.Gettimeofday
export function gettimeofday(mutable tv: &Timeval) -> Error {
    let mutable ft = Filetime {}
    get_system_time_as_file_time(&ft)
    *tv = nsec_to_timeval(ft.nanoseconds())
    return nil
}

//x:linkname pipe syscall.Pipe
export function pipe(mutable p: [Handle]) -> Error {
    if p.length() != 2 {
        return EINVAL
    }
    let mutable r: Handle = 0
    let mutable w: Handle = 0
    let e = create_pipe(&r, &w, make_inherit_sa(), 0)
    if e != nil {
        return e
    }
    p[0] = r
    p[1] = w
    return nil
}

//x:linkname utimes syscall.Utimes
export function utimes(path: string, mutable tv: [Timeval]) -> Error {
    if tv.length() != 2 {
        return EINVAL
    }
    let (pathp, mutable e) = utf16_ptr_from_string(path)
    if e != nil {
        return e
    }
    let (h, _re_8_1) = create_file(pathp, FILE_WRITE_ATTRIBUTES, FILE_SHARE_WRITE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0)
    e = _re_8_1
    if e != nil {
        return e
    }
    defer close(h)
    let mutable a = Filetime {}
    let mutable w = Filetime {}
    if tv[0].nanoseconds() != 0 {
        a = nsec_to_filetime(tv[0].nanoseconds())
    }
    if tv[1].nanoseconds() != 0 {
        w = nsec_to_filetime(tv[1].nanoseconds())
    }
    return set_file_time(h, nil, &a, &w)
}

// This matches the value in os/file_windows.go.
const UTIME_OMIT = -1

//x:linkname utimes_nano syscall.UtimesNano
export function utimes_nano(path: string, ts: [Timespec]) -> Error {
    if ts.length() != 2 {
        return EINVAL
    }
    let (pathp, mutable e) = utf16_ptr_from_string(path)
    if e != nil {
        return e
    }
    let (h, _re_9_1) = create_file(pathp, FILE_WRITE_ATTRIBUTES, FILE_SHARE_WRITE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0)
    e = _re_9_1
    if e != nil {
        return e
    }
    defer close(h)
    let mutable a = Filetime {}
    let mutable w = Filetime {}
    if ts[0].nsec != UTIME_OMIT {
        a = nsec_to_filetime(timespec_to_nsec(ts[0]))
    }
    if ts[1].nsec != UTIME_OMIT {
        w = nsec_to_filetime(timespec_to_nsec(ts[1]))
    }
    return set_file_time(h, nil, &a, &w)
}

//x:linkname fsync syscall.Fsync
export function fsync(fd: Handle) -> Error {
    return flush_file_buffers(fd)
}

//x:linkname chmod syscall.Chmod
export function chmod(path: string, mode: uint32) -> Error {
    let (p, mutable e) = utf16_ptr_from_string(path)
    if e != nil {
        return e
    }
    let (mutable attrs, _re_10_1) = get_file_attributes(p)
    e = _re_10_1
    if e != nil {
        return e
    }
    if mode & S_IWRITE != 0 {
        attrs &= ~(FILE_ATTRIBUTE_READONLY as uint32)
    } else {
        attrs |= FILE_ATTRIBUTE_READONLY
    }
    return set_file_attributes(p, attrs)
}

//x:linkname load_cancel_io_ex syscall.LoadCancelIoEx
export function load_cancel_io_ex() -> Error {
    return proc_cancel_io_ex.find()
}

//x:linkname load_set_file_completion_notification_modes syscall.LoadSetFileCompletionNotificationModes
export function load_set_file_completion_notification_modes() -> Error {
    return proc_set_file_completion_notification_modes.find()
}

const SOCKET_ERROR = (~(0 as uint32)) as uintptr

//x:linkname socket_disable_i_pv6 syscall.SocketDisableIPv6
// For testing: clients can set this flag to force
// creation of IPv6 sockets to return `EAFNOSUPPORT`.
export let mutable socket_disable_i_pv6: boolean

export struct RawSockaddrInet4 {
    export family: uint16,
    export port: uint16,
    export addr: [byte; 4],
    export zero: [uint8; 8],
}

export struct RawSockaddrInet6 {
    export family: uint16,
    export port: uint16,
    export flowinfo: uint32,
    export addr: [byte; 16],
    export scope_id: uint32,
}

export struct RawSockaddr {
    export family: uint16,
    export data: [int8; 14],
}

export struct RawSockaddrAny {
    export addr: RawSockaddr,
    export pad: [int8; 100],
}

export interface Sockaddr {
    private function sockaddr() -> (unsafe::Pointer, int32, Error)
}

export struct SockaddrInet4 {
    export port: integer,
    export addr: [byte; 4],
    raw: RawSockaddrInet4,
}

function (mutable sa: &SockaddrInet4).sockaddr() -> (unsafe::Pointer, int32, Error) {
    if sa.port < 0 or sa.port > 0xFFFF {
        return (nil, 0, EINVAL)
    }
    sa.raw.family = AF_INET
    let mutable p = (&sa.raw.port) as unsafe::Pointer as &[byte; 2]
    p[0] = (sa.port >> 8) as byte
    p[1] = sa.port as byte
    sa.raw.addr = sa.addr
    return ((&sa.raw) as unsafe::Pointer, unsafe::sizeof(sa.raw) as int32, nil)
}

export struct SockaddrInet6 {
    export port: integer,
    export zone_id: uint32,
    export addr: [byte; 16],
    raw: RawSockaddrInet6,
}

function (mutable sa: &SockaddrInet6).sockaddr() -> (unsafe::Pointer, int32, Error) {
    if sa.port < 0 or sa.port > 0xFFFF {
        return (nil, 0, EINVAL)
    }
    sa.raw.family = AF_INET6
    let mutable p = (&sa.raw.port) as unsafe::Pointer as &[byte; 2]
    p[0] = (sa.port >> 8) as byte
    p[1] = sa.port as byte
    sa.raw.scope_id = sa.zone_id
    sa.raw.addr = sa.addr
    return ((&sa.raw) as unsafe::Pointer, unsafe::sizeof(sa.raw) as int32, nil)
}

export struct RawSockaddrUnix {
    export family: uint16,
    export path: [int8; UNIX_PATH_MAX],
}

export struct SockaddrUnix {
    export name: string,
    raw: RawSockaddrUnix,
}

function (mutable sa: &SockaddrUnix).sockaddr() -> (unsafe::Pointer, int32, Error) {
    let name = sa.name
    let n = name.length()
    if n > sa.raw.path.length() {
        return (nil, 0, EINVAL)
    }
    let is_abstract = n > 0 and (name[0] == '@' or name[0] == '\x00')
    if n == sa.raw.path.length() and not is_abstract {
        return (nil, 0, EINVAL)
    }
    sa.raw.family = AF_UNIX
    {
        let mutable i = 0
        while i < n {
            sa.raw.path[i] = name[i] as int8
            i += 1
        }
    }
    let mutable sl = (2 + n) as int32
    if is_abstract {
        sa.raw.path[0] = 0
    } else if n > 0 {
        sl += 1
    }
    return ((&sa.raw) as unsafe::Pointer, sl, nil)
}

export function (rsa: &RawSockaddrAny).sockaddr() -> (Sockaddr, Error) {
    when rsa.addr.family is {
        AF_UNIX => {
            let mutable pp = rsa as unsafe::Pointer as &RawSockaddrUnix
            let mutable sa = &SockaddrUnix {}
            if pp.path[0] == 0 {
                pp.path[0] = '@'
            }
            let mutable n = 0
            while n < pp.path.length() and pp.path[n] != 0 {
                n += 1
            }
            sa.name = unsafe::slice((&pp.path[0]) as unsafe::Pointer as &byte, n) as string
            return (sa, nil)
        }
        AF_INET => {
            let mutable pp = rsa as unsafe::Pointer as &RawSockaddrInet4
            let mutable sa = &SockaddrInet4 {}
            let p = (&pp.port) as unsafe::Pointer as &[byte; 2]
            sa.port = ((p[0] as integer) << 8) + (p[1] as integer)
            sa.addr = pp.addr
            return (sa, nil)
        }
        AF_INET6 => {
            let mutable pp = rsa as unsafe::Pointer as &RawSockaddrInet6
            let mutable sa = &SockaddrInet6 {}
            let p = (&pp.port) as unsafe::Pointer as &[byte; 2]
            sa.port = ((p[0] as integer) << 8) + (p[1] as integer)
            sa.zone_id = pp.scope_id
            sa.addr = pp.addr
            return (sa, nil)
        }
    }
    return (nil, EAFNOSUPPORT)
}

//x:linkname socket syscall.Socket
export function socket(domain: integer, typ: integer, proto: integer) -> (Handle, Error) {
    if domain == AF_INET6 and socket_disable_i_pv6 {
        return (INVALID_HANDLE, EAFNOSUPPORT)
    }
    return socket_inner(domain as int32, typ as int32, proto as int32)
}

//x:linkname setsockopt_int syscall.SetsockoptInt
export function setsockopt_int(fd: Handle, level: integer, opt: integer, value: integer) -> Error {
    let mutable v = value as int32
    return setsockopt_inner(fd, level as int32, opt as int32, (&v) as unsafe::Pointer as &byte, unsafe::sizeof(v) as int32)
}

//x:linkname bind syscall.Bind
export function bind(fd: Handle, sa: Sockaddr) -> Error {
    let mutable err: Error = nil
    let (ptr, n, _re_11_2) = sa.sockaddr()
    err = _re_11_2
    if err != nil {
        return err
    }
    return bind_inner(fd, ptr, n)
}

//x:linkname connect syscall.Connect
export function connect(fd: Handle, sa: Sockaddr) -> Error {
    let mutable err: Error = nil
    let (ptr, n, _re_12_2) = sa.sockaddr()
    err = _re_12_2
    if err != nil {
        return err
    }
    return connect_inner(fd, ptr, n)
}

//x:linkname getsockname syscall.Getsockname
export function getsockname(fd: Handle) -> (Sockaddr, Error) {
    let sa: Sockaddr = nil
    let mutable err: Error = nil
    let mutable rsa = RawSockaddrAny {}
    let mutable l = unsafe::sizeof(rsa) as int32
    {
        err = getsockname_inner(fd, &rsa, &l)
        if err != nil {
            return (sa, err)
        }
    }
    return rsa.sockaddr()
}

//x:linkname getpeername syscall.Getpeername
export function getpeername(fd: Handle) -> (Sockaddr, Error) {
    let sa: Sockaddr = nil
    let mutable err: Error = nil
    let mutable rsa = RawSockaddrAny {}
    let mutable l = unsafe::sizeof(rsa) as int32
    {
        err = getpeername_inner(fd, &rsa, &l)
        if err != nil {
            return (sa, err)
        }
    }
    return rsa.sockaddr()
}

//x:linkname listen syscall.Listen
export function listen(s: Handle, n: integer) -> Error {
    return listen_inner(s, n as int32)
}

//x:linkname shutdown syscall.Shutdown
export function shutdown(fd: Handle, how: integer) -> Error {
    return shutdown_inner(fd, how as int32)
}

//x:linkname wsa_sendto syscall.WSASendto
export function wsa_sendto(s: Handle, bufs: &WSABuf, bufcnt: uint32, sent: &uint32, flags: uint32, to: Sockaddr, overlapped: &Overlapped, croutine: &byte) -> Error {
    let mutable err: Error = nil
    let mutable rsa: unsafe::Pointer = nil
    let mutable len: int32 = 0
    if to != nil {
        (rsa, len, err) = to.sockaddr()
        if err != nil {
            return err
        }
    }
    let (r1, _, e1) = syscall9(proc_wsa_send_to.addr(), 9, s as uintptr, bufs as unsafe::Pointer as uintptr, bufcnt as uintptr, sent as unsafe::Pointer as uintptr, flags as uintptr, rsa as unsafe::Pointer as uintptr, len as uintptr, overlapped as unsafe::Pointer as uintptr, croutine as unsafe::Pointer as uintptr)
    if r1 == SOCKET_ERROR {
        if e1 != 0 {
            err = errno_err(e1)
        } else {
            err = EINVAL
        }
    }
    return err
}

//x:linkname wsa_sendto_inet4 syscall.wsaSendtoInet4
function wsa_sendto_inet4(s: Handle, bufs: &WSABuf, bufcnt: uint32, sent: &uint32, flags: uint32, mutable to: &SockaddrInet4, overlapped: &Overlapped, croutine: &byte) -> Error {
    let mutable err: Error = nil
    let (rsa, len, _re_13_2) = to.sockaddr()
    err = _re_13_2
    if err != nil {
        return err
    }
    let (r1, _, e1) = syscall9(proc_wsa_send_to.addr(), 9, s as uintptr, bufs as unsafe::Pointer as uintptr, bufcnt as uintptr, sent as unsafe::Pointer as uintptr, flags as uintptr, rsa as unsafe::Pointer as uintptr, len as uintptr, overlapped as unsafe::Pointer as uintptr, croutine as unsafe::Pointer as uintptr)
    if r1 == SOCKET_ERROR {
        if e1 != 0 {
            err = errno_err(e1)
        } else {
            err = EINVAL
        }
    }
    return err
}

//x:linkname wsa_sendto_inet6 syscall.wsaSendtoInet6
function wsa_sendto_inet6(s: Handle, bufs: &WSABuf, bufcnt: uint32, sent: &uint32, flags: uint32, mutable to: &SockaddrInet6, overlapped: &Overlapped, croutine: &byte) -> Error {
    let mutable err: Error = nil
    let (rsa, len, _re_14_2) = to.sockaddr()
    err = _re_14_2
    if err != nil {
        return err
    }
    let (r1, _, e1) = syscall9(proc_wsa_send_to.addr(), 9, s as uintptr, bufs as unsafe::Pointer as uintptr, bufcnt as uintptr, sent as unsafe::Pointer as uintptr, flags as uintptr, rsa as unsafe::Pointer as uintptr, len as uintptr, overlapped as unsafe::Pointer as uintptr, croutine as unsafe::Pointer as uintptr)
    if r1 == SOCKET_ERROR {
        if e1 != 0 {
            err = errno_err(e1)
        } else {
            err = EINVAL
        }
    }
    return err
}

//x:linkname load_get_addr_info syscall.LoadGetAddrInfo
export function load_get_addr_info() -> Error {
    return proc_get_addr_info_w.find()
}

//x:linkname connect_ex_func syscall.connectExFunc
let mutable connect_ex_func: struct { once: sync::Once, addr: uintptr, err: Error }

//x:linkname load_connect_ex syscall.LoadConnectEx
export function load_connect_ex() -> Error {
    connect_ex_func.once.do(function() {
        let mutable s: Handle = 0
        (s, connect_ex_func.err) = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        if connect_ex_func.err != nil {
            return
        }
        defer close_handle(s)
        let mutable n: uint32 = 0
        connect_ex_func.err = wsa_ioctl(s, SIO_GET_EXTENSION_FUNCTION_POINTER, (&wsaid_connectex) as unsafe::Pointer as &byte, unsafe::sizeof(wsaid_connectex) as uint32, (&connect_ex_func.addr) as unsafe::Pointer as &byte, unsafe::sizeof(connect_ex_func.addr) as uint32, &n, nil, 0)
    })
    return connect_ex_func.err
}

//x:linkname connect_ex_inner syscall.connectEx
function connect_ex_inner(s: Handle, name: unsafe::Pointer, namelen: int32, send_buf: &byte, send_data_len: uint32, bytes_sent: &uint32, overlapped: &Overlapped) -> Error {
    let mutable err: Error = nil
    let (r1, _, e1) = syscall9(connect_ex_func.addr, 7, s as uintptr, name as uintptr, namelen as uintptr, send_buf as unsafe::Pointer as uintptr, send_data_len as uintptr, bytes_sent as unsafe::Pointer as uintptr, overlapped as unsafe::Pointer as uintptr, 0, 0)
    if r1 == 0 {
        if e1 != 0 {
            err = e1 as Error
        } else {
            err = EINVAL
        }
    }
    return err
}

//x:linkname connect_ex syscall.ConnectEx
export function connect_ex(fd: Handle, sa: Sockaddr, send_buf: &byte, send_data_len: uint32, bytes_sent: &uint32, overlapped: &Overlapped) -> Error {
    let mutable err = load_connect_ex()
    if err != nil {
        return errorspkg::new("failed to find ConnectEx: " + err.error())
    }
    let (ptr, n, _re_15_2) = sa.sockaddr()
    err = _re_15_2
    if err != nil {
        return err
    }
    return connect_ex_inner(fd, ptr, n, send_buf, send_data_len, bytes_sent, overlapped)
}

// Invented structures to support what package os expects.
export struct Rusage {
    export creation_time: Filetime,
    export exit_time: Filetime,
    export kernel_time: Filetime,
    export user_time: Filetime,
}

export struct WaitStatus {
    export exit_code: uint32,
}

export function (w: WaitStatus).exited() -> boolean {
    return true
}

export function (w: WaitStatus).exit_status() -> integer {
    return w.exit_code as integer
}

export function (w: WaitStatus).signal() -> Signal {
    return -1
}

export function (w: WaitStatus).core_dump() -> boolean {
    return false
}

export function (w: WaitStatus).stopped() -> boolean {
    return false
}

export function (w: WaitStatus).continued() -> boolean {
    return false
}

export function (w: WaitStatus).stop_signal() -> Signal {
    return -1
}

export function (w: WaitStatus).signaled() -> boolean {
    return false
}

export function (w: WaitStatus).trap_cause() -> integer {
    return -1
}

// Timespec is an invented structure on Windows, but here for
// consistency with the syscall package for other operating systems.
export struct Timespec {
    export sec: int64,
    export nsec: int64,
}

//x:linkname timespec_to_nsec syscall.TimespecToNsec
export function timespec_to_nsec(ts: Timespec) -> int64 {
    return (ts.sec as int64) * 1e9 + (ts.nsec as int64)
}

//x:linkname nsec_to_timespec syscall.NsecToTimespec
export function nsec_to_timespec(nsec: int64) -> Timespec {
    let mutable ts = Timespec {}
    ts.sec = nsec / 1e9
    ts.nsec = nsec % 1e9
    return ts
}

//x:linkname accept syscall.Accept
export function accept(fd: Handle) -> (Handle, Sockaddr, Error) {
    return (0, nil, EWINDOWS)
}

//x:linkname recvfrom syscall.Recvfrom
export function recvfrom(fd: Handle, p: [byte], flags: integer) -> (integer, Sockaddr, Error) {
    return (0, nil, EWINDOWS)
}

//x:linkname sendto syscall.Sendto
export function sendto(fd: Handle, p: [byte], flags: integer, to: Sockaddr) -> Error {
    return EWINDOWS
}

//x:linkname setsockopt_timeval syscall.SetsockoptTimeval
export function setsockopt_timeval(fd: Handle, level: integer, opt: integer, tv: &Timeval) -> Error {
    return EWINDOWS
}

export struct Linger {
    export onoff: int32,
    export linger: int32,
}

struct SysLinger {
    export onoff: uint16,
    export linger: uint16,
}

export struct IPMreq {
    export multiaddr: [byte; 4],
    export interface: [byte; 4],
}

export struct IPv6Mreq {
    export multiaddr: [byte; 16],
    export interface: uint32,
}

//x:linkname getsockopt_int syscall.GetsockoptInt
export function getsockopt_int(fd: Handle, level: integer, opt: integer) -> (integer, Error) {
    let mutable optval = 0 as int32
    let mutable optlen = unsafe::sizeof(optval) as int32
    let err = getsockopt_inner(fd, level as int32, opt as int32, (&optval) as unsafe::Pointer as &byte, &optlen)
    return (optval as integer, err)
}

//x:linkname setsockopt_linger syscall.SetsockoptLinger
export function setsockopt_linger(fd: Handle, level: integer, opt: integer, l: &Linger) -> Error {
    let mutable sys = SysLinger { onoff: l.onoff as uint16, linger: l.linger as uint16 }
    return setsockopt_inner(fd, level as int32, opt as int32, (&sys) as unsafe::Pointer as &byte, unsafe::sizeof(sys) as int32)
}

//x:linkname setsockopt_inet4_addr syscall.SetsockoptInet4Addr
export function setsockopt_inet4_addr(fd: Handle, level: integer, opt: integer, mutable value: [byte; 4]) -> Error {
    return setsockopt_inner(fd, level as int32, opt as int32, (&value[0]) as unsafe::Pointer as &byte, 4)
}

//x:linkname setsockopt_ip_mreq syscall.SetsockoptIPMreq
export function setsockopt_ip_mreq(fd: Handle, level: integer, opt: integer, mreq: &IPMreq) -> Error {
    return setsockopt_inner(fd, level as int32, opt as int32, mreq as unsafe::Pointer as &byte, unsafe::sizeof(*mreq) as int32)
}

//x:linkname setsockopt_i_pv6_mreq syscall.SetsockoptIPv6Mreq
export function setsockopt_i_pv6_mreq(fd: Handle, level: integer, opt: integer, mreq: &IPv6Mreq) -> Error {
    return setsockopt_inner(fd, level as int32, opt as int32, mreq as unsafe::Pointer as &byte, unsafe::sizeof(*mreq) as int32)
}

//x:linkname getpid syscall.Getpid
export function getpid() -> integer {
    return get_current_process_id() as integer
}

//x:linkname find_first_file syscall.FindFirstFile
export function find_first_file(name: &uint16, data: &Win32finddata) -> (Handle, Error) {
    let mutable handle: Handle = 0
    let mutable err: Error = nil
    let mutable data1 = Win32finddata1 {}
    (handle, err) = find_first_file1(name, &data1)
    if err == nil {
        copy_find_data(data, &data1)
    }
    return (handle, err)
}

//x:linkname find_next_file syscall.FindNextFile
export function find_next_file(handle: Handle, data: &Win32finddata) -> Error {
    let mutable err: Error = nil
    let mutable data1 = Win32finddata1 {}
    err = find_next_file1(handle, &data1)
    if err == nil {
        copy_find_data(data, &data1)
    }
    return err
}

//x:linkname get_process_entry syscall.getProcessEntry
function get_process_entry(pid: integer) -> (&ProcessEntry32, Error) {
    let (snapshot, mutable err) = create_toolhelp32_snapshot(TH32_CS_SNAPPROCESS, 0)
    if err != nil {
        return (nil, err)
    }
    defer close_handle(snapshot)
    let mutable proc_entry = ProcessEntry32 {}
    proc_entry.size = unsafe::sizeof(proc_entry) as uint32
    {
        err = process32_first(snapshot, &proc_entry)
        if err != nil {
            return (nil, err)
        }
    }
    loop {
        if proc_entry.process_id == pid as uint32 {
            return (&proc_entry, nil)
        }
        err = process32_next(snapshot, &proc_entry)
        if err != nil {
            return (nil, err)
        }
    }
}

//x:linkname getppid syscall.Getppid
export function getppid() -> integer {
    let (pe, err) = get_process_entry(getpid())
    if err != nil {
        return -1
    }
    return pe.parent_process_id as integer
}

function fdpath(fd: Handle, mutable buf: [uint16]) -> ([uint16], Error) {
    const FILE_NAME_NORMALIZED = 0
    const VOLUME_NAME_DOS = 0
    loop {
        let (n, err) = get_final_path_name_by_handle(fd, &buf[0], buf.length() as uint32, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS)
        if err == nil {
            buf = buf[..<n]
            break
        }
        if err != ERROR_NOT_ENOUGH_MEMORY {
            return (nil, err)
        }
        buf = buf.extend(([uint16])::with_length(n - (buf.length() as uint32)))
    }
    return (buf, nil)
}

//x:linkname fchdir syscall.Fchdir
export function fchdir(fd: Handle) -> Error {
    let mutable err: Error = nil
    let buf: [uint16; MAX_PATH + 1] = ([uint16; 261])::zero()
    let (mutable path, _re_16_1) = fdpath(fd, buf[..])
    err = _re_16_1
    if err != nil {
        return err
    }
    if path.length() >= 4 and path[0] == '\\' and path[1] == '\\' and path[2] == '?' and path[3] == '\\' {
        path = path[4..]
    }
    return set_current_directory(&path[0])
}

//x:linkname link syscall.Link
// TODO(brainman): fix all needed for os
export function link(oldpath: string, newpath: string) -> Error {
    return EWINDOWS
}

//x:linkname symlink syscall.Symlink
export function symlink(path: string, link: string) -> Error {
    return EWINDOWS
}

//x:linkname fchmod syscall.Fchmod
export function fchmod(fd: Handle, mode: uint32) -> Error {
    return EWINDOWS
}

//x:linkname chown syscall.Chown
export function chown(path: string, uid: integer, gid: integer) -> Error {
    return EWINDOWS
}

//x:linkname lchown syscall.Lchown
export function lchown(path: string, uid: integer, gid: integer) -> Error {
    return EWINDOWS
}

//x:linkname fchown syscall.Fchown
export function fchown(fd: Handle, uid: integer, gid: integer) -> Error {
    return EWINDOWS
}

//x:linkname getuid syscall.Getuid
export function getuid() -> integer {
    return -1
}

//x:linkname geteuid syscall.Geteuid
export function geteuid() -> integer {
    return -1
}

//x:linkname getgid syscall.Getgid
export function getgid() -> integer {
    return -1
}

//x:linkname getegid syscall.Getegid
export function getegid() -> integer {
    return -1
}

//x:linkname getgroups syscall.Getgroups
export function getgroups() -> ([integer], Error) {
    return (nil, EWINDOWS)
}

export newtype Signal = integer

export function (s: Signal).signal() {
}

export function (s: Signal).string() -> string {
    if 0 <= s and s as integer < signals.length() {
        let str = signals[s]
        if str != "" {
            return str
        }
    }
    return "signal " + strconv::itoa(s as integer)
}

//x:linkname load_create_symbolic_link syscall.LoadCreateSymbolicLink
export function load_create_symbolic_link() -> Error {
    return proc_create_symbolic_link_w.find()
}

//x:linkname readlink syscall.Readlink
// readlink returns the destination of the named symbolic link.
export function readlink(path: string, buf: [byte]) -> (integer, Error) {
    let mutable n: integer = 0
    let mutable err: Error = nil
    let (pathp, _re_17_1) = utf16_ptr_from_string(path)
    err = _re_17_1
    if err != nil {
        return (-1, err)
    }
    let (fd, _re_18_1) = create_file(pathp, GENERIC_READ, 0, nil, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, 0)
    err = _re_18_1
    if err != nil {
        return (-1, err)
    }
    defer close_handle(fd)
    let mutable rdbbuf = ([byte])::with_length(MAXIMUM_REPARSE_DATA_BUFFER_SIZE)
    let mutable bytes_returned: uint32 = 0
    err = device_io_control(fd, FSCTL_GET_REPARSE_POINT, nil, 0, &rdbbuf[0], rdbbuf.length() as uint32, &bytes_returned, nil)
    if err != nil {
        return (-1, err)
    }
    let mutable rdb = (&rdbbuf[0]) as unsafe::Pointer as &ReparseDataBuffer
    let mutable s: string = ""
    when rdb.reparse_tag is {
        IO_REPARSE_TAG_SYMLINK => {
            let mutable data = (&rdb.reparse_buffer) as unsafe::Pointer as &SymbolicLinkReparseBuffer
            let p = (&data.path_buffer[0]) as unsafe::Pointer as &[uint16; 0xffff]
            s = utf16_to_string(p[data.substitute_name_offset / 2..<(data.substitute_name_offset + data.substitute_name_length) / 2])
            if data.flags & SYMLINK_FLAG_RELATIVE == 0 {
                if s.length() >= 4 and s[..<4] == "\\??\\" {
                    s = s[4..]
                    when {
                        s.length() >= 2 and s[1] == ':' => {
                        }
                        s.length() >= 4 and s[..<4] == "UNC\\" => {
                            s = "\\\\" + s[4..]
                        }
                        _ => {
                        }
                    }
                }
            }
        }
        IO_REPARSE_TAG_MOUNT_POINT => {
            let mutable data = (&rdb.reparse_buffer) as unsafe::Pointer as &MountPointReparseBuffer
            let p = (&data.path_buffer[0]) as unsafe::Pointer as &[uint16; 0xffff]
            s = utf16_to_string(p[data.substitute_name_offset / 2..<(data.substitute_name_offset + data.substitute_name_length) / 2])
            if s.length() >= 4 and s[..<4] == "\\??\\" {
                s = s[4..]
            }
        }
        _ => {
            return (-1, ENOENT)
        }
    }
    n = buf.copy_from(s as [byte])
    return (n, nil)
}

//x:linkname create_io_completion_port syscall.CreateIoCompletionPort
// Deprecated: CreateIoCompletionPort has the wrong function signature. Use x/sys/windows.CreateIoCompletionPort.
export function create_io_completion_port(filehandle: Handle, cphandle: Handle, key: uint32, threadcnt: uint32) -> (Handle, Error) {
    return create_io_completion_port_inner(filehandle, cphandle, key as uintptr, threadcnt)
}

//x:linkname get_queued_completion_status syscall.GetQueuedCompletionStatus
// Deprecated: GetQueuedCompletionStatus has the wrong function signature. Use x/sys/windows.GetQueuedCompletionStatus.
export function get_queued_completion_status(cphandle: Handle, qty: &uint32, mutable key: &uint32, overlapped: &&Overlapped, timeout: uint32) -> Error {
    let mutable ukey: uintptr = 0
    let mutable pukey: &uintptr = nil
    if key != nil {
        ukey = (*key) as uintptr
        pukey = &ukey
    }
    let mutable err = get_queued_completion_status_inner(cphandle, qty, pukey, overlapped, timeout)
    if key != nil {
        *key = ukey as uint32
        if (*key) as uintptr != ukey and err == nil {
            err = errorspkg::new("GetQueuedCompletionStatus returned key overflow")
        }
    }
    return err
}

//x:linkname post_queued_completion_status syscall.PostQueuedCompletionStatus
// Deprecated: PostQueuedCompletionStatus has the wrong function signature. Use x/sys/windows.PostQueuedCompletionStatus.
export function post_queued_completion_status(cphandle: Handle, qty: uint32, key: uint32, overlapped: &Overlapped) -> Error {
    return post_queued_completion_status_inner(cphandle, qty, key as uintptr, overlapped)
}

//x:linkname new_proc_thread_attribute_list syscall.newProcThreadAttributeList
// new_proc_thread_attribute_list_inner allocates a new `ProcThreadAttributeListContainer`, with the requested maximum number of attributes.
function new_proc_thread_attribute_list(max_attr_count: uint32) -> (&ProcThreadAttributeListContainer, Error) {
    let mutable size: uintptr = 0
    let mutable err = initialize_proc_thread_attribute_list(nil, max_attr_count, 0, &size)
    if err != ERROR_INSUFFICIENT_BUFFER {
        if err == nil {
            return (nil, errorspkg::new("unable to query buffer size from InitializeProcThreadAttributeList"))
        }
        return (nil, err)
    }
    const LMEM_FIXED = 0
    let (alloc, _re_19_1) = local_alloc(LMEM_FIXED, size as uint32)
    err = _re_19_1
    if err != nil {
        return (nil, err)
    }
    let mutable al = &ProcThreadAttributeListContainer { data: alloc as unsafe::Pointer as &PROC_THREAD_ATTRIBUTE_LIST }
    err = initialize_proc_thread_attribute_list(al.data, max_attr_count, 0, &size)
    if err != nil {
        return (nil, err)
    }
    al.pointers = ([unsafe::Pointer])::with_capacity(max_attr_count)
    return (al, err)
}

// Update modifies the ProcThreadAttributeList using UpdateProcThreadAttribute.
function (mutable al: &ProcThreadAttributeListContainer).update(attribute: uintptr, value: unsafe::Pointer, size: uintptr) -> Error {
    al.pointers = al.pointers.appending(value)
    return update_proc_thread_attribute(al.data, 0, attribute, value, size, nil, nil)
}

// Delete frees ProcThreadAttributeList's resources.
function (mutable al: &ProcThreadAttributeListContainer).delete() {
    delete_proc_thread_attribute_list(al.data)
    local_free(al.data as unsafe::Pointer as Handle)
    al.data = nil
    al.pointers = nil
}

// List returns the actual ProcThreadAttributeList to be passed to StartupInfoEx.
function (al: &ProcThreadAttributeListContainer).list() -> &PROC_THREAD_ATTRIBUTE_LIST {
    return al.data
}

//x:linkname reg_enum_key_ex syscall.RegEnumKeyEx
// reg_enum_key_ex enumerates the subkeys of an open registry key.
// Each call retrieves information about one subkey. name is
// a buffer that should be large enough to hold the name of the
// subkey plus a null terminating character. nameLen is its
// length. On return, nameLen will contain the actual length of the
// subkey.
// Should name not be large enough to hold the subkey, this function
// will return ERROR_MORE_DATA, and must be called again with an
// appropriately sized buffer.
// reserved must be nil. class and classLen behave like name and nameLen
// but for the class of the subkey, except that they are optional.
// lastWriteTime, if not nil, will be populated with the time the subkey
// was last written.
// The caller must enumerate all subkeys in order. That is
// RegEnumKeyEx must be called with index starting at 0, incrementing
// the index until the function returns ERROR_NO_MORE_ITEMS, or with
// the index of the last subkey (obtainable from RegQueryInfoKey),
// decrementing until index 0 is enumerated.
// Successive calls to this API must happen on the same OS thread,
// so call `runtime::lock_os_thread` before calling this function.
export function reg_enum_key_ex(key: Handle, index: uint32, name: &uint16, name_len: &uint32, reserved: &uint32, class_val: &uint16, class_len: &uint32, last_write_time: &Filetime) -> Error {
    return reg_enum_key_ex_inner(key, index, name, name_len, reserved, class_val, class_len, last_write_time)
}

//x:linkname get_startup_info syscall.GetStartupInfo
export function get_startup_info(startup_info: &StartupInfo) -> Error {
    get_startup_info_inner(startup_info)
    return nil
}

//x:linkname create_file syscall.CreateFile
export function create_file(name: &uint16, access: uint32, mode: uint32, sa: &SecurityAttributes, createmode: uint32, attrs: uint32, templatefile: int32) -> (Handle, Error) {
    let mutable handle: Handle = 0
    let mutable err: Error = nil
    (handle, err) = create_file_inner(name, access, mode, sa, createmode, attrs, templatefile)
    if handle != INVALID_HANDLE {
        err = nil
    }
    return (handle, err)
}
