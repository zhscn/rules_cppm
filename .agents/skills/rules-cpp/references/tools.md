# 检查、BXL 与排错

## 检查与修复

用 `cmk check --help` 确认本机版本支持 Buck2。cmk 自带 BXL 脚本，使用本地 Git bundle 为当前命令加载工具。无需向工程复制脚本或注册 cell。按 `BUCK2`、工程根目录下的 `./buck2`、PATH 的顺序选择 Buck2。

在 rules_cpp 工程中，普通 C++ 与模块目标都能参与检查。格式检查按手写文件执行，lint 需要 Clang 配置和头文件依赖跟踪。用 Buck2 标签时默认只读。

从源码所在目录向上查找 `.clang-format` 或 `_clang-format`、`.clang-format-ignore` 和 `.clang-tidy`。模板在工程根目录提供共享配置。子目录要继承父级设置时，在格式配置中写 `BasedOnStyle: InheritParentConfig`，在 lint 配置中写 `InheritParentConfig: true`。若 clang-tidy 提示没有启用检查，先核对 `.clang-tidy` 中的 `Checks`。用目标标签控制范围，Buck2 工程无需添加 `cmk.yaml`。

```sh
cmk fmt --diff //app:app //math:math
cmk lint --deps -m release //app:app
cmk check --json --deps -m release //app:app
```

退出码 0 表示无诊断，1 表示有待处理的问题，2 表示参数、工具执行或读取报告失败。若任务允许直接修复，先运行 `cmk lint --fix --deps -m release //app:app`，随后对允许修改的包运行 `cmk fmt --fix //app:app`，核对 diff 并复查。注意 `--deps` 也会扩大可编辑文件范围。不要复用编辑前的字节偏移或手工改写生成文件。

模块静态检查可用 `cmk modules check //app:app -m debug -m asan --strict-names`，按实际构建顺序传入 modifier。`--advisory` 提供依赖和可见性建议，`--json` 输出报告。省略目标时 cmk 会在 Buck2 工程中发现模块库和应用。混合工程请显式传入目标，目录参数会选择 CMake 布局检查。cmk 通过 BXL 读取 `ModuleCompilationInfo.graph`，只请求源码。生成源文件可能触发对应的生成规则。

## BXL 与编辑器

`[compilation-database]` 和 `[full-compilation-database]` 都只列出当前模块目标的命令，路径以工作区为基准。索引整个应用时用 Prelude 的 BXL 命令，它会遍历配置后的依赖图，包含普通 C++ 目标、生成源文件和模块单元。把 `root` 换成工程的根 cell 名。命令输出数据库路径，Buck2 同时准备导入的 BMI。编译命令中的 `@文件` 可能嵌套引用其他响应文件，检查参数时按 `directory` 展开。

```sh
./buck2 bxl prelude//cxx/tools/compilation_database.bxl:generate -m release -- \
  --targets root//app:app --recursive true
```

`cmk prepare` 支持模块单元和普通 Prelude C++ 源文件。`cmk prepare --buck2` 按源文件路径查找唯一 owner。文件由多个目标共享或由规则生成时，给出目标和计划中的包内路径。命令输出单文件编译数据库的绝对路径。`cmk impact` 以 JSON 输出依赖图。

```sh
cmk prepare --buck2 app/main.cc
cmk prepare //app:app main.cc -m release
cmk impact //app:app
```

## 排查失败与重建

