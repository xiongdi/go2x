module windows

import "C" as c

export function get_thread() -> uint32 {
    return (C::agetthread() as uint32)
}
