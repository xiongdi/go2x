// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module fix

import bytes
import encoding.json
import fmt
import os
import os.exec
import path.filepath

struct JsonPackage {
    export import_path: string `json:"ImportPath" xml:"ImportPath,xdefault"`,
    export dir: string `json:"Dir" xml:"Dir,xdefault"`,
    export name: string `json:"Name" xml:"Name,xdefault"`,
    export export: string `json:"Export" xml:"Export,xdefault"`,
    export go_files: [string] `json:"GoFiles" xml:"GoFiles,xdefault"`,
    export error: struct { export err: string `json:"Err" xml:"Err,xdefault"` } `json:"Error" xml:"Error,xdefault"`,
}

function go_list_base() -> (&FakeLoaderBase, Error) {
    let (cwd, mutable err_wd) = os::getwd()
    if err_wd != nil {
        return (nil, err_wd)
    }
    let mutable root = cwd
    loop {
        let (_, err_xmod) = os::stat(filepath::join(root, "x.mod"))
        if err_xmod == nil {
            break
        }
        let parent = filepath::dir(root)
        if parent == root {
            break
        }
        root = parent
    }
    let mod_path = filepath::join(root, "go.mod")
    let sum_path = filepath::join(root, "go.sum")
    let (_, stat_err) = os::stat(mod_path)
    let created_mod = stat_err != nil
    if created_mod {
        let mod_text = "module google.golang.org/open2opaque\n\ngo 1.26.0\n\nrequire google.golang.org/protobuf v1.36.1\n"
        let err_mod = os::write_file(mod_path, (mod_text as [byte]), 0644)
        if err_mod != nil {
            return (nil, err_mod)
        }
        let (sum_data, mutable err_sum) = os::read_file(filepath::join(root, "x.sum"))
        if err_sum == nil {
            err_sum = os::write_file(sum_path, sum_data, 0644)
        }
        if err_sum != nil {
            return (nil, err_sum)
        }
    }
    let mutable go_list = exec::command("go", "list", "-mod=mod", "-e", "-json=ImportPath,Error,Dir,GoFiles,Export", "-export=true", "-deps=true", "-pgo=off", "google.golang.org/open2opaque/internal/fix/testdata/fake")
    go_list.stderr = os::stderr
    let (stdout, err) = go_list.output()
    if created_mod {
        _ = os::remove(mod_path)
        _ = os::remove(sum_path)
    }
    if err != nil {
        return (nil, err)
    }
    let interesting_packages = ({string: boolean}) { "google.golang.org/open2opaque/internal/fix/testdata/proto2test_go_proto": true, "google.golang.org/open2opaque/internal/fix/testdata/proto3test_go_proto": true, "google.golang.org/protobuf/proto": true, "google.golang.org/protobuf/types/gofeaturespb": true, "google.golang.org/protobuf/types/known/emptypb": true, "google.golang.org/protobuf/reflect/protoreflect": true, "google.golang.org/protobuf/runtime/protoimpl": true }
    let mutable import_path_to_files = ({string: [string]})::new()
    let mutable import_path_to_export = ({string: [byte]})::new()
    {
        let dec = json::new_decoder(bytes::new_buffer(stdout))
        while dec.more() {
            let p = &JsonPackage {}
            {
                let err_1 = dec.decode(p)
                if err_1 != nil {
                    return (nil, fmt::errorf("JSON decoding failed: %v", err_1))
                }
            }
            if not interesting_packages[p.import_path] {
                continue
            }
            let mutable go_files = ([string])::with_length(p.go_files.length())
            for (idx, fn) in p.go_files {
                go_files[idx] = filepath::join(p.dir, fn)
            }
            import_path_to_files[p.import_path] = go_files
            let (b, err_2) = os::read_file(p.export)
            if err_2 != nil {
                return (nil, err_2)
            }
            import_path_to_export[p.import_path] = b
        }
    }
    let mutable path_to_content = ({string: string})::new()
    for (_, go_files_1) in import_path_to_files {
        for fn_1 in go_files_1 {
            let (b_1, err_3) = os::read_file(fn_1)
            if err_3 != nil {
                return (nil, err_3)
            }
            path_to_content[fn_1] = (b_1 as string)
        }
    }
    return (&FakeLoaderBase { import_path_to_files: import_path_to_files, path_to_content: path_to_content, export_for: function(import_path: string) -> [byte] {
        return import_path_to_export[import_path]
    } }, nil)
}
