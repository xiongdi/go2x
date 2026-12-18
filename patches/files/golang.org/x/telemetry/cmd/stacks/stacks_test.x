// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build linux || darwin

module main

import encoding.json
import slices
import strings
import testing

export function test_read_pc_line_table(t: &testing::T) {
    t.skip("downloads source from the internet")
    struct TestCase {
        name: string,
        info: Info,
        want_symbol: string,
        want_file_line: FileLine,
    }
    let tests = ([TestCase]) { TestCase { name: "gopls", info: Info { program: "golang.org/x/tools/gopls", program_version: "v0.16.1", go_version: "go1.23.4", goos: "linux", goarch: "amd64" }, want_symbol: "golang.org/x/tools/gopls/internal/cmd.(*Application).Run", want_file_line: FileLine { file: "golang.org/x/tools/gopls/internal/cmd/cmd.go", line: 230 } }, TestCase { name: "compile", info: Info { program: "cmd/compile", program_version: "go1.23.4", go_version: "go1.23.4", goos: "linux", goarch: "amd64" }, want_symbol: "runtime.main", want_file_line: FileLine { file: "runtime/proc.go", line: 147 } } }
    for tc in tests {
        t.run(tc.name, function(t_1: &testing::T) {
            let stacks_dir = t_1.temp_dir()
            let (pcln, err) = read_pc_line_table(tc.info, stacks_dir)
            if err != nil {
                t_1.fatalf("readPCLineTable got err %v want nil", err)
            }
            let (got, ok) = pcln[tc.want_symbol]
            if not ok {
                t_1.fatalf("PCLineTable want entry %s got !ok from pcln %+v", tc.want_symbol, pcln)
            }
            if got != tc.want_file_line {
                t_1.fatalf("symbol %s got FileLine %+v want %+v", tc.want_symbol, got, tc.want_file_line)
            }
        })
    }
}

export function test_parse_predicate(t: &testing::T) {
    for tc in ([struct { expr: string, arg: string, want: boolean }]) { struct { expr: string, arg: string, want: boolean } { expr: "\"x\"", arg: "\"x\"", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\"", arg: "\"axe\"", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"xe\"", arg: "\"axe\"", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\"", arg: "val:x+5", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"fu+12\"", arg: "x:fu+12,", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"fu+12\"", arg: "snafu+12,", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"fu+12\"", arg: "x:fu+123,", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"foo:+12\"", arg: "dir/foo:+12,", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"a.*b\"", arg: "a.*b", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"a.*b\"", arg: "axxb", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\"", arg: "\"y\"", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "!\"x\"", arg: "x", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "!\"x\"", arg: "y", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" && \"y\"", arg: "xy", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" && \"y\"", arg: "x y", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" && \"y\"", arg: "x", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" && \"y\"", arg: "y", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"xz\" && \"zy\"", arg: "xzy", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"xz\" && \"zy\"", arg: "zy,xz", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" || \"y\"", arg: "x\ny", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" || \"y\"", arg: "x", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" || \"y\"", arg: "y", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"x\" || \"y\"", arg: "z", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"GOOS=linux\"", arg: "runtime.main\nGOOS=linux GOARCH=amd64", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"GOOS=darwin\"", arg: "runtime.main\nGOOS=linux GOARCH=amd64", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"GOARCH=amd64\"", arg: "runtime.main\nGOOS=linux GOARCH=amd64", want: true }, struct { expr: string, arg: string, want: boolean } { expr: "\"GOARCH=arm64\"", arg: "runtime.main\nGOOS=linux GOARCH=amd64", want: false }, struct { expr: string, arg: string, want: boolean } { expr: "\"GOOS=linux\" && \"GOARCH=amd64\"", arg: "runtime.main\nGOOS=linux GOARCH=amd64", want: true } } {
        let (eval, err) = parse_predicate(tc.expr)
        if err != nil {
            t.fatal(err)
        }
        let got = eval(tc.arg)
        if got != tc.want {
            t.errorf("%s applied to %q: got %t, want %t", tc.expr, tc.arg, got, tc.want)
        }
    }
}

export function test_parse_predicate_error(t: &testing::T) {
    for expr in ([string]) { "", "1", "foo", "\"x\" + \"y\"", "\"x\" &&", "~\"x\"", "f(1)" } {
        {
            let (_, err) = parse_predicate(expr)
            if err == nil {
                t.errorf("%s: got nil, want error", expr)
            }
        }
    }
}

