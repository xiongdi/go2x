# go2x

一次性的 Go 项目 → X 项目源码翻译器。输入一个 Go 模块目录，输出目录结构、模块文件、文件名、导入路径与标识符命名全部符合 X 0.0.3 约定、可直接通过 `x test` 的 X 项目。

翻译器是一个**纯 Go（仅标准库）**项目：使用 `go/parser`、`go/ast`、`go/token` 解析 Go 源码并转换为 X 解析器兼容的 JSON AST 结构（snake_case 字段、数字 token/位置），其余翻译逻辑全部在 Go 内部完成，不依赖 Python、外部可执行文件或任何第三方模块。

## 快速开始

需要 Go 1.27.5（与上游锁定版本一致；使用了 `go/ast.BasicLit.ValueEnd`）。

```bash
# 构建 CLI
go build -o go2x .

# 翻译一个 Go 项目
./go2x translate path/to/go-project path/to/x-project

# 指定 X 工具链根目录（默认 $XROOT 或 C:/Users/ixion/workspace/x-lang）
./go2x translate src dst --xroot C:/Users/ixion/workspace/x-lang

# 覆盖模块路径
./go2x translate src dst --module example.com/newmod

# 禁用手补丁叠加层（只做普通翻译）
./go2x translate src dst --no-patches

# 输出 Go 文件的 X 兼容 JSON AST
./go2x ast path/to/file.go

# 运行全部夹具回归验证（翻译 + x test；tree 额外 x test ./... 和 x run ./app）
go run ./tools/verify --xroot C:/Users/ixion/workspace/x-lang

# 单元测试 / 静态检查
go test ./...
go vet ./...
```

也可以不显式构建：`go run . translate src dst ...`。

手动运行测试需要指向本地 X 工具链：

```bash
export XROOT=C:/Users/ixion/workspace/x-lang XTOOLCHAIN=local CGO_ENABLED=0
unset GOROOT GOCACHE GOTOOLCHAIN GOENV
cd path/to/x-project && $XROOT/bin/x.exe test . -count=1
```

## 手补丁归档（patches/）

`patches/` 包把已经人工修正的 X 输出以 `//go:embed manifest.json all:files` 的方式编译进 go2x 二进制。`go2x translate` 在正常翻译结束后，会把清单中 `source` 存在于输入 Go 源树的归档文件**逐字节**（不做换行转换、不做文本变换）写入 `dstRoot/target`，目录不存在时自动创建；归档条目会覆盖同路径的生成文件。这样翻译 Go 源码树（尤其是 golang/go → x-lang）只需一条命令，无需再手工回贴修正。

- 清单格式：`{"patches":[{"source":"<Go srcRoot 相对路径>","target":"<X dstRoot 相对路径>","file":"<patches/files 相对路径>"}]}`；`target` 为空时由 `packages.RenameRelPath(source)` 推导。
- 加载即校验：拒绝绝对路径、盘符路径、反斜杠、`.`、空路径段和 `..` 逃逸；JSON 损坏或归档文件缺失会返回明确错误。
- CLI 输出包含补丁计数：`translated: N package(s), M file(s), K module(s), P patch(es)`。
- `--no-patches` 跳过叠加层；`tools/verify` 的夹具验证也使用该模式，避免把工具链归档写进无关夹具。
- 归档来源、现有条目分组和新增条目的步骤见 [`patches/README.md`](patches/README.md)。

## 已验证结果

`go run ./tools/verify` 对 9 个夹具项目执行「翻译 → 编译 → 运行测试」，全部通过；与重构前 Python 实现的金标输出逐字节一致（9 个夹具的全部输出文件）：

| 夹具 | 来源/覆盖点 | 结果 |
|------|-------------|------|
| `ring` | X/Go 标准库 container/ring | PASS |
| `hex` | 标准库 encoding/hex（含表驱动测试） | PASS |
| `list` | 标准库 container/list | PASS |
| `utf8` | 标准库 unicode/utf8 | PASS |
| `heap` | 标准库 container/heap | PASS |
| `csv` | 标准库 encoding/csv | PASS |
| `bits` | 标准库 math/bits（泛型/位运算/常量） | PASS |
| `features` | 自写综合特性夹具（iota、嵌入、接口、类型开关、泛型、map/slice/string、channel/select、标签/goto、位运算、fallthrough、闭包、命名返回值等） | PASS |
| `tree` | 多包模块 `example.com/tree`，验证 `go`→`x`、`gofmt`→`xfmt` 目录/导入重写，`x test ./...` 通过且 `x run ./app` 输出 `HI 3 9` | PASS |

## 翻译内容

- **项目与模块**
  - `go.mod` → `x.mod`（保留 module 路径，`go <ver>` / `toolchain` 转为 `x 0.0.3`）；`go.sum` → `x.sum`；`go.work` → `x.work`
  - 形式路径映射（`internal/packages.RenameRelPath`）：路径段 `go` → `x`、`gofmt` → `xfmt`（`vendor/` 与 `testdata/` 子树内保留字面目录名）；`cgo` → `cx`（保留 `gccgo`、`gcgort`）；`go.mod`/`go.sum`/`go.work` → `x.mod`/`x.sum`/`x.work`；`.go` → `.x`；目录 `go/`、`gofmt/`、`cgo/` 同步改名
  - 模块内导入路径按新目录重写；标准库 `go/...` → `x/...`、`cmd/go` → `cmd/x`、`cmd/gofmt` → `cmd/xfmt`
  - 非 Go 文件原样复制（含隐藏文件与 `testdata`/`vendor` 夹具）；无法解析/发射的 Go 源文件（如故意语法错误的负向测试）原样保留为 `.x` 以保持与上游树的 1:1 形式结构
