# 依赖与链接

## 谁能使用这个依赖

从真实的消费文件往回看。例如 `app` 导入 `net`，`net` 使用 `codec`。

- 只有 `net` 的源码使用 `codec` 时，在 `net` 的 `deps` 声明它。编译器可能需要间接加载 `codec` 的 BMI。
- 若 `app` 独立使用 `import codec;`，通常给 `app` 增加直接依赖。
- 跨目标重导出时，在 `net` 接口写 `export import codec;`，同时在 `net` 的 BUCK 声明 `exported_deps = [":codec"]`。这样 `app` 只需依赖并导入 `net`。仅靠 C++ 重导出，调用方能看到声明，动态链接时却可能找不到 `codec` 的符号。验证时让应用调用由 `codec` 实现的非内联函数，分别跑静态和动态链接。
- `visibility` 限制谁能引用目标。每个 `cxx_module` 只发布一个主模块，分区留在本目标内，`export import :part;` 无需额外的 BUCK 依赖。
- 私有相对路径头文件放在 `headers`，局部宏写在 `preprocessor_flags = ["-DLOCAL=1"]`。用 `cxx_library` 的 `raw_headers`、`public_include_directories`、`exported_headers` 和 `exported_preprocessor_flags` 提供头文件接口。让中间目标通过 `exported_deps` 转发这些要求。
- `linker_flags` 用于本目标链接，`exported_linker_flags` 供消费者使用。静态库的私有依赖仍可能参与最终链接。

## 可选公开头文件

`__has_include` 首次探测不到文件时，depfile 没有这个路径。只把新文件加入依赖的 `raw_headers` 或 `exported_headers`，增量构建可能继续复用旧对象。让提供头文件的目标根据同一个条件声明文件与宏。

```python
optional = glob(["include/optional.h"])
cxx_library(
    name = "config",
    raw_headers = ["include/base.h"] + optional,
    public_include_directories = ["include"],
    exported_preprocessor_flags = ["-DHAVE_OPTIONAL=" + ("1" if optional else "0")],
)
```

消费方用 `#if HAVE_OPTIONAL` 控制包含和导入。生成头文件用同一个 `select()` 条件选择生成目标和宏值。验证时依次新增、修改、删除文件，在同一配置下增量构建，并对照 `[plan]` 的导入列表和程序行为。

## 跨仓库使用原生模块库

优先使用库随源码提供的公开目标。在消费方根目录的 `.buckconfig` 合并以下配置，保留已有 cell 和 bundled Prelude。将示例地址和提交替换为真实仓库和完整的 Git 提交号。

```ini
[cells]
calc = vendor/calc

[external_cells]
calc = git

[external_cell_calc]
git_origin = https://example.org/team/calc.git
commit_hash = <full-commit-id>
```

库中原有的 `//math:math` 在消费方写成 `deps = ["calc//math:math"]`，C++ 中仍写 `import math;`。用 `./buck2 test calc//math:math -m debug` 和消费方的实际构建验证。直接构建或测试外部 cell 的目标时，在 `[parser] target_platform_detector_spec` 列表中添加 `target:calc//...->prelude//platforms:default`，或用 `--target-platforms` 指定项目的平台。需要本地修改时，仅保留 `[cells]` 的路径映射，在该位置放置工作树。

