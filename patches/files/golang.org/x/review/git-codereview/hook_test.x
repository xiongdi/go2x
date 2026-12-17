// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import os
import path.filepath
import regexp
import strings
import testing

export function test_hook_commit_msg_gerrit(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    gt.enable_gerrit(t)
    defer gt.done()
    write(t, gt.client + "/msg.txt", "Test message.\n", 0644)
    test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
    let mutable data = read(t, gt.client + "/msg.txt")
    if not bytes::contains(data, ("\n\nChange-Id: " as [byte])) {
        t.fatalf("after hook-invoke commit-msg, missing Change-Id:\n%s", data)
    }
    test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
    let mutable data1 = read(t, gt.client + "/msg.txt")
    if not bytes::equal(data, data1) {
        t.fatalf("second hook-invoke commit-msg changed Change-Id:\nbefore:\n%s\n\nafter:\n%s", data, data1)
    }
    write(t, gt.client + "/msgdouble.txt", (data as string) + (data as string), 0644)
    test_main_died(t, "hook-invoke", "commit-msg", gt.client + "/msgdouble.txt")
    const MULTIPLE = "git-codereview: multiple Change-Id lines\n"
    {
        let mutable got = test_stderr.string()
        if got != MULTIPLE {
            t.fatalf("unexpected output:\ngot: %q\nwant: %q", got, MULTIPLE)
        }
    }
    write(t, gt.client + "/msg.txt", "Test message.\n\nBug: 1234\n", 0644)
    test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
    data = read(t, gt.client + "/msg.txt")
    if not bytes::contains(data, ("Bug: 1234\nChange-Id: " as [byte])) {
        t.fatalf("after hook-invoke commit-msg, missing Change-Id: directly after Bug line\n%s", data)
    }
}

export function test_hook_commit_msg(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    write(t, gt.client + "/empty.txt", "\n\n# just a file with\n# comments\n", 0644)
    test_main_died(t, "hook-invoke", "commit-msg", gt.client + "/empty.txt")
    const EMPTY = "git-codereview: empty commit message\n"
    {
        let mutable got = test_stderr.string()
        if got != EMPTY {
            t.fatalf("unexpected output:\ngot: %q\nwant: %q", got, EMPTY)
        }
    }
    let mutable rewrites = ([struct { in: string, want: string }]) { struct { in: string, want: string } { in: "all: gofmt", want: "all: gofmt" }, struct { in: string, want: string } { in: "all: gofmt\n", want: "all: gofmt\n" }, struct { in: string, want: string } { in: "all: gofmt\nahhh", want: "all: gofmt\n\nahhh" }, struct { in: string, want: string } { in: "all: gofmt\n\nahhh", want: "all: gofmt\n\nahhh" }, struct { in: string, want: string } { in: "all: gofmt\n\n\nahhh", want: "all: gofmt\n\n\nahhh" }, struct { in: string, want: string } { in: "all: gofmt\n# ------------------------ >8 ------------------------\ndiff", want: "all: gofmt\n" } }
    for tt in rewrites {
        write(t, gt.client + "/in.txt", tt.in, 0644)
        test_main(t, "hook-invoke", "commit-msg", gt.client + "/in.txt")
        write(t, gt.client + "/want.txt", tt.want, 0644)
        test_main(t, "hook-invoke", "commit-msg", gt.client + "/want.txt")
        let (mutable got_1, mutable err) = os::read_file(gt.client + "/in.txt")
        if err != nil {
            t.fatal(err)
        }
        let (mutable want, _tmp) = os::read_file(gt.client + "/want.txt")
        err = _tmp
        if err != nil {
            t.fatal(err)
        }
        if not bytes::equal(got_1, want) {
            t.fatalf("failed to rewrite:\n%s\n\ngot:\n\n%s\n\nwant:\n\n%s\n", tt.in, got_1, want)
        }
    }
}