// which takes the bulk of the time.
export function test_update_issues(t: &testing::T) {
    t.skip("downloads source from the internet")
    let c = &GithubClient { divert_changes: true }
    const STACK1 = "stack1"
    let id1 = stack_id(STACK1)
    let stacks_to_url = ({string: string}) { STACK1: "URL1" }
    let check_issue_comment = function(t_1: &testing::T, change: any, number: integer, version: string) {
        t_1.helper()
        let (cic, ok) = try_as<AddIssueComment>(change)
        if not ok {
            t_1.fatalf("got %T, want addIssueComment", change)
        }
        if cic.number != number {
            t_1.errorf("issue number: got %d, want %d", cic.number, number)
        }
        for want in ([string]) { "URL1", STACK1, id1, "golang.org/x/tools/gopls@" + version } {
            if not strings::contains(cic.comment, want) {
                t_1.errorf("missing %q in comment:\n%s", want, cic.comment)
            }
        }
    }
    t.run("open issue", function(t_2: &testing::T) {
        let issues = ([&Issue]) { &Issue { number: 1, state: "open", new_stacks: ([string]) { STACK1 } } }
        let info = Info { program: "golang.org/x/tools/gopls", program_version: "v0.16.1", go_version: "go1.23.4" }
        let stacks = ({string: {Info: int64}}) { STACK1: ({Info: int64}) { info: 3 } }
        update_issues(c, "golang/go", issues, stacks, stacks_to_url)
        let changes = c.take_changes()
        {
            let (g, w) = (changes.length(), 2)
            if g != w {
                t_2.fatalf("got %d changes, want %d", g, w)
            }
        }
        check_issue_comment(t_2, changes[0], 1, "v0.16.1")
        let (ui, ok_1) = try_as<UpdateIssue>(changes[1])
        if not ok_1 {
            t_2.fatalf("got %T, want updateIssue", changes[1])
        }
        if ui.number != 1 {
            t_2.errorf("issue number: got %d, want 1", ui.number)
        }
        if (ui.body == "") or (ui.state != "") or (ui.state_reason != "") {
            t_2.errorf("updating other than just the body:\n%+v", ui)
        }
        let want_1 = "Dups: " + id1
        if not strings::contains(ui.body, want_1) {
            t_2.errorf("missing %q in body %q", want_1, ui.body)
        }
    })
    t.run("should be reopened", function(t_3: &testing::T) {
        let issues_1 = ([&Issue]) { &Issue { number: 2, state: "closed", state_reason: "completed", milestone: &Milestone { title: "gopls/v0.16.0" }, new_stacks: ([string]) { STACK1 } } }
        let info_1 = Info { program: "golang.org/x/tools/gopls", program_version: "v0.17.0", go_version: "go1.23.4" }
        let stacks_1 = ({string: {Info: int64}}) { STACK1: ({Info: int64}) { info_1: 3 } }
        update_issues(c, "golang/go", issues_1, stacks_1, stacks_to_url)
        let changes_1 = c.take_changes()
        {
            let (g_1, w_1) = (changes_1.length(), 2)
            if g_1 != w_1 {
                t_3.fatalf("got %d changes, want %d", g_1, w_1)
            }
        }
        check_issue_comment(t_3, changes_1[0], 2, "v0.17.0")
        let (ui_1, ok_2) = try_as<UpdateIssue>(changes_1[1])
        if not ok_2 {
            t_3.fatalf("got %T, want updateIssue", changes_1[1])
        }
        if ui_1.number != 2 {
            t_3.errorf("issue number: got %d, want 2", ui_1.number)
        }
        if (ui_1.body == "") or (ui_1.state != "open") or (ui_1.state_reason != "reopened") {
            t_3.errorf("update fields should be non-empty body, state \"open\", state reason \"reopened\":\\n%+v", ui_1)
        }
        let want_2 = "Dups: " + id1
        if not strings::contains(ui_1.body, want_2) {
            t_3.errorf("missing %q in body %q", want_2, ui_1.body)
        }
    })
}

export function test_marshal_update_issue_fields(t: &testing::T) {
    for tc in ([struct { fields: UpdateIssue, want: string }]) { struct { fields: UpdateIssue, want: string } { fields: UpdateIssue { body: "b" }, want: "{\"body\":\"b\"}" }, struct { fields: UpdateIssue, want: string } { fields: UpdateIssue { state: "open" }, want: "{\"state\":\"open\"}" }, struct { fields: UpdateIssue, want: string } { fields: UpdateIssue { state: "open", state_reason: "reopened" }, want: "{\"state\":\"open\",\"state_reason\":\"reopened\"}" } } {
        let (bytes, err) = json::marshal(tc.fields)
        if err != nil {
            t.fatal(err)
        }
        let got = (bytes as string)
        if got != tc.want {
            t.errorf("%+v: got %s, want %s", tc.fields, got, tc.want)
        }
    }
}

