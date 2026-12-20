# 工程与配置

## 创建和接入

先分清规则开发仓库和消费工程。开发仓库有 `new.py`、`tests/integration.py` 和 `buck/rules_cpp/`。本机常见位置是 `~/code/rules_cpp`，先确认存在。其他机器可使用用户选定版本的 [rules_cpp 源码](https://github.com/zhscn/rules_cpp)。消费工程使用自己的本地规则副本，修改开发仓库不会自动更新它。

如果 `cmk new --help` 包含 `--buck2`，可以在已有工作区外直接运行 `cmk new demo --buck2`。cmk 下载并校验固定版本的模板，进入 `demo/` 后按下方步骤验证。需要使用当前检出的规则或可选组件时，直接调用 `new.py`。需要格式检查、lint 和 IDE 查询时，使用支持 Buck2 的 cmk。

在开发仓库根目录执行以下命令，选择已有 Buck2 工作区以外的新目录或空目录，避免 Buck2 将外层目录识别为项目根目录。

```sh
python3 new.py ../demo
cd ../demo
./buck2 root --kind project
./buck2 --version
./buck2 run toolchains//:doctor
./buck2 test //math:math
./buck2 run //app:app -m release
```

启动器通过 DotSlash 固定 Buck2 和随附的 Prelude，首次运行可能需要下载。标准 Clang 工程面向 Linux x86-64，需要 Python 3.11+ 和匹配的 LLVM 安装。检查 Clang、clang-scan-deps、llvm-ar、LLD、compiler-rt、libc++ 和标准库模块源码。按依赖来源检查 Git、tar 或解压工具。示例补丁使用 GNU patch。可选的 CMake 构建还需要 CMake、Ninja 和 llvm-ranlib。通过工具链实际使用的路径判断是否就绪。

将机器相关的绝对路径放在忽略提交的 `.buckconfig.local`，按需覆盖以下项。已有文件只需调整对应键。

```ini
[rules_cpp]
llvm_prefix = /opt/llvm
cmake = /opt/cmake/bin/cmake
ninja = /usr/bin/ninja
```

`llvm_prefix` 指向包含 `bin/` 的安装根目录。Buck2 动作的搜索路径可能与交互式 shell 不同。在模板工程中用 `./buck2 run toolchains//:doctor -m release` 核对所选配置的工具链与链接驱动。目标局部选项另查编译数据库。没有使用 `import std;` 的项目有时可以在缺少标准库模块源的情况下构建，按实际目标判断。

在 Linux x86-64 上使用 clangup 时，模板可直接消费 `default` 渠道。运行 `clangup install default` 或安装团队固定的包修订版，从 `clangup list` 复制安装目录到消费工程的 `[rules_cpp] llvm_prefix`。模板通过配置选择 libc++、LLD、compiler-rt 和 libgcc unwinder，无需修改宿主默认工具链或 `PATH`。若 `default_toolchains` 显式传入 `prefix`，该参数优先。即使 Clang 版本号相同，切换包修订版时也要换用新的版本目录，以便 Buck2 重新构建相关 BMI。

项目也可以在 `buck/toolchains/BUCK` 中用 Prelude 的 `http_archive` 固定 LLVM 归档地址和 SHA-256，再调用 `default_toolchains(distribution = ":llvm")`。保留已有的 recipe 等注册参数。目标应输出一个以 `bin/`、`lib/` 等为顶层目录的可重定位安装树。参见[配置示例](https://github.com/zhscn/rules_cpp/blob/main/docs/workspace.md#let-buck2-supply-llvm)。该模式忽略本机的 `llvm_prefix`，不能同时传入 `prefix`。排查问题时先运行 `./buck2 run toolchains//:doctor`，核对工具来自同一目录。升级时一起修改归档地址和摘要。系统头文件、C 运行库和 Python 仍由执行环境提供。

模块扫描、编译和标准库 BMI 生成由 Buck2 执行平台调度，模板默认在本地执行。远程执行时，Clang 的 PCM 可能引用上一个工作目录里的头文件。使用 Clang 23 时可在项目工具链的 `cxx_flags` 中加入 `["-Xclang", "-fmodules-embed-all-files"]`，详见[执行平台配置](https://github.com/zhscn/rules_cpp/blob/main/docs/workspace.md#execution-and-target-platforms)。

## 工程各文件的职责

| 位置 | 改什么 |
| --- | --- |
| `.buckconfig` | cell 路径、别名、bundled Prelude、执行平台和目标平台检测 |
| 根 `PACKAGE` | `cpp_config()` 的默认配置和预设别名 |
| `buck/config/` | 项目的约束、默认值、modifier 别名和配置构造器 |
| `buck/toolchains/` | `BUCK` 注册工具链，`defs.bzl` 把项目约束映射到编译和链接参数 |
| `buck/rules_cpp/` | 模块规则、工具链接口和工具脚本 |
| `buck/recipes/` | 可选的 Bash 和 CMake 规则，通过 `new.py --with-recipes` 引入，已有项目需要[注册配方工具链](deps.md) |
| `buck/gcc_modules/` | `new.py --with-gcc` 提供的 GCC 16 后端 |
| 各包的 `BUCK` | 目标、源码、生成文件、依赖和可见性 |
| 可选的 `vendor/<库名>/BUCK` | 固定第三方源码版本，声明本项目维护的构建目标与补丁 |

使用 `new.py --with-gcc` 时，模板通过 `gcc_toolchains()` 为 Prelude 和模块注册同一套 GCC 16 工具链。若同时传入 `--with-recipes`，模板仍启用 Clang。GCC 沿用 `cpp_module`、`cpp_module_binary`、`cxx_library` 和显式的 `rules_cpp//:std`、`rules_cpp//:std.compat` 依赖。把 libstdc++ ABI 宏统一放到工具链的 `cxx_flags`。用 `g++ -print-file-name=libstdc++.modules.json` 核对模块源码，未被导入的分区也会生成 `.gcm`。GCC 不提供 clang-tidy 检查。

GCC 扫描时通过配套的 `g++-mapper-server` 隔离工作区里的 `gcm.cache`。用 `./buck2 run toolchains//:doctor` 查看 `mapper` 路径。原地更换编译器或系统头文件后运行 `./buck2 clean`。BFD 报间接共享库缺失时，核对最终链接行和需要经 `exported_deps` 传递的库。

默认新项目由 `buck/toolchains/BUCK` 加载同目录的 `default_toolchains()`，注册 Clang、模块工具、测试工具链、genrule 和供 `git_fetch` 使用的 `python_bootstrap`。修改预设和工具链时改项目里的 `buck/config/` 与 `buck/toolchains/`。升级规则时替换 `buck/rules_cpp/`，从同一版本更新已启用的 `buck/recipes/`、`buck/gcc_modules/`。保留项目的配置和工具链，核对启动器与各扩展的注册参数。模板工具链共用同目录的 `common.bzl`，同步模板时一并保留。

接入已有项目时，保留现有平台和配置构造器。若项目已有 Prelude 的 Clang 工具链 `toolchains//:cxx`，在同一工具链包注册配套的模块工具即可。

```python
load("@rules_cpp//:toolchain.bzl", "module_toolchain")

module_toolchain(name = "modules", prefix = "/opt/llvm")
```

需要普通或内联测试时，按[模板](https://github.com/zhscn/rules_cpp/blob/main/buck/toolchains/common.bzl)注册 `noop_test_toolchain(name = "test", ...)` 和 `remote_test_execution_toolchain(name = "remote_test_execution", ...)`。测试执行配置放在 `cpp_module` 的 `test_kwargs` 中。内联测试从项目根目录启动，复用库的对象和资源。模块目标用 `target_compatible_with` 声明需要同时满足的约束，测试还要满足工具链的测试条件。

共享库的 `local_linker_flags` 只用于该库自身的链接。给测试程序补充链接参数时，在 `test_kwargs` 中设置 `linker_flags`、`post_linker_flags` 或 `binary_linker_flags`。前两项追加到模块自身及导出的同类参数之后。

这里的 `prefix` 要和 C++ 编译器来自同一套 LLVM 安装。默认允许所有配置运行已声明的内联测试。要限制测试配置，传入项目的约束值，例如 `test_constraints = [":stage[edit]"]`。Buck2 在工具链分析前就要决定测试目标是否可用，所以该宏还声明了 `toolchains//:modules_tests` 供模块和测试程序共用。若要采用模板预设，连同 `buck/config/`、`buck/toolchains/` 与根 `PACKAGE` 一起接入。已有构造器可复用 `//buck/config:defs.bzl` 的 `cpp_aliases()`。

作为源码库发布时，保留自己的根 `PACKAGE` 和独立开发配置。库的 `BUCK` 从 `@rules_cpp//:defs.bzl` 加载规则。项目被其他工作区作为 cell 引用时，`cpp_config()` 只在消费方的工作区根目录生效，库使用消费方提供的 `rules_cpp` 和 `toolchains`。接入方式见[依赖与链接](deps.md#跨仓库使用原生模块库)。

Clang 和 GCC 模板都支持 `post_link_flags` 和 `link_ordering`。GCC 配合 BFD 默认用 `topological`。普通驱动保持 `supports_content_based_paths = False`，否则 Prelude 可能要求驱动支持额外的调试路径重写参数。

## 声明目标和源文件

复用编译参数时，声明 Prelude 的 `cxx_flags`，在需要它的目标上写 `flags = [":common"]`。两类模块目标都支持 `resources`、`post_linker_flags` 和 `link_ordering`。`soname`、`preferred_linkage`、`link_whole` 和导出的链接参数放在库上。给可执行文件单独传参用 `binary_linker_flags`。

下面是两个包各自的 `BUCK`。生产者默认按目标名确定主模块名，名称不同时显式传 `module`。

```python
# math/BUCK
load("@rules_cpp//:defs.bzl", "cpp_module")

cpp_module(
    name = "math",
    inline_tests = True,
    visibility = ["//app:app"],
)
```

```python
# app/BUCK
load("@rules_cpp//:defs.bzl", "cpp_module_binary")

cpp_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = ["//math:math"],
)
```

- `cpp_module` 的 `module` 默认为目标名。主接口、分区和实现放在一起。多个模块拆成独立目标。`cpp_module_binary` 用于导入模块的可执行文件。
- 两者默认发现包内的 C++ 源码与头文件。多个目标共用同一包时，显式列 `srcs`、`headers`。多输出生成器可用 `srcs = [":generate[api]", "impl.cc"]`。
- 接口重导出其他目标提供的模块时，同步声明 [`exported_deps`](deps.md#谁能使用这个依赖)，让应用在动态链接时能找到该模块的实现。
- 显式为 `import std;` 声明 `deps = ["rules_cpp//:std"]`。`rules_cpp//:std.compat` 也会转发 `std`。普通库和头文件依赖见[依赖与链接](deps.md)。
- 设置 `inline_tests = True` 后，启用测试的配置会为模块生成 `<name>-test`。测试目标继承模块的 `modifiers` 和 `labels`，用 `--include fast` 或 `--exclude fast` 选择带有 `fast` 标签的测试程序。用 `./buck2 test //math:math` 执行并检查实际运行的用例数。比较构建和测试时传入相同的 `-m` 选项，必要时用 `cquery` 核对测试程序及其依赖的配置。

## 配置与变体

在使用模板配置的项目中，可以这样修改根 `PACKAGE`。

```python
load("//buck/config:defs.bzl", "cpp_config")

cpp_config(
    defaults = ["debug", "llvm_runtime"],
    aliases = {
        "production": ["release", "no_rtti"],
        "ci": ["debug", "asan"],
    },
)
```

`./buck2 build //app:app -m production` 选择发布策略并关闭 RTTI。`./buck2 test //math:math -m ci` 选择带 ASan 的调试测试。自定义别名可组合模板别名和完整约束标签。

- 直接请求目标时，根和子包的默认值、目标 modifier、命令行 modifier 依次生效。普通依赖继承消费方的配置。子包设为 Release，单独构建这个包可能得到 Release，Debug 程序依赖它时仍可得到 Debug。确实需要固定依赖配置时考虑 transition。
- 普通库由 Prelude 按链接需求选择对象。Clang 模块提供方在每个配置内统一使用 PIC。默认预设 `debug` 同时选择调试加固、关闭 LTO、启用测试。`release` 选择 `opt`、快速加固、ThinLTO 并关闭测试。临时覆盖时将 `-m tests`、`-m no_lto` 等写在预设后。
- 模板工具链默认使用 C++23。切换到 C++26 时，给已有的 `default_toolchains` 调用添加 `standard = "26"`，保留其他注册参数。默认 `llvm_runtime` 组合 libc++、LLD、compiler-rt 和 libgcc_s。`system_runtime` 同时切换多个设置，`libstdcxx` 仅切换标准库。选择系统链接器时检查 LTO 支持，必要时显式选择 `-m lld` 或 `-m no_lto`。
- `toolchains//:cxx` 的 `CxxToolchainInfo` 提供编译器、归档工具和编译链接参数。标准库模块、`toolchains//:doctor` 和可选的 recipe 直接读取它。`toolchains//:modules` 提供配套的 LLVM 工具路径、依赖文件处理程序、增量选项与运行时库部署策略。可选的 `toolchains//:recipes` 提供外部构建所需的标准版本、构建模式、目标三元组和 sysroot。
- 用 `default_toolchains` 的 `compile_flags`、`cxx_flags`、`link_flags` 和 `select()` 表达项目级策略。局部警告选项放在目标的 `compiler_flags`。统一选择会影响二进制接口的选项，尤其是跨库传递的类型布局和标准库 ABI 宏。
- `experimental_non_cascading` 是 Clang 增量构建实验开关。评估时在相同配置、相同编辑序列下对照普通构建，核对实际执行的动作和程序行为。GCC 复用模块规划器并生成自己的 CMI，不能假定 Clang 的工具子目标或 ABI 约定同样适用。

## 本地执行与缓存

只用缓存时，在执行平台中配置 `local_enabled = True`、`remote_enabled = False`、`remote_cache_enabled = True` 和 `allow_cache_uploads = True`。配置可信的缓存服务后，在 `.buckconfig.local` 的 `[buck2]` 下设置 `default_allow_cache_upload = true`，允许模块扫描、编译及标准库 BMI 等继承默认策略的动作上传结果。模块扫描和编译先看目标的 `allow_cache_upload`，再看 C++ 编译器设置，最后才用工作区默认值。可执行文件的 `allow_cache_upload` 同时控制最终链接。模块库归档用 `archive_allow_cache_upload`，`std` 和 `std.compat` 已开启归档上传。生成头文件看对应的生成规则。恢复旧源码并构建后，用 `./buck2 log what-ran --format json` 核对 `reproducer.executor`。
