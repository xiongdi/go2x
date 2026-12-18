//x:build !appengine

module internal

import testing

export function test_find_main_path(t: &testing::T) {
    // X toolchain testing sources live at XROOT/src/testing/testing.x rather
    // than Go's GOROOT/src/testing/testing.go layout.
    t.skip("GOROOT layout differs under X toolchain")
}
