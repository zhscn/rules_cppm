# 检查、BXL 与排错

## 检查与修复

使用项目选择的 LLVM。格式检查按手写源文件和头文件运行，lint 按配置后的手写翻译单元运行。Buck2 按输入变化重用动作结果。无需为了增量检查先筛选 Git diff。

```sh
./buck2 run '//app:app[fmt][main.cc]' -- --diff
./buck2 run '//app:app[lint][main.cc]' -m release
./buck2 run '//app:app[lint-deps]' -m release
./buck2 build '//app:app[lint]' --show-full-simple-output
./buck2 build //app:app --enable-optional-validations cpp_fmt
./buck2 build //app:app -m release --enable-optional-validations cpp_lint
```

- `[fmt]`、`[lint]`、`[check-all]` 检查本目标。`[lint-deps]`、`[check-all-deps]` 覆盖选定配置下的模块依赖。CI 上在普通构建中启用可选校验。Buck2 还会运行参与构建的依赖自身注册的校验。
- 规则优先读取目标显式声明的 `format_config`、`lint_config`，其次读取包内的 `.clang-format`、`.clang-tidy`，然后使用 `cpp_config` 提供的共享配置。模板的默认文件是 `buck/config/.clang-format` 和 `buck/config/.clang-tidy`。自定义 `PACKAGE` 给多个 cell 共享配置时，用 `get_root_cell_name() + "//:style"` 这样的完整标签定位根项目的文件。检查实际声明的文件，避免假定工具会逐级查找所有父目录配置。
- 多目标操作可使用与本地规则版本匹配的 `cxx-check`。它从工作区根目录调用 Buck2，先看 `BUCK2`，然后尝试 `./buck2` 和 PATH。命令行选项写在第一个目标之前。

```sh
cxx-check fmt --diff //app:app //math:math
cxx-check lint --deps -m release //app:app
cxx-check all --json --deps -m release //app:app
```

退出码 0 表示无诊断，1 表示有待处理的问题，2 表示参数、工具执行或读取报告失败。若任务允许直接修复，先运行 `cxx-check lint --fix --deps -m release //app:app`，随后对允许修改的包运行 `cxx-check fmt --fix //app:app`，核对 diff 并复查。注意 `--deps` 也会扩大可编辑文件范围。不要复用编辑前的字节偏移或手工改写生成文件。

模块静态检查可用 `cmk modules check //app:app -m debug -m asan --strict-names`，按实际构建顺序传入 modifier。`--advisory` 提供依赖和可见性建议，`--json` 输出报告。省略目标时 cmk 会在 Buck2 工程中发现模块库和应用。混合工程请显式传入目标，目录参数会选择 CMake 布局检查。生成清单时可能执行生成源码的动作。

项目注册 `module_checker` 后可构建根目标的 `[module-check]`。也可以生成清单给独立检查器。开发仓库包含 `cmd/cxx-check`，需要时可在那里用 `go build -o "$tool_dir/cxx-check" ./cmd/cxx-check`（先将 `tool_dir` 设为临时目录的绝对路径）构建，再回到消费工程运行。

```sh
manifest=$(./buck2 build '//app:app[module-sources]' --show-full-simple-output)
cxx-check modules "$manifest"
```

## BXL 与编辑器

`[compilation-database]` 和 `[full-compilation-database]` 都只列出当前模块目标的命令，路径以工作区为基准。索引整个应用时用 Prelude 的 BXL 命令，它会遍历配置后的依赖图，包含普通 C++ 目标、生成源文件和模块单元。把 `root` 换成工程的根 cell 名。命令输出数据库路径，Buck2 同时准备导入的 BMI。编译命令中的 `@文件` 可能嵌套引用其他响应文件，检查参数时按 `directory` 展开。

```sh
./buck2 bxl prelude//cxx/tools/compilation_database.bxl:generate -m release -- \
  --targets root//app:app --recursive true
```

下面的 IDE 入口输出 JSON，包含配置后的目标及相对工作区根目录的产物路径。配置参数写在 `--` 之前，BXL 脚本参数写在之后。

```sh
./buck2 bxl rules_cpp//tools:ide.bxl:prepare -- --file app/main.cc
./buck2 bxl rules_cpp//tools:ide.bxl:prepare -m release -- --target root//app:app --file main.cc
./buck2 bxl rules_cpp//tools:ide.bxl:impact -- --target root//app:app
./buck2 bxl rules_cpp//tools:check.bxl:lint -m release -- --target //app:app --deps true
```

