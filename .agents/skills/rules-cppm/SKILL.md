---
name: rules-cppm
description: 使用 Buck2 与 rules_cppm 创建、配置、构建、运行、测试和诊断 C++ 项目。适用于加载 @rules_cppm 的 BUCK 工程、Buck2 C++ 目标与配置查询、单文件编译、IDE 准备、cmk 检查、外部依赖接入和 rules_cppm 本身的开发。纯 C++ 模块设计或普通 CMake 工程无需此技能。
---

# rules_cppm 与 Buck2

先找到工作区根目录、项目选用的 Buck2 和需要处理的目标。优先使用项目自带的 `./buck2`，在根目录运行示例。把下面的 `//app:app`、`//math:math` 和文件名替换成实际标签和路径。

查看 `.buckconfig` 中的 cell、根目录与包内的 `PACKAGE`、工具链注册和目标的 `BUCK`。先确认项目如何配置 `toolchains//:cxx` 和 `toolchains//:modules`。模板提供的 `-m debug` 等别名来自项目的 `buck/config/`，接入已有工程时按实际配置选用。遇到不同版本先看本地宏定义和 `./buck2 <命令> --help`。

安装了支持 Buck2 的 cmk 时，可用 `cmk new demo --buck2` 创建独立工程。在可信工作区用 `cmk modules check //app:app -m release` 检查模块依赖和重导出。构建、运行和测试继续使用项目的 Buck2。