export function test_hook_commit_msg_issue_repo_rewrite(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    let mutable msgs = ([string]) { "math/big: catch all the rats\n\nFixes #99999, at least for now\n", "math/big: catch all the rats\n\nFixes issue #99999, at least for now\n", "math/big: catch all the rats\n\nFixes issue 99999, at least for now\n" }
    for msg in msgs {
        write(t, gt.client + "/msg.txt", msg, 0644)
        test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
        let mutable got = read(t, gt.client + "/msg.txt")
        const WANT = "math/big: catch all the rats\n\nFixes #99999, at least for now\n"
        if (got as string) != WANT {
            t.errorf("issue rewrite failed: got\n\n%s\nwant\n\n%s\nlen %d and %d", got, WANT, got.length(), WANT.length())
        }
    }
    write(t, gt.client + "/codereview.cfg", "issuerepo: golang/go", 0644)
    cached_config = nil
    msgs = ([string]) { "math/big: catch all the rats\n\nFixes #99999, at least for now\n", "math/big: catch all the rats\n\nFixes issue #99999, at least for now\n", "math/big: catch all the rats\n\nFixes issue 99999, at least for now\n", "math/big: catch all the rats\n\nFixes issue golang/go#99999, at least for now\n" }
    for msg_1 in msgs {
        write(t, gt.client + "/msg.txt", msg_1, 0644)
        test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
        let mutable got_1 = read(t, gt.client + "/msg.txt")
        const WANT = "math/big: catch all the rats\n\nFixes golang/go#99999, at least for now\n"
        if (got_1 as string) != WANT {
            t.errorf("issue rewrite failed: got\n\n%s\nwant\n\n%s", got_1, WANT)
        }
    }
    cached_config = nil
}

export function test_hook_commit_msg_branch_prefix(mutable t: &testing::T) {
    test_hook_commit_msg_branch_prefix_1(t, false)
    test_hook_commit_msg_branch_prefix_1(t, true)
}

function test_hook_commit_msg_branch_prefix_1(mutable t: &testing::T, mutable gerrit: boolean) {
    t.logf("gerrit=%v", gerrit)
    let mutable gt = new_git_test(t)
    if gerrit {
        gt.enable_gerrit(t)
    }
    defer gt.done()
    let mutable check_prefix = function(mutable prefix: string) {
        write(t, gt.client + "/msg.txt", "Test message.\n", 0644)
        test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
        let (mutable data, mutable err) = os::read_file(gt.client + "/msg.txt")
        if err != nil {
            t.fatal(err)
        }
        if not bytes::has_prefix(data, (prefix as [byte])) {
            t.errorf("after hook-invoke commit-msg on %s, want prefix %q:\n%s", current_branch().name, prefix, data)
        }
        {
            let mutable i = strings::index(prefix, "]")
            if i >= 0 {
                let mutable prefix_1 = prefix[..<i + 1]
                for magic in ([string]) { "fixup!", "squash!" } {
                    write(t, gt.client + "/msg.txt", magic + " Test message.\n", 0644)
                    test_main(t, "hook-invoke", "commit-msg", gt.client + "/msg.txt")
                    let (mutable data_1, mutable err_1) = os::read_file(gt.client + "/msg.txt")
                    if err_1 != nil {
                        t.fatal(err_1)
                    }
                    if bytes::has_prefix(data_1, (prefix_1 as [byte])) {
                        t.errorf("after hook-invoke commit-msg on %s with %s, found incorrect prefix %q:\n%s", current_branch().name, magic, prefix_1, data_1)
                    }
                }
            }
        }
    }
    trun(t, gt.server, "git", "checkout", "-b", "dev.cc")
    trun(t, gt.client, "git", "fetch", "-q")
    test_main(t, "change", "dev.cc")
    if gerrit {
        check_prefix("[dev.cc] Test message.\n")
    } else {
        check_prefix("Test message.\n")
    }
    test_main(t, "change", "ccwork")
    if gerrit {
        check_prefix("[dev.cc] Test message.\n")
    } else {
        check_prefix("Test message.\n")
    }
    test_main(t, "change", "main")
    check_prefix("Test message.\n")
    test_main(t, "change", "work")
    check_prefix("Test message.\n")
}

export function test_hook_pre_commit(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    test_main(t, "change", "mybranch")
    write(t, gt.client + "/msg.txt", "A test message.", 0644)
    trun(t, gt.client, "git", "add", "msg.txt")
    test_main(t, "hook-invoke", "pre-commit")
    {
        let mutable err = os::mkdir_all(gt.client + "/test/bench", 0755)
        if err != nil {
            t.fatal(err)
        }
    }
    write(t, gt.client + "/bad.go", BAD_GO, 0644)
    write(t, gt.client + "/good.go", GOOD_GO, 0644)
    write(t, gt.client + "/test/bad.go", BAD_GO, 0644)
    write(t, gt.client + "/test/good.go", GOOD_GO, 0644)
    write(t, gt.client + "/test/bench/bad.go", BAD_GO, 0644)
    write(t, gt.client + "/test/bench/good.go", GOOD_GO, 0644)
    trun(t, gt.client, "git", "add", ".")
    test_main_died(t, "hook-invoke", "pre-commit")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go", "!good.go", from_slash("!test/bad"), from_slash("test/bench/bad.go"))
    write(t, gt.client + "/broken.go", BROKEN_GO, 0644)
    trun(t, gt.client, "git", "add", "broken.go")
    test_main_died(t, "hook-invoke", "pre-commit")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go", "!good.go", from_slash("!test/bad"), from_slash("test/bench/bad.go"), "gofmt reported errors:", "broken.go")
}

