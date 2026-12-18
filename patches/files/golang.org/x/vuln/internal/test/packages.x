// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module test

import os.exec
import strings
import testing
import "golang.org/x/tools/go/packages"

export function verify_imports(t: &testing::T, allowed: [string]...) {
    t.skip("requires Go source layout and go.mod; X tree uses .x sources")
    {
        let (_, err) = exec::look_path("go")
        if err != nil {
            t.skipf("skipping: %v", err)
        }
    }
    let cfg = &packages::Config { mode: packages::NEED_IMPORTS | packages::NEED_DEPS }
    let (pkgs, err_1) = packages::load(cfg, ".")
    if err_1 != nil {
        t.fatal(err_1)
    }
    let mutable check = ({string: struct {}})::new()
    for imp in allowed {
        check[imp] = struct {} {}
    }
    for p in pkgs {
        for (_, imp_1) in p.imports {
            if not strings::contains_rune(imp_1.id, '.') {
                continue
            }
            {
                let (_, ok) = check[imp_1.id]
                if not ok {
                    t.errorf("include of %s is not allowed", imp_1.id)
                }
            }
        }
    }
}