优先用 Prelude 的 `cxx_library`、`cxx_binary` 和 `prebuilt_cxx_library`。一个命名模块和它的分区放进一个 `cxx_module`。显式传入 `srcs`，私有头文件用 `headers` 声明。源码与头文件列表都可以用项目自己的 `glob()`。导入模块的可执行目标用 `cxx_module_binary`。跨目标重导出模块时，将 `export import` 与 [`exported_deps`](references/deps.md#谁能使用这个依赖) 配套声明。写了 `import std;` 的目标要声明 `"rules_cppm//:std"`，`import std.compat;` 对应 `"rules_cppm//:std.compat"`。

统一在项目工具链设置标准库、ABI、RTTI 和异常选项。头文件要求的宏由所属 `cxx_library` 显式发布。遇到可选公开头文件，给消费者提供[表示功能是否启用的宏](references/deps.md#可选公开头文件)，新增文件时验证增量构建。`[plan]` 用来查导入边，编译参数以 `[compilation-database]` 和实际动作命令为准。

## 找到正确的目标

```sh
./buck2 --version
./buck2 root --kind project
./buck2 targets //app: //math:
./buck2 uquery 'owner("app/main.cc")'
./buck2 uquery 'deps(//app:app, 1)'
./buck2 cquery 'deps(//app:app, 1)' -m release
```

- `//pkg:name` 指定目标，`:name` 引用同一包的目标。`//pkg:` 匹配包内目标，`//pkg/...` 包含子包。嵌套的 `BUCK` 会划出新的包边界。优先选择相关目标和消费方，避免无意间构建整个仓库。
- `uquery` 看声明的依赖和文件归属，`cquery` 看应用配置和 `select` 后的目标图。查直接和间接消费者可用 `./buck2 uquery 'rdeps(//..., //math:math)'`，大型仓库收窄查询范围。目标边不能代替实际的模块导入边。
- 判断一个文件由哪个目标、哪种配置使用。消费程序和直接构建某个库时的配置可能不同。排错、生成编译数据库和复测时保留原请求的目标和 `-m` 顺序。

## 构建、运行与测试

```sh
./buck2 run toolchains//:doctor -m release
./buck2 build //app:app -m release
./buck2 run //app:app -m release
./buck2 test //math:math -m debug
./buck2 test //math:math -m debug -m asan
./buck2 test //math:math -m release -m tests
```

用 `run` 执行程序，程序参数放在 `--` 之后，例如 `./buck2 run //app:app -m release -- --help`。用 `test` 选择实际注册测试的目标。核对用例数和失败信息，`NO TESTS RAN` 表示没有执行用例。已有测试通过 `cxx_module(tests = [":check"], ...)` 关联。模板内联测试从 `//buck/testing:defs.bzl` 加载 `tested_cxx_module`，用 `-m tests` 启用，通常用 `#ifdef CPP_TEST` 包住 `CPP_TEST_CASE`。普通 `cxx_test` 和内联测试都需要 `toolchains//:test` 和 `toolchains//:remote_test_execution`。模板已注册这两项。用 `test_kwargs = {"env": {"MODE": "strict"}}` 给内联测试传运行环境。先验证目标测试，再运行使用该库的程序，覆盖实际链接与运行时加载。

模板预设中，`debug` 开启测试，`release` 关闭测试，Clang 启用 ThinLTO，GCC 使用 `-flto`。`-m opt` 只改变编译模式。后一个 modifier 只覆盖它设置的约束。需要同时比较两个变体时可用 `./buck2 build //app:app '//app:app?no_rtti'`。添加项目别名、修改运行时或排查配置继承时查阅[工程与配置](references/workspace.md)。

模板默认关闭覆盖率和 Split DWARF。用 `-m debug -m coverage` 运行插桩测试。Clang 用 `-m debug -m split_dwarf` 构建程序和 `[dwp]`。收集覆盖率和调试信息时保留相同配置，参见[调试与覆盖率](references/tools.md#调试与覆盖率)。

## 单文件和开发工具

用引号保护带方括号的子目标。单元名采用 `[plan]` 中的包内相对路径。用 `--show-output` 查看目标与产物的对应关系，脚本读取单一产物路径时用 `--show-full-simple-output`。

| 任务 | 示例 |
| --- | --- |
| 只编译指定单元及必要依赖 | `./buck2 build '//app:app[object][main.cc]'` |
| 获取会生成 BMI 的接口 | `./buck2 build '//math:math[bmi][math.cppm]' --show-output` |
| 准备单个文件的编辑器输入 | `cmk prepare //app:app main.cc` |
| 只导出当前目标的编译命令 | `./buck2 build '//app:app[compilation-database]' -m release --show-full-simple-output` |
| 导出整个依赖图的编译命令 | `./buck2 bxl prelude//cxx/tools/compilation_database.bxl:generate -m release -- --targets root//app:app --recursive true` |
| 看当前目标的扫描与 BMI 决策 | `./buck2 build '//math:math[plan]' --show-output` |

用 `cmk modules check //app:app` 检查模块声明，用 `cmk check --json --deps -m release //app:app` 检查选定目标及依赖，用 `cmk impact //app:app` 查看模块传播范围。详见[检查、BXL 与排错](references/tools.md)。

## 修改工程时

消费工程通常只复制规则目录，先核对所用版本。修改模块扫描、导入可见性和 BMI 调度时，查阅 [rules_cppm 架构说明](https://github.com/zhscn/rules_cppm/blob/main/docs/architecture.md)。如果去掉命名模块仍然需要这项能力，先检查 Prelude 和项目配置。工具链预设、内联测试和开发命令见 [clangup 的 Buck2 项目指南](https://github.com/zhscn/clangup/tree/main/docs/buck2)，跨仓库测试见[模板开发指南](https://github.com/zhscn/clangup/blob/main/docs/buck2/development.md)。

- 新建工程、接入现有工作区、定义 `cxx_module`、`cxx_module_binary`、Prelude 原生目标及生成文件时，查阅[工程与配置](references/workspace.md)。
- 接入原生库、处理菱形依赖、适配第三方构建或调整链接时，查阅[依赖与链接](references/deps.md)。先看上游是否已有可用的 BUCK 目标。自行适配时用 Prelude 的 `http_archive`、`git_fetch` 或 `extract_archive` 获取源码，补丁交给 `genrule`。已有 SDK 用 `prebuilt_cxx_library` 声明头文件和库文件。
- 调查构建失败或增量行为时，记录配置、失败动作和首条有效诊断。先用 `./buck2 log what-ran --skip-cache-hits` 保留相关调用的执行信息，之后再发起其他构建。区分扫描、编译、归档、链接和运行时错误。修改规则自身时参照[开发与回归测试](references/tools.md#开发-rules_cppm)。
- 验证时说明测试了哪些目标和配置。区分已生成的报告、确实执行的测试和未验证的外部环境。