1. **目标或属性不存在**。核对当前 cell、包边界、BUCK 的 `load` 位置和规则版本。用 `targets` 找标签，用 `uquery` 查 owner。只有需要看到配置结果时才用同一组 `-m` 执行 `cquery`。
2. **同一库表现不同**。比较 `./buck2 cquery //math:math` 和 `./buck2 cquery 'deps(//app:app, 1)'` 中该库的配置标识，再对照对应根目标的编译数据库。不要只看包内默认值。
3. **扫描、编译或 BMI 失败**。用 `[plan]` 的 `imports`、`providers`、`inputs` 和 `reason` 核对依赖边、可见性和 BMI 生成决策。Clang 在加载 BMI 时诊断配置冲突。在 Prelude 导出的递归编译数据库中对比提供者和导入者的完整参数，检查目标局部选项、继承的预处理宏和项目配置。`toolchains//:doctor` 显示工具链选项，标准库模块的命令可通过 `./buck2 log what-ran` 查看。
4. **链接或运行失败**。检查提供符号的对象和归档是否进入最终链接，是否混入另一份实现，以及部署目录里是否存在实际加载的共享库。若应用通过 `export import` 调用另一模块的函数，核对中间目标的 [`exported_deps`](deps.md#谁能使用这个依赖)。
5. **增量行为异常**。`./buck2 aquery 'deps(//app:app)'` 查询动作图，`cmk impact` 显示潜在传播路径。用两次相同目标及配置的 Build ID 检查实际执行与产物差异。

```sh
./buck2 log what-ran --trace-id "$after" --skip-cache-hits
./buck2 log diff action-divergence --trace-id1 "$before" --trace-id2 "$after"
```

执行动作和产物变化是两个问题。例如编辑注释可能触发扫描和编译，得到相同对象，链接就能复用。先找首个变化的输入和命令。切换 LLVM 时使用独立的版本目录并更新 `[rules_cpp] llvm_prefix`。如果原地替换了工具链、符号链接指向或系统头文件，保留诊断日志后运行 `./buck2 clean`。

## 调试与覆盖率

以下命令适用于提供相应 modifier 的项目模板。从工作区根目录执行。完整示例见[调试与覆盖率文档](https://github.com/zhscn/rules_cpp/blob/main/docs/instrumentation.md)。

- Clang 用 `./buck2 build //app:app '//app:app[dwp]' -m debug -m split_dwarf --show-output`。模板选用 single 模式，完整调试信息留在对象中，Prelude 调用同一套 LLVM 的 `llvm-dwp` 打包。用 `[debuginfo]` 检查原始对象，独立共享库用 `[shared][dwp]`。保持普通依赖的 thin archive 默认值。优化构建加 `-m no_lto`，保持对象路径固定。GCC 模板不支持该模式。
- Clang 覆盖率先创建空目录 `profiles=$(mktemp -d)`，再运行 `./buck2 test //math:math -m debug -m coverage -- --env "LLVM_PROFILE_FILE=$profiles/%m-%p.profraw"`。用 `llvm-profdata merge -sparse` 合并原始数据，向 `llvm-cov` 提供同配置的测试程序及每个插桩共享库的 `-object` 参数。缺少共享库会漏报对应源码。
- GCC 用 `-m coverage` 启用 gcov。构建 `'//math:math[gcno]'` 获取被测模块的编译记录。需要依赖的记录时查看相应的 `cpp_module_binary` 的 `[gcno]`。用 `GCOV_PREFIX` 隔离计数，按目录匹配同一次构建的 `.gcno` 与测试产生的 `.gcda`，再运行 `gcov -t`。
- 两个模板都支持 `-m no_coverage` 和 `-m no_split_dwarf`。缓存命中的测试可能没有新计数。检查实际执行情况，远程测试要另行收集运行数据。

## 开发 rules_cpp

确认当前目录是规则开发仓库。公共入口为 `rules/defs.bzl`，模板策略在 `buck/config/`、`buck/toolchains/` 和 `buck/testing/`，模块工具链接口在 `rules/toolchain.bzl`，规划、编译和链接分别查看 `graph.bzl`、`modules.bzl`、`compile.bzl` 和 `native.bzl`。修改 provider 时核对模块消费者、作用域和 Prelude 链接行为。

`tests/integration.py` 会创建独立消费工程。设置 `LLVM_PREFIX` 为完整 LLVM 的安装前缀，并让 PATH 包含 DotSlash 和 rustc。按修改范围先选专项测试。修改模板时实际创建并构建一个新工程。

```sh
export BUCK2="$PWD/buck2"
python3 tests/integration.py Project.test_starter Project.test_project_config Project.test_independent_toolchain
python3 tests/integration.py Project.test_source_cell_starter Project.test_source_cell_diamond
python3 tests/integration.py Project.test_vendor_sources Project.test_patched_module
python3 tests/integration.py Project.test_prelude_git_fetch Project.test_local_archive
python3 tests/integration.py Project.test_package_entry_points Project.test_module_link_modes
python3 tests/integration.py Project.test_reexported_module_link Project.test_shared_inline_link
python3 tests/integration.py Project.test_inline_test_modifiers Project.test_optional_public_header
python3 tests/integration.py Project.test_prelude_toolchain Project.test_clang_import_diagnostic
python3 -m unittest discover -s tests
python3 tests/ci.py
```

核对当前仓库的 `.github/workflows/compat.yml` 和 `tests/ci.py`。本地矩阵不包含 GCC 16 专项。用 `RULES_CPP_GCC=1 BUCK2="$PWD/buck2" python3 tests/integration.py -k test_gcc` 单独验证 GCC。没有对应环境时分别说明未验证的部分。