- **命名与风格**
  - 函数/方法/变量/字段/局部变量/参数 → `snake_case`；常量 → `UPPER_SNAKE_CASE`；类型/类型参数 → `PascalCase`
  - 导出声明加 `export`；结构体导出字段加 `export`，未导出嵌入字段/接口方法使用 `private` 或普通声明
  - X 关键字/内建类型冲突名转义；标准库保留类型名映射（如 `Error` → `ErrorValue`、`String` → `StringValue`、`Float` → `FloatValue` 等）；与内建函数冲突的函数加 `_val`
  - 包级变量根据是否被修改决定 `let` / `let mutable`；结构体字段与方法重名时字段加 `_field` 后缀
- **类型系统**
  - `*T` → `&T`，`[]T` → `[T]`，`[N]T` → `[T; N]`，`map[K]V` → `{K: V}`，`chan T` → `Channel<T>`
  - 类型声明 `type T ...` → `newtype T = ...`，别名 `type T = U` → `alias T = U`
  - 函数类型 `(a T) R` → `(a: T) -> R` / `-> (R1, R2)`；可变参数 `...T` → `name: [T]...`
  - `interface{}` → `any`；`error` → `Error`；`complex64`/`complex128` 保持原名，内置整数/浮点/字符/bool 映射
  - 泛型类型参数 `<T: Comparable>`、联合约束 `integer | string`、内联匿名 struct/interface 类型
- **语句与表达式**
  - `if init; cond` 包装为块 + `if`；三段 `for` 转 `while` 并保证 `continue` 先执行 post；范围循环按 slice/map/string/integer/channel 分类翻译；`for {}` → `loop {}`
  - `switch` → `when ... is { ... }`，多值分支用逗号 `1, 2, 3 =>`（`|` 只用于类型联合和按位或）、支持 `default`、`fallthrough` 展开
  - 类型开关 → `when x is type { T as v => ... }`，按分支使用情况生成绑定
  - 标签使用普通标识符：`label outer:` / `break outer` / `continue outer` / `jump outer`
  - 有界切片统一 `a[lo..<hi]`；`for` 半开/闭区间使用 `..<` / `..=`；复合类型前缀不加括号：`{K: V}::new()`、`[T]::with_length(0)`
  - `select` → `wait race { recv/send => ... }`；`go f()` / `go func() { ... }()` → `concurrently { ... }`
  - 二元表达式按 X 优先级完整加括号；`&^` → `& ~` 并对无类型常量按左侧类型转换
  - 转换 `(x as T)`、断言 `assert_as<T>(x)` / `try_as<T>(x)`、三索引切片模拟、复合字面量（含按字段顺序的位置字面量）、`make/new/append/copy/delete/len/cap` 内建映射
  - 命名返回值按作用域扫描实际使用情况生成局部变量或零值；`//go:` 指令转 `//x:`，`//go:linkname` 本地符号同步重命名
  - 只对会被重新赋值的局部变量/参数/接收者声明 `mutable`（字段、元素写入和指针修改不需要 `mutable`）；`_ = expr` 等空标识符处理

## 目录结构

```
go.mod                      module go2x（仅标准库，无第三方依赖）
main.go                     CLI 入口（translate / ast 子命令）
internal/
  naming/                   命名转换、关键字/内建名转义、唯一名分配
  xast/                     Go 源码解析（go/parser）→ X 兼容 JSON AST 结构
  packages/                 包/项目扫描、模块路径重写、X 标准库符号扫描
  emitter/                  类型/表达式/语句/声明到 X 源码的发射器
  project/                  项目级翻译、文件复制、路径重写、x.mod 生成、叠加层应用
patches/                    内嵌手补丁归档（manifest.json + files/）
tools/verify/               夹具回归校验命令（翻译 + x test）
fixtures/                   9 个可翻译并通过 X 测试的 Go 夹具项目
```

## 已知限制（如实说明）

- **不是对所有 Go 项目的字面 100% 保证**：已针对上表 9 个真实/综合夹具完成翻译并通过测试；涵盖常见 Go 语言子集（含泛型、channel/select、反射以外的标准库常用结构），但未覆盖的边角特性可能导致失败，需要按实际项目补充翻译规则。
- **cgo / 汇编 / `//go:linkname` 深层语义 / `//go:embed` / `unsafe` 指针运算 / 构建标签条件多平台文件**未做专门处理；cgo 的 `import "C"` 不会转换为可用的 X 外部调用，汇编文件虽会复制但不改扩展名语义。
- **外部第三方依赖**：翻译器不会下载依赖；本地模块包会一并翻译，其余导入按 X 标准库符号扫描，若导入路径不存在对应 X 标准库或本地模块则无法解析。
- **标准库夹具自引用说明**：`bits` 等夹具从标准库抽取为独立模块时，已把测试中的标准库导入改为指向本模块翻译产物；`tree` 的 app 验证本地模块导入。
- **构建缓存/ mtime 兼容处理**：当前预构建 X 工具链的模块索引对最近约 2 秒内修改的 `.x` 文件存在回退缺陷，刚翻译完立即 `x test`/`x run` 可能报 `cannot find package`。`project` 翻译完成后会将生成文件 mtime 回拨 5 秒以规避该问题；手工编辑翻译产物后若立刻运行 X 命令，仍可能受工具链本身影响。
- **平台换行**：与 Python 原实现一致，在 Windows 上生成的文本文件使用 CRLF，其他平台使用 LF；非 Go 文件复制保留原始字节与时间戳。