export function test_hook_change_gofmt(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.work(t)
    write(t, gt.client + "/bad.go", BAD_GO, 0644)
    trun(t, gt.client, "git", "add", ".")
    t.logf("invoking commit hook explicitly")
    test_main_died(t, "hook-invoke", "pre-commit")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go")
    t.logf("change without hook installed")
    test_commit_msg = "foo: msg"
    test_main_died(t, "change")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go", "!running: git")
    t.logf("change with hook installed")
    let mutable restore = test_install_hook(t, gt)
    defer restore()
    test_commit_msg = "foo: msg"
    test_main_died(t, "change")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go", "!running: git")
}

export function test_hook_pre_commit_detached_head(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.work(t)
    write(t, gt.client + "/bad.go", BAD_GO, 0644)
    trun(t, gt.client, "git", "add", ".")
    trun(t, gt.client, "git", "checkout", "HEAD^0")
    test_main_died(t, "hook-invoke", "pre-commit")
    test_printed_stderr(t, "gofmt needs to format these files (run 'git codereview gofmt'):", "bad.go")
}

export function test_hook_pre_commit_env(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.work(t)
    write(t, gt.client + "/bad.go", BAD_GO, 0644)
    trun(t, gt.client, "git", "add", ".")
    os::setenv("GIT_GOFMT_HOOK", "off")
    defer os::unsetenv("GIT_GOFMT_HOOK")
    test_main(t, "hook-invoke", "pre-commit")
    test_no_stdout(t)
    test_printed_stderr(t, "git-codereview pre-commit gofmt hook disabled by $GIT_GOFMT_HOOK=off")
}

export function test_hook_pre_commit_unstaged(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.work(t)
    write(t, gt.client + "/bad.go", BAD_GO, 0644)
    write(t, gt.client + "/good.go", GOOD_GO, 0644)
    const N = 3
    let mutable name = ([string]) { "good", "bad", "broken" }
    let mutable content = ([string]) { GOOD_GO, BAD_GO, BROKEN_GO }
    let mutable want_err: [string] = nil
    let mutable all_files: [string] = nil
    let mutable write_files = function(mutable n: integer) {
        all_files = nil
        want_err = nil
        {
            let mutable i = 0
            while i < ((N * N) * N) {
                let mutable j = i
                {
                    let mutable k = 0
                    while k < ((3 - 1) - n) {
                        j /= N
                        k += 1
                    }
                }
                let mutable file = fmt::sprintf("%s-%s-%s.go", name[(i / N) / N], name[(i / N) % N], name[i % N])
                all_files = all_files.appending(file)
                write(t, (gt.client + "/") + file, content[j % N], 0644)
                when {
                    strings::contains(file, "-bad-") => {
                        want_err = want_err.appending(("\t" + file) + "\n")
                    }
                    strings::contains(file, "-broken-") => {
                        want_err = want_err.appending(("\t" + file) + ":")
                    }
                    _ => {
                        want_err = want_err.appending("!" + file)
                    }
                }
                i += 1
            }
        }
    }
    write_files(0)
    trun(t, gt.client, "git", "add", ".")
    trun(t, gt.client, "git", "commit", "-m", "msg")
    write_files(1)
    trun(t, gt.client, "git", "add", ".")
    write_files(2)
    want_err = want_err.appending("gofmt reported errors").appending("gofmt needs to format these files")
    test_main_died(t, "hook-invoke", "pre-commit")
    test_printed_stderr(t, want_err...)
}

export function test_hooks(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.remove_stub_hooks()
    test_main(t, "hooks")
    let (mutable data, mutable err) = os::read_file(gt.client + "/.git/hooks/commit-msg")
    if err != nil {
        t.fatalf("hooks did not write commit-msg hook: %v", err)
    }
    if (data as string) != "#!/bin/sh\nexec git-codereview hook-invoke commit-msg \"$@\"\n" {
        t.fatalf("invalid commit-msg hook:\n%s", (data as string))
    }
}

let worktree_re = regexp::must_compile("\\sworktree\\s")

