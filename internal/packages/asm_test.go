package packages

import (
	"strings"
	"testing"
)

func TestAssemblyTranslation(t *testing.T) {
	pm := NewPackageModel("main", ".", "")
	pm.Types["g"] = &TypeInfo{
		GoName: "g", XName: "G_1", Kind: "struct",
		FieldByGo: map[string]*FieldInfo{
			"stack":      {GoName: "stack", XName: "stack"},
			"cgoCallers": {GoName: "cgoCallers", XName: "cx_callers"},
		},
	}
	pm.Types["stack"] = &TypeInfo{
		GoName: "stack", XName: "Stack", Kind: "struct",
		FieldByGo: map[string]*FieldInfo{
			"lo": {GoName: "lo", XName: "lo"},
		},
	}
	pm.Types["m"] = &TypeInfo{
		GoName: "m", XName: "M_1", Kind: "struct",
		FieldByGo: map[string]*FieldInfo{
			"mOS": {GoName: "mOS", XName: "MOS", Embedded: true},
		},
	}
	pm.Types["mOS"] = &TypeInfo{GoName: "mOS", XName: "MOS", Kind: "struct"}
	pm.Types["machTimebaseInfo"] = &TypeInfo{GoName: "machTimebaseInfo", XName: "MachTimebaseInfo", Kind: "struct"}
	pm.Decls["stackGuard"] = &DeclInfo{GoName: "stackGuard", XName: "STACK_GUARD", Kind: "const"}
	src := strings.Join([]string{
		`MOVQ g_stack+stack_lo(g), SP`,
		`MOVQ m_mOS(X0), X1`,
		`MOVQ (g_stack + m_mOS)(X0), X1`,
		`CMPB $const_stackGuard, AX`,
		`SUBQ $(machTimebaseInfo__size), SP`,
		`TEXT ·RewindAndSetgid(SB), $0-0`,
		`CALL runtime·callCgoSigaction(SB) // asmcgocall`,
		`#include "cgo/abi_amd64.h"`,
		`MOVD $runtime·m0+m_mOS(SB), R0`,
		`CALL internal∕cpu·X86+const_stackGuard(SB)`,
	}, "\n")
	got := NewAssemblyTranslator().Translate(src, pm)
	for _, want := range []string{
		`G_1_stack+Stack_lo(g)`,
		`M_1_MOS(X0)`,
		`G_1_stack + M_1_MOS`,
		`$const_STACK_GUARD`,
		`MachTimebaseInfo__size`,
		`TEXT ·RewindAndSetgid(SB)`,
		`runtime·callCxSigaction(SB) // asmcxcall`,
		`#include "cx/abi_amd64.h"`,
		`runtime·m0+M_1_MOS(SB)`,
		`internal∕cpu·X86+const_STACK_GUARD(SB)`,
	} {
		if !strings.Contains(got, want) {
			t.Errorf("translated assembly missing %q:\n%s", want, got)
		}
	}
	// gccgo/gcgort names must never be rewritten by the cgo -> cx rename.
	preserve := "// gccgo gcgort\n"
	if out := NewAssemblyTranslator().Translate(preserve, nil); out != preserve {
		t.Errorf("gccgo/gcgort were rewritten: %q", out)
	}
}