省略 `--target` 时，`prepare` 按工作区相对路径查找唯一 owner。文件由多个目标共享或由规则生成时，给出目标和计划中的包内路径。检查类 BXL 入口提供报告路径，判断是否通过时读取报告，或用 `run`、`cxx-check` 或可选校验。

## 排查失败与重建

1. **目标或属性不存在**。核对当前 cell、包边界、BUCK 的 `load` 位置和规则版本。用 `targets` 找标签，用 `uquery` 查 owner。只有需要看到配置结果时才用同一组 `-m` 执行 `cquery`。
2. **同一库表现不同**。比较 `./buck2 cquery //math:math` 和 `./buck2 cquery 'deps(//app:app, 1)'` 中该库的配置标识，再对照对应根目标的编译数据库。不要只看包内默认值。
3. **扫描、编译或 BMI 失败**。用 `[plan]` 的 `imports`、`providers`、`inputs` 和 `reason` 核对依赖边、可见性和 BMI 生成决策。Clang 在加载 BMI 时诊断配置冲突。在 Prelude 导出的递归编译数据库中对比提供者和导入者的完整参数，检查目标局部选项、继承的预处理宏和项目配置。`toolchains//:doctor` 显示工具链选项，标准库模块的命令可通过 `./buck2 log what-ran` 查看。
4. **链接或运行失败**。检查提供符号的对象和归档是否进入最终链接，是否混入另一份实现，以及部署目录里是否存在实际加载的共享库。若应用通过 `export import` 调用另一模块的函数，核对中间目标的 [`exported_deps`](deps.md#谁能使用这个依赖)。
5. **增量行为异常**。`./buck2 aquery 'deps(//app:app)'` 查询动作图，`[impact]` 显示潜在传播路径。用两次相同目标及配置的 Build ID 检查实际执行与产物差异。

```sh
./buck2 log what-ran --trace-id "$after" --skip-cache-hits
./buck2 log diff action-divergence --trace-id1 "$before" --trace-id2 "$after"
```

执行动作和产物变化是两个问题。例如编辑注释可能触发扫描和编译，得到相同对象，链接就能复用。先找首个变化的输入和命令。切换 LLVM 时使用独立的版本目录并更新 `[rules_cpp] llvm_prefix`。如果原地替换了工具链、符号链接指向或系统头文件，保留诊断日志后运行 `./buck2 clean`。

## 开发 rules_cpp

确认当前目录是规则开发仓库。公共入口为 `buck/rules_cpp/defs.bzl`，模板策略在 `buck/config/` 与 `buck/toolchains/`，模块工具链接口在 `buck/rules_cpp/toolchain.bzl`，规划、编译和链接分别查看 `graph.bzl`、`modules.bzl`、`compile.bzl` 和 `native.bzl`。修改 provider 时核对模块消费者、作用域和 Prelude 链接行为。

`tests/integration.py` 会创建独立消费工程。设置 `LLVM_PREFIX` 为完整 LLVM 的安装前缀，并让 PATH 包含 DotSlash、CMake 和 Ninja。按修改范围先选专项测试。修改模板时实际创建并构建一个新工程。

```sh
export BUCK2="$PWD/buck2"
python3 tests/integration.py Project.test_starter Project.test_project_config Project.test_independent_toolchain
python3 tests/integration.py Project.test_source_cell_starter Project.test_source_cell_diamond
python3 tests/integration.py Project.test_vendor_sources Project.test_patched_module
python3 tests/integration.py Project.test_prelude_git_fetch Project.test_local_archive Project.test_archive_recipe
python3 tests/integration.py Project.test_package_entry_points Project.test_module_link_modes
python3 tests/integration.py Project.test_reexported_module_link Project.test_shared_inline_link
python3 tests/integration.py Project.test_inline_test_modifiers Project.test_optional_public_header
python3 tests/integration.py Project.test_prelude_toolchain Project.test_clang_import_diagnostic
go test ./...
python3 -m unittest discover -s tests
python3 tests/ci.py
```

核对当前仓库的 `.github/workflows/compat.yml` 和 `tests/ci.py`。本地矩阵不包含 RocksDB 源码构建和 GCC 16 专项。用 `RULES_CPP_GCC=1 BUCK2="$PWD/buck2" python3 tests/integration.py -k test_gcc` 单独验证 GCC。没有对应环境时分别说明未验证的部分。