- 根项目为所有传递依赖选择版本。若 A、B 都导入 fmt，让两边的 `deps` 指向同一个 `fmt//:fmt`。两边使用不同 cell 名时，在根项目 `[cell_aliases]` 中写 `formatting = fmt`，保留同一个包路径和目标名。
- 遇到 `duplicate provider of fmt`，检查两条依赖路径上的实际标签。两个独立 cell 即使固定到同一提交仍然提供两个目标。用 `./buck2 cquery 'filter("^fmt//", deps(//app:app))' -m release` 核对配置后的依赖，并用 [Prelude 的递归编译数据库](tools.md#bxl-与编辑器)检查两个导入者的 `-fmodule-file=fmt=...`。
- 整个程序中每个模块名只选一个提供者。普通 `cxx_library` 可以引入链接依赖，但不会转发模块索引。遇到运行结果和导入接口不一致时，用 `cquery` 核对完整依赖图和最终链接顺序。
- 交付传统库可用 `filegroup(copy = True)` 组合 `[static]`、`[shared]` 和公开头文件。静态库选择 `archive_contents = "normal"` 和 `-m release -m no_lto`。共享库逐层核对 SONAME 和 RUNPATH，移出工作区验证链接和运行。目录内嵌的符号链接需要展开。跨项目导入命名模块时优先交付接口源码。见[交付示例](https://github.com/zhscn/clangup/blob/main/docs/buck2/linking.md#stage-a-library-for-delivery)。
- 模块对象通过 `extra_link_input` 参与归档，`[static][stripped]` 仍可包含调试信息。需要剥离符号时，优先处理最终链接的 ELF 文件。
- 同一个配置下的静态和动态链接可以复用模块 BMI。两个动态库各自链接同一静态归档仍可能各自保留全局状态。需要进程内共享状态时，为公共库选择 `preferred_linkage = "shared"`，由两边引用同一个动态库。

## 给上游库补充 BUCK 目标

没有可直接使用的 BUCK 目标时，在 `vendor/<库名>/BUCK` 定义库，应用通过 `//vendor/<库名>:<目标名>` 引用。若其他项目已经依赖 `api//:api`，在根项目 `[cells]` 中设置 `api = vendor/api`，让所有调用方使用同一标签。需要单独构建或检查该目标时，在 `target_platform_detector_spec` 中为 `api` 注册平台。

| 输入 | Prelude 规则 | 如何选取源码 |
| --- | --- | --- |
| 远程归档 | `http_archive` | 用 `urls`、`sha256` 和可选的 `strip_prefix` 固定输入，用 `sub_targets` 字典分组 |
| 本地归档 | `extract_archive` | 设置 `src = "lib.tar.gz"`，分组方式同上。将本地文件纳入项目版本管理或单独验证其来源 |
| Git 仓库 | `git_fetch` | 设置 `repo` 和完整 `rev`，用路径列表 `sub_targets = ["src/api.cppm", "include"]` 暴露文件和目录 |
| 需要补丁的目录 | `genrule` | 在 `$OUT` 下处理副本，用 `outs` 字典声明补丁生效后的文件组 |

例如 `git_fetch(name = "source", ...)` 可以为 `cxx_module` 提供 `srcs = [":source[src/api.cppm]"]`。用 `prebuilt_cxx_library(name = "headers", header_only = True, header_dirs = [":source[include]"])` 提供头文件目录，在模块上声明 `deps = [":headers"]`。整棵源码树可通过 `":source"` 传给构建脚本。`glob()` 在加载 BUCK 时运行，只能匹配已有的包内文件，无法匹配这些动作随后生成的文件。

以 fmt 12.2.1 为例，在 `vendor/fmt/BUCK` 声明两个翻译单元和公开头文件目录。应用使用 `deps = ["//vendor/fmt:fmt"]`，C++ 代码使用 `#include <fmt/format.h>`。

```python
http_archive(
    name = "source",
    urls = ["https://codeload.github.com/fmtlib/fmt/tar.gz/refs/tags/12.2.1"],
    sha256 = "449374d74f31b67796dece454d59b93e6f1538efcce0e9ac78000c98142c139e",
    strip_prefix = "fmt-12.2.1",
    sub_targets = {
        "srcs": ["src/format.cc", "src/os.cc"],
        "headers": ["include"],
    },
)

prebuilt_cxx_library(
    name = "headers",
    header_only = True,
    header_dirs = [":source[headers]"],
)

cxx_library(
    name = "fmt",
    srcs = [":source[srcs]"],
    exported_deps = [":headers"],
    visibility = ["PUBLIC"],
)
```

需要补丁时，将上面的 `http_archive` 改名为 `upstream`，把文件分组移到以下 `genrule`。`cxx_library` 保持原样。在 BUCK 同级提交 `fix.patch`，路径相对于移除 `strip_prefix` 后的目录。

```python
genrule(
    name = "source",
    srcs = ["fix.patch"],
    cmd = """
        cp -R "$(location :upstream)/." "$OUT/" &&
        patch --batch --forward -s -d "$OUT" -p1 < "$SRCDIR/fix.patch"
    """,
    outs = {
        "srcs": ["src/format.cc", "src/os.cc"],
        "headers": ["include"],
    },
)
```

用 `./buck2 build //vendor/fmt:source --show-output` 检查源码树。固定目标和配置，修改补丁后重新构建应用，再用 `./buck2 log what-ran --skip-cache-hits` 确认补丁和受影响的编译动作重新执行，下载和解压未重复执行。

## 预编译 SDK 和系统库

如果依赖有自己的构建流程，由项目准备与目标配置匹配的 SDK。把头文件和库放在同一个包中，例如在 `vendor/codec/BUCK` 中声明：

```python
prebuilt_cxx_library(
    name = "codec",
    preferred_linkage = "static",
    static_lib = "lib/libcodec.a",
    header_dirs = ["include"],
    visibility = ["PUBLIC"],
)
```

- 有多个构建变体时用 `select()` 选择匹配的产物。核对架构、标准库和 ABI 宏。参与共享链接的静态库要提供用 PIC 构建的 `static_pic_lib`。
- 项目通过 `genrule` 生成 SDK 时，用 `outs` 分别声明头文件目录和库文件，再引用对应子目标。
- SDK 提供模块接口源码时，用 `cxx_module` 在消费方配置下编译，确认库中没有重复的接口对象。
- 系统库可用 `cxx_library(name = "zlib", exported_linker_flags = ["-lz"])`。

## 链接

可执行目标用 `link_style` 选择 `static`、`static_pic` 或 `shared`。库用 `preferred_linkage` 限制可选形式。通过 `[static]`、`[static-pic]`、`[shared]` 查看相应产物。每个配置中模块库固定以 PIC 编译，普通库的对象选择由 Prelude 处理。Clang 和 GCC 模板在 Prelude C++ 工具链上设置 `runtime_dependency_handling = "symlink"`，供 `cxx_binary`、`cxx_module_binary` 和 `cxx_test` 共用。单个目标可以覆盖。注册项目工具链时传 `None` 可沿用基础工具链的设置。检查共享库部署时用 `readelf -d` 查看每个文件的依赖和运行时搜索路径。可执行程序的 RUNPATH 只覆盖直接依赖。共享库还要加载同目录下的其他库时，可在该共享库上设置 `linker_flags = ["-Wl,-rpath,$ORIGIN"]`。
