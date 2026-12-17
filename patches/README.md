# patches — 手补丁叠加层

`patches/` 是 go2x 编译进二进制的「手补丁」归档。`go2x translate` 正常翻译完成后，会把这里归档的最终 X 文件逐字节覆盖到翻译产物上，因此人工修正过的输出不再需要每次翻译后手工回贴：一个 `go2x translate` 命令即可得到可测试的 X 项目。

归档通过 `//go:embed manifest.json all:files` 嵌入（见 `patches.go`），不依赖运行目录，也不依赖外部文件。

## 来源与快照

- 条目对应 X 0.0.3 工具链（`x-lang`）中已经手工修正并通过验证的 X 文件。
- `source` 是上游 golang/go 仓库的相对路径，用于溯源；`target` 是当前 x-lang 仓库的相对路径，也是翻译产物中的覆盖位置。
- x-lang 的目录已重命名（`src/go` → `src/x`，`.go` → `.x`），所以 `source` 路径通常不在 x-lang 工作树中存在，它只标识上游文件。
- `files/` 下的内容是 **2026-12-16 从 x-lang 对应 `target` 路径原样复制的快照**（共 781 条），保持当时的字节内容和换行符（源文件已统一为 LF）。不要对它们运行 gofmt，也不要做换行转换。
- 覆盖仅在 `source` 存在于输入 Go 源树时生效（`patches.ApplyForSource`），因此把同一份内嵌归档用于无关项目时不会误写文件。

## 清单格式

`manifest.json`：

```json
{
  "patches": [
    { "source": "<相对 Go srcRoot 的路径>", "target": "<相对 X dstRoot 的路径>", "file": "<相对 patches/files 的路径>" }
  ]
}
```

- `module`（可选）：模块路径（源树 `go.mod` 的 `module` 行，如 `golang.org/x/sync`）。设置后仅当输入源树声明的模块路径与之一致时才应用；省略表示不按模块限定（现有 golang/go 标准库归档都是省略形式）。用于把同一份归档安全地复用到多个 Go 仓库。
- `target` 可以为空；此时由 `packages.RenameRelPath(source)` 推导（例如 `src/go/build/read.go` → `src/x/build/read.x`）。
- `file` 是归档内容相对 `patches/files/` 的路径。golang/go 归档的命名方案是镜像 `target`：`patches/files/src/x/build/read.x`；其他仓库（带 `module` 的条目）放在模块目录下，如 `patches/files/golang.org/x/sync/errgroup/errgroup.x`，避免不同仓库同名 `target` 冲突。`file` 必须是唯一的。
- 加载时会校验每个条目：`source`/`file` 不能为空；`module`（若非空）与 `source`/`target`（含推导结果）必须是干净的相对路径，拒绝绝对路径、Windows 盘符路径、反斜杠、`.`、空路径段和任何 `..`；`file` 指向的嵌入文件必须存在且不是目录。JSON 损坏或文件缺失都会返回明确错误。

## 现有条目

`manifest.json` 共 794 条，按来源可分为：

- `src/go/{build,doc,format,parser,printer,types}/**` 与对应 `testdata/**`：`go/*` 包测试与夹具的手工修正输出（Go 语法夹具保留在 `.x` 路径中供 Go parser 测试使用）。
- `src/go/internal/{gcimporter,gccgoimporter,srcimporter}/testdata/**`、`src/internal/types/testdata/**`、`src/cmd/compile/internal/{syntax,types2}/testdata/**`：编译器前端与类型检查器测试夹具（含 47 个手工翻译的故意错误夹具）。
- `src/cmd/compile/internal/{syntax,types2}/**`：测试辅助代码适配（虚拟 `.go` 文件名、跳过 X-only 夹具、X 命名与导入路径）。
- `src/cmd/compile/internal/types2/testdata/**`、`src/x/{parser,types,doc,printer,format,build}/**`：X 标准库 go 包测试辅助与夹具。
- `src/runtime/**`：`traceback.x` 对 bootstrap 链接器 `cxcallback` 名称的兼容；`testdata/testprog`、`testdata/testgoroutineleakprofile`、`testdata/testsynctest` 的 X 命名/类型别名/汇编符号修正；运行时测试期望的 snake_case 适配。
- `src/internal/trace/**`：trace 测试夹具与测试期望修正（行号、符号名）。
- `src/internal/types/errors`、`src/runtime/metrics`、`src/crypto/internal/fips140test`：生成文档与测试期望修正。
- `src/cmd/{compile,cover,internal,x}/**`、`src/{net,runtime,crypto/tls,syscall,text/template}/**`：X 0.0.3 工具链自举与全量测试适配（snake_case 字段/符号名兼容、嵌入字段解析、cover 输出与 JSON 键、IPv6 回环探测、测试期望与 bogo shim 标志补齐）。

完整映射以 `manifest.json` 为准。分组说明（JSON 不支持注释，因此在这里说明）：每条记录的 `source` 来自 golang/go 1.27.5 源码树，`target` 为 x-lang 路径，`files/<target>` 是该文件最终快照。

## 如何新增或更新条目

1. 在目标仓库的 X 产物中完成手工修正并验证通过，确认文件达到最终状态。
2. 将对应 `target` 文件原样复制到归档路径（目录不存在则创建）：golang/go 条目放 `patches/files/<target>`；其他仓库条目放 `patches/files/<module>/<target>`。不要用会转换换行的编辑器或脚本处理归档。
3. 在 `manifest.json` 的 `patches` 中追加 `source`/`target`/`file`；其他仓库条目还必须写明 `"module": "<模块路径>"`；`target` 可省略以使用推导值。
4. 运行 `go test ./...` 和 `go vet ./...`。测试会校验内嵌归档的完整性、路径安全、模块作用域和覆盖行为。
5. 提交时保持 `manifest.json` 与代码为 LF；`patches/files/` 保持与对应 X 源文件逐字节一致。

## 禁用叠加层

```bash
go2x translate <src-dir> <dst-dir> --no-patches
```

`--no-patches` 只跳过手补丁归档，正常翻译不受影响；CLI 输出的 `patch(es)` 计数在禁用时为 0。