function must_have_worktree(mutable t: &testing::T) {
    let mutable commands = trun(t, "", "git", "help", "-a")
    if not worktree_re.match_string(commands) {
        t.skip("git doesn't support worktree")
    }
}

export function test_hooks_in_worktree(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    must_have_worktree(t)
    trun(t, gt.client, "git", "worktree", "add", "../worktree")
    chdir(t, filepath::join("..", "worktree"))
    gt.remove_stub_hooks()
    test_main(t, "hooks")
    let (mutable data, mutable err) = os::read_file(gt.client + "/.git/hooks/commit-msg")
    if err != nil {
        t.fatalf("hooks did not write commit-msg hook: %v", err)
    }
    if (data as string) != "#!/bin/sh\nexec git-codereview hook-invoke commit-msg \"$@\"\n" {
        t.fatalf("invalid commit-msg hook:\n%s", (data as string))
    }
}

export function test_hooks_in_subdir(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.remove_stub_hooks()
    {
        let mutable err = os::mkdir_all(gt.client + "/test", 0755)
        if err != nil {
            t.fatal(err)
        }
    }
    chdir(t, gt.client + "/test")
    test_main(t, "hooks")
    let (mutable data, mutable err_1) = os::read_file(gt.client + "/.git/hooks/commit-msg")
    if err_1 != nil {
        t.fatalf("hooks did not write commit-msg hook: %v", err_1)
    }
    if (data as string) != "#!/bin/sh\nexec git-codereview hook-invoke commit-msg \"$@\"\n" {
        t.fatalf("invalid commit-msg hook:\n%s", (data as string))
    }
}

export function test_hooks_overwrite_old_commit_msg(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    gt.remove_stub_hooks()
    mkdir(t, gt.client + "/.git/hooks")
    write(t, gt.client + "/.git/hooks/commit-msg", old_commit_msg_hook, 0755)
    test_main(t, "hooks")
    let (mutable data, mutable err) = os::read_file(gt.client + "/.git/hooks/commit-msg")
    if err != nil {
        t.fatalf("hooks did not write commit-msg hook: %v", err)
    }
    if (data as string) == old_commit_msg_hook {
        t.fatalf("hooks left old commit-msg hook in place")
    }
    if (data as string) != "#!/bin/sh\nexec git-codereview hook-invoke commit-msg \"$@\"\n" {
        t.fatalf("invalid commit-msg hook:\n%s", (data as string))
    }
}

// Test that 'git-codereview hooks' reports when it fails to write hooks.
// See go.dev/issue/16777.
export function test_hooks_report_conflicting_content(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    defer gt.done()
    const PRETEND_USER_HOOK = "#!/bin/sh\necho 'pretend to be a custom hook'\nexit 1\n"
    for h in hook_files {
        write(t, (gt.client + "/.git/hooks/") + h, PRETEND_USER_HOOK, 0755)
    }
    test_main_died(t, "hooks")
    test_printed_stderr(t, "Hooks files", "already exist.", "To install git-codereview hooks, delete these files and re-run 'git-codereview hooks'.")
    for h_1 in hook_files {
        let mutable data = read(t, (gt.client + "/.git/hooks/") + h_1)
        if (data as string) != PRETEND_USER_HOOK {
            t.errorf("existing hook file %s was unexpectedly modified", h_1)
        }
    }
}

function test_install_hook(mutable t: &testing::T, mutable gt: &GitTest) -> () -> unit {
    trun(t, gt.pwd, "x", "build", "-o", gt.client + "/git-codereview")
    let mutable path = os::getenv("PATH")
    os::setenv("PATH", (gt.client + (filepath::LIST_SEPARATOR as string)) + path)
    gt.remove_stub_hooks()
    test_main(t, "hooks")
    return function() {
        os::setenv("PATH", path)
    }
}

export function test_hook_commit_msg_from_git(mutable t: &testing::T) {
    let mutable gt = new_git_test(t)
    gt.enable_gerrit(t)
    defer gt.done()
    let mutable restore = test_install_hook(t, gt)
    defer restore()
    test_main(t, "change", "mybranch")
    write(t, gt.client + "/file", "more data", 0644)
    trun(t, gt.client, "git", "add", "file")
    trun(t, gt.client, "git", "commit", "-m", "mymsg")
    let mutable log = trun(t, gt.client, "git", "log", "-n", "1")
    if not strings::contains(log, "mymsg") {
        t.fatalf("did not find mymsg in git log output:\n%s", log)
    }
    if not strings::contains(log, "\n    \n    Change-Id:") {
        t.fatalf("did not find Change-Id in git log output:\n%s", log)
    }
}