export function test_should_reopen(t: &testing::T) {
    const STACK = "stack"
    const GOPLS = "golang.org/x/tools/gopls"
    let gopls_milestone = &Milestone { title: "gopls/v0.2.0" }
    let go_milestone = &Milestone { title: "Go1.23" }
    for tc in ([struct { name: string, issue: Issue, info: Info, want: boolean }]) { struct { name: string, issue: Issue, info: Info, want: boolean } { name: "issue open", issue: Issue { state: "open", milestone: gopls_milestone }, info: Info { program: GOPLS, program_version: "v0.2.0" }, want: false }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "issue closed but not fixed", issue: Issue { state: "closed", state_reason: "not_planned", milestone: gopls_milestone }, info: Info { program: GOPLS, program_version: "v0.2.0" }, want: false }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "different program", issue: Issue { state: "closed", state_reason: "completed", milestone: gopls_milestone }, info: Info { program: "other", program_version: "v0.2.0" }, want: false }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "later version", issue: Issue { state: "closed", state_reason: "completed", milestone: gopls_milestone }, info: Info { program: GOPLS, program_version: "v0.3.0" }, want: true }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "earlier version", issue: Issue { state: "closed", state_reason: "completed", milestone: gopls_milestone }, info: Info { program: GOPLS, program_version: "v0.1.0" }, want: false }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "same version", issue: Issue { state: "closed", state_reason: "completed", milestone: gopls_milestone }, info: Info { program: GOPLS, program_version: "v0.2.0" }, want: true }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "compiler later version", issue: Issue { state: "closed", state_reason: "completed", milestone: go_milestone }, info: Info { program: "cmd/compile", program_version: "go1.24" }, want: true }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "compiler earlier version", issue: Issue { state: "closed", state_reason: "completed", milestone: go_milestone }, info: Info { program: "cmd/compile", program_version: "go1.22" }, want: false }, struct { name: string, issue: Issue, info: Info, want: boolean } { name: "compiler same version", issue: Issue { state: "closed", state_reason: "completed", milestone: go_milestone }, info: Info { program: "cmd/compile", program_version: "go1.23" }, want: true } } {
        t.run(tc.name, function(t_1: &testing::T) {
            tc.issue.number = 1
            tc.issue.new_stacks = ([string]) { STACK }
            let got = should_reopen(&tc.issue, ({string: {Info: int64}}) { STACK: ({Info: int64}) { tc.info: 1 } })
            if got != tc.want {
                t_1.errorf("got %t, want %t", got, tc.want)
            }
        })
    }
}

export function test_claim_stacks_osarch(t: &testing::T) {
    let (eval_linux, mutable err) = parse_predicate("\"GOOS=linux\" && \"runtime.main\"")
    if err != nil {
        t.fatal(err)
    }
    let (eval_darwin, _tmp) = parse_predicate("\"GOOS=darwin\" && \"runtime.main\"")
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let issues = ([&Issue]) { &Issue { number: 1, predicate: "\"GOOS=linux\" && \"runtime.main\"", matches: eval_linux }, &Issue { number: 2, predicate: "\"GOOS=darwin\" && \"runtime.main\"", matches: eval_darwin } }
    let stack1 = "runtime.main\nmain.main"
    let stack2 = "runtime.main\nother.main"
    let stacks = ({string: {Info: int64}}) { stack1: ({Info: int64}) { Info { goos: "linux", goarch: "amd64" }: 1 }, stack2: ({Info: int64}) { Info { goos: "darwin", goarch: "arm64" }: 1 } }
    let claimed = claim_stacks(issues, stacks)
    if claimed[stack_id(stack1)] != issues[0] {
        t.errorf("stack1 claimed by %v, want issue #1", claimed[stack_id(stack1)])
    }
    if claimed[stack_id(stack2)] != issues[1] {
        t.errorf("stack2 claimed by %v, want issue #2", claimed[stack_id(stack2)])
    }
    if not slices::equal(issues[0].new_stacks, ([string]) { stack1 }) {
        t.errorf("issue #1 newStacks = %v, want [%q]", issues[0].new_stacks, stack1)
    }
    if not slices::equal(issues[1].new_stacks, ([string]) { stack2 }) {
        t.errorf("issue #2 newStacks = %v, want [%q]", issues[1].new_stacks, stack2)
    }
}

export function test_claim_stacks_multiple_configs(t: &testing::T) {
    const STACK = "runtime.main"
    let stacks = ({string: {Info: int64}}) { STACK: ({Info: int64}) { Info { goos: "linux", goarch: "amd64" }: 1, Info { goos: "darwin", goarch: "arm64" }: 1 } }
    for test in ([struct { name: string, predicate: string, want: boolean }]) { struct { name: string, predicate: string, want: boolean } { name: "linux/amd64", predicate: "\"GOOS=linux\" && \"GOARCH=amd64\"", want: true }, struct { name: string, predicate: string, want: boolean } { name: "darwin/arm64", predicate: "\"GOOS=darwin\" && \"GOARCH=arm64\"", want: true }, struct { name: string, predicate: string, want: boolean } { name: "linux/arm64", predicate: "\"GOOS=linux\" && \"GOARCH=arm64\"", want: false }, struct { name: string, predicate: string, want: boolean } { name: "darwin/amd64", predicate: "\"GOOS=darwin\" && \"GOARCH=amd64\"", want: false } } {
        t.run(test.name, function(t_1: &testing::T) {
            let (match, err) = parse_predicate(test.predicate)
            if err != nil {
                t_1.fatal(err)
            }
            let issue = &Issue { number: 1, predicate: test.predicate, matches: match }
            let claimed = claim_stacks(([&Issue]) { issue }, stacks)
            {
                let got = claimed[stack_id(STACK)] == issue
                if got != test.want {
                    t_1.errorf("claimStacks with predicate %q claimed stack: %t, want %t", test.predicate, got, test.want)
                }
            }
        })
    }
}
