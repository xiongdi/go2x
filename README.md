# go2x

一次性的 Go 项目 → X 项目源码翻译器。输入一个 Go 模块目录，输出目录结构、模块文件、文件名、导入路径与标识符命名全部符合 X 0.0.2 约定、可直接通过 `x test` 的 X 项目。

翻译器本身是一个独立的 Python 3 项目（仅标准库），只通过 `astjson.exe` 调用 X 侧解析器获取 Go 源码的 AST（JSON），其余翻译逻辑全部在 Python 中完成。

## 快速开始

```bash
# 翻译一个 Go 项目
python go2x.py translate path/to/go-project path/to/x-project

# 指定 X 工具链根目录（默认 $XROOT 或 C:/Users/ixion/workspace/x-lang）
python go2x.py translate src dst --xroot C:/Users/ixion/workspace/x-lang

# 覆盖模块路径
python go2x.py translate src dst --module example.com/newmod

# 运行全部夹具回归验证（翻译 + x test；tree 额外 x test ./... 和 x run ./app）
python tools/verify.py
```

手动运行测试需要指向本地 X 工具链：

```bash
export XROOT=C:/Users/ixion/workspace/x-lang XTOOLCHAIN=local CGO_ENABLED=0
unset GOROOT GOCACHE GOTOOLCHAIN GOENV
cd path/to/x-project && $XROOT/bin/x.exe test . -count=1
```

## 已验证结果

`python tools/verify.py` 对 9 个夹具项目执行「翻译 → 编译 → 运行测试」，全部通过：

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
  - `go.mod` → `x.mod`（保留 module 路径，`go <ver>` / `toolchain` 转为 `x 0.0.2`）；`go.sum` → `x.sum`；`go.work` → `x.work`
  - 路径段重命名：`go` → `x`、`gofmt` → `xfmt`；`.go` → `.x`；目录 `go/`、`gofmt/` 同步改名
  - 模块内导入路径按新目录重写；标准库 `go/...` → `x/...`、`cmd/go` → `cmd/x`、`cmd/gofmt` → `cmd/xfmt`
  - 非 Go 文件原样复制（跳过隐藏文件、vendor/testdata 等规则见 `go2x/packages.py`）
- **命名与风格**
  - 函数/方法/变量/字段/局部变量/参数 → `snake_case`；常量 → `UPPER_SNAKE_CASE`；类型/类型参数 → `PascalCase`
  - 导出声明加 `export`；结构体导出字段加 `export`，未导出嵌入字段/接口方法使用 `private` 或普通声明
  - X 关键字/内建类型冲突名转义；标准库保留类型名映射（如 `Error` → `ErrorValue`、`String` → `StringValue`、`Float` → `FloatValue` 等）；与内建函数冲突的函数加 `_val`
  - 包级变量根据是否被修改决定 `let` / `let mutable`；结构体字段与方法重名时字段加 `_field` 后缀
- **类型系统**
  - `*T` → `&T`，`[]T` → `[T]`，`[N]T` → `[T; N]`，`map[K]V` → `{K: V}`，`chan T` → `Channel<T>`
  - 函数类型 `(a T) R` → `(a: T) -> R` / `-> (R1, R2)`；可变参数 `...T` → `name: [T]...`
  - `interface{}` → `any`；`error` → `Error`；内置整数/浮点/复数/字符/bool 映射
  - 泛型类型参数 `<T: Comparable>`、联合约束 `integer | string`、内联匿名 struct/interface 类型
- **语句与表达式**
  - `if init; cond` 包装为块 + `if`；三段 `for` 转 `while` 并保证 `continue` 先执行 post；范围循环按 slice/map/string/integer/channel 分类翻译；`for {}` → `loop {}`
  - `switch` → `when ... is { ... }`，支持多值分支、`default`、`fallthrough` 展开、标签 break/continue
  - 类型开关 → `when x is { T as v => ... }`，按分支使用情况生成绑定
  - `select` → `wait race { recv/send => ... }`；`go f()` → `concurrently { f() }`
  - 二元表达式按 X 优先级完整加括号；`&^` → `& ~` 并对无类型常量按左侧类型转换
  - 转换 `(x as T)`、断言 `assert_as<T>(x)` / `try_as<T>(x)`、三索引切片模拟、复合字面量（含按字段顺序的位置字面量）、`make/new/append/copy/delete/len/cap` 内建映射
  - 命名返回值按作用域扫描实际使用情况生成局部变量或零值；`//go:` 指令转 `//x:`，`//go:linkname` 本地符号同步重命名
  - 所有局部变量/参数/接收者统一声明 `mutable` 以规避可变性分析遗漏；`_ = expr` 等空标识符处理

## 目录结构

```
go2x.py          CLI 入口（translate / ast 子命令）
astjson.exe            由 X 工具链构建的 AST→JSON 桥（读取 .go 源文件文本）
astjson/main.go        桥源码（使用 X parser 的 go 语法解析能力输出 JSON AST）
x.mod                  构建 astjson 用的 X 模块声明
go2x/
  naming.py            命名转换、关键字/内建名转义、唯一名分配
  astnodes.py          Go AST JSON 节点分类与 token 映射
  packages.py          包/项目扫描、模块路径重写、X 标准库符号扫描
  emitter.py           类型/表达式/语句/声明到 X 源码的发射器
  project.py           项目级翻译、文件复制、路径重写、x.mod 生成
tools/verify.py        夹具回归校验脚本
fixtures/              9 个可翻译并通过 X 测试的 Go 夹具项目
```

### 重建 astjson.exe

```bash
cd go2x
export XROOT=C:/Users/ixion/workspace/x-lang XTOOLCHAIN=local CGO_ENABLED=0
$XROOT/bin/x.exe build -o astjson.exe ./astjson
```

## 已知限制（如实说明）

- **不是对所有 Go 项目的字面 100% 保证**：已针对上表 9 个真实/综合夹具完成翻译并通过测试；涵盖常见 Go 语言子集（含泛型、channel/select、反射以外的标准库常用结构），但未覆盖的边角特性可能导致失败，需要按实际项目补充翻译规则。
- **cgo / 汇编 / `//go:linkname` 深层语义 / `//go:embed` / `unsafe` 指针运算 / 构建标签条件多平台文件**未做专门处理；cgo 的 `import "C"` 不会转换为可用的 X 外部调用，汇编文件虽会复制但不改扩展名语义。
- **外部第三方依赖**：翻译器不会下载依赖；本地模块包会一并翻译，其余导入按 X 标准库符号扫描，若导入路径不存在对应 X 标准库或本地模块则无法解析。
- **标准库夹具自引用说明**：`bits` 等夹具从标准库抽取为独立模块时，已把测试中的标准库导入改为指向本模块翻译产物；`tree` 的 app 验证本地模块导入。
- **构建缓存/ mtime 兼容处理**：当前预构建 X 工具链的模块索引对最近约 2 秒内修改的 `.x` 文件存在回退缺陷，刚翻译完立即 `x test`/`x run` 可能报 `cannot find package`。`translate_project` 在输出完成后会将生成文件 mtime 回拨 5 秒以规避该问题；手工编辑翻译产物后若立刻运行 X 命令，仍可能受工具链本身影响。
- **`astjson.exe` 是 Windows 可执行文件**；在其他平台需用对应 X 工具链重新构建 `astjson/main.go`。
