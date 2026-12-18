import hashlib
import os
import shutil
import subprocess
import unittest
from pathlib import Path

from workspace import ASAN, RELEASE, ROOT


class Recipes:
    def test_archive_recipe(self):
        self.use_starter("--with-recipes")
        payload = self.tarball(
            {
                "pkg/CMakeLists.txt": """
                cmake_minimum_required(VERSION 3.25)
                project(example LANGUAGES C)
                add_library(value STATIC value.c)
                install(TARGETS value)
            """,
                "pkg/value.c": "int value(void){return 42;}\n",
                "pkg/BUCK": "This file belongs to the upstream archive.",
                "other/data": "unrelated",
            }
        )
        base, _ = self.serve_archive(payload)
        digest = hashlib.sha256(payload).hexdigest()
        self.write(
            "external/BUCK",
            f"""
            load("//buck/recipes:defs.bzl", "cmake_package")
            http_archive(name="upstream", urls=["{base}/project.tar.gz"],
                         sha256="{digest}", strip_prefix="pkg")
            cmake_package(name="build", src=":upstream", sub_targets=["lib/libvalue.a"])
            prebuilt_cxx_library(name="value", static_lib=":build[lib/libvalue.a]", preferred_linkage="static")
            cxx_binary(name="app", srcs=["main.cc"], headers=[], deps=[":value"])
            """,
        )
        self.write(
            "external/main.cc", 'extern "C" int value(); int main(){return value();}'
        )
        self.assert_program("//external:app", 42)
        directory = self.output("//external:upstream")
        self.assertTrue((directory / "value.c").is_file())
        self.assertFalse((directory / "other").exists())
        self.replace("external/BUCK", digest, "0" * 64)
        self.buck2("build", "//external:upstream", error="Invalid sha256 digest")

    @unittest.skipUnless(os.environ.get("RULES_CPP_ROCKSDB"), "needs RocksDB and zstd")
    def test_rocksdb(self):
        fixture = self.work / "rocks"
        shutil.copytree(ROOT / "tests/rocksdb", fixture)
        (fixture / "BUCK.in").rename(fixture / "BUCK")
        self.replace(
            "rocks/BUCK", "@JOBS@", str(int(os.environ.get("ROCKSDB_JOBS", "4")))
        )
        repo = Path(os.environ["RULES_CPP_ROCKSDB"]).resolve()
        rev = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True)
        self.replace("rocks/BUCK", "@REPO@", repo.as_uri())
        self.replace("rocks/BUCK", "@REV@", rev.strip())
        self.buck2(
            "build",
            "//rocks:build",
            "-m",
            "debug",
            "-m",
            "no_rtti",
            error="RocksDB transaction assertions require RTTI",
        )
        for mode, option in [("debug", "asan"), ("release", "no_rtti")]:
            with self.subTest(mode=mode):
                flags = ("-m", mode, "-m", option)
                program = self.output("//rocks:smoke", *flags)
                self.assertEqual(self.actions().count("cpp_recipe"), 1)
                subprocess.run([program, self.work / mode], check=True, timeout=60)
                report = self.read("//rocks:build[audit]", *flags)
                self.assertNotIn("cpp_recipe", self.actions())
                settings = report["settings"]["CXX"]
                self.assertEqual(settings["-stdlib"], "libc++")
                self.assertEqual(settings["rtti"], mode == "debug")
                self.assertEqual(
                    settings["lto"], "thin" if mode == "release" else "off"
                )
                self.assertEqual(
                    settings["sanitizers"], ["address"] if mode == "debug" else []
                )

    def test_cpp_recipe(self):
        self.use_starter("--with-recipes")
        archive = self.tarball({"support.c": "int support(void) { return VALUE; }\n"})
        self.write(
            "ext/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package", "cpp_recipe")
            extract_archive(name="src", src="support.tar.gz")
            cpp_recipe(name="support_build", src=":src", script="support.sh",
                       env={"TAG": "a b;$HOME"}, extra_inputs=["value"], jobs=3, sub_targets=["lib/libsupport.a"])
            cmake_package(name="middle", src="mid", needs={"support": ":support_build"})
            cpp_recipe(name="build", src="upstream", script="api.sh", needs={"mid-lib": ":middle"},
                       sub_targets=["build/include/generated.h", "build/libapi.a", "source", "build/include"])
            prebuilt_cxx_library(name="support", static_lib=":support_build[lib/libsupport.a]", preferred_linkage="static")
            prebuilt_cxx_library(name="api", static_lib=":build[build/libapi.a]", preferred_linkage="static",
                                 header_dirs=[":build[source]", ":build[build/include]"], deps=[":support"])
            cxx_binary(name="app", srcs=["main.cc"], deps=[":api"])
            """,
        )
        (self.work / "ext/support.tar.gz").write_bytes(archive)
        self.write("ext/value", "40")
        self.write(
            "ext/support.sh",
            """
            set -euo pipefail
            [[ $PWD == "$CMK_WORK" && $CMK_JOBS == 3 && $TAG == 'a b;$HOME' ]]
            [[ $CC == "${AR%/*}/clang" && $CXX == "${AR%/*}/clang++" ]]
            [[ $CFLAGS == *-pthread* && $CFLAGS != *-stdlib=* ]]
            [[ $CXXFLAGS == *-stdlib=libc++* && $CXXFLAGS != *-fuse-ld=* ]]
            [[ $LDFLAGS == *-fuse-ld=lld* && $LDFLAGS == *-stdlib=libc++* ]]
            mkdir -p "$CMK_PREFIX"/{include,lib/pkgconfig}
            echo 'int support(void);' > "$CMK_PREFIX/include/support.h"
            echo 'Name: support' > "$CMK_PREFIX/lib/pkgconfig/support.pc"
            echo '/* in-tree bootstrap */' >> "$CMK_SRC/support.c"
            printf '%s\\n' "$CFLAGS" > c.rsp
            "$CC" @c.rsp -Werror -DVALUE="$(cat "$CMK_PROJECT_ROOT/ext/value")" -c "$CMK_SRC/support.c" -o support.o
            "$AR" rc "$CMK_PREFIX/lib/libsupport.a" support.o
            "$RANLIB" "$CMK_PREFIX/lib/libsupport.a"
            "$NM" "$CMK_PREFIX/lib/libsupport.a" | grep ' T support'
            """,
        )
        self.write(
            "ext/mid/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(headers NONE)
            find_path(SUPPORT support.h PATHS ${CMAKE_PREFIX_PATH} PATH_SUFFIXES include NO_DEFAULT_PATH REQUIRED)
            install(FILES "${SUPPORT}/support.h" DESTINATION include)
            """,
        )
        self.write(
            "ext/api.sh",
            """
            set -euo pipefail
            [[ ! -v CMK_DEP_SUPPORT_PREFIX && -f "$CMK_DEP_MID_LIB_PREFIX/include/support.h" ]]
            [[ -f "$PKG_CONFIG_PATH/support.pc" && $CMAKE_PREFIX_PATH == "$CMK_DEP_MID_LIB_PREFIX":* ]]
            cmake -S "$CMK_SRC" -B . -G Ninja -DCMAKE_TOOLCHAIN_FILE="$CMK_TOOLCHAIN_FILE"
            cmake --build . --parallel "$CMK_JOBS"
            mkdir -p "$CMK_PREFIX"/{source,build/include}
            cp "$CMK_SRC/api.h" "$CMK_PREFIX/source"
            cp generated.h "$CMK_PREFIX/build/include"
            cp libapi.a "$CMK_PREFIX/build"
            echo "-DAPI_ROOT=$CMK_WORK" > "$CMK_PREFIX/.cmk-exports"
            """,
        )
        self.write(
            "ext/upstream/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(api LANGUAGES CXX)
            find_path(MID support.h REQUIRED)
            file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/generated.h" "#define DELTA 2")
            add_library(api STATIC api.cc)
            target_include_directories(api PRIVATE "${MID}")
            """,
        )
        self.write("ext/upstream/api.h", "#include <string>\nstd::string api();")
        self.write(
            "ext/upstream/api.cc",
            """
            #include "api.h"
            extern "C" {
            #include <support.h>
            }
            std::string api() { return std::to_string(support()); }
            """,
        )
        self.write(
            "ext/main.cc",
            """
            #include <api.h>
            #include <generated.h>
            #if __has_include(<support.h>)
            #error Private build dependency leaked
            #endif
            int main() {return std::stoi(api()) + DELTA;}
            """,
        )
        self.assert_program("//ext:app", 42)
        self.assertEqual(self.actions().count("cpp_recipe"), 3)
        self.assertNotIn(
            "bootstrap", (self.output("//ext:src") / "support.c").read_text()
        )
        self.assertFalse((self.output("//ext:build") / ".cmk-exports").exists())
        self.assertIn(
            "DELTA 2", self.output("//ext:build[build/include/generated.h]").read_text()
        )
        self.write("ext/value", "41")
        self.assert_program("//ext:app", 43)
        self.assertNotIn("cxx_compile main.cc", self.actions())
        self.assert_program("//ext:app", 43, *RELEASE)
        self.assert_program("//ext:app", 43, *ASAN)

    def test_recipe_cmake_module_sources(self):
        self.write(
            "external/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(
                name="package", src="upstream",
                sub_targets=["modules/api.cppm", "generated"],
                options={"TEXT": "two words;$HOME", "LEVEL": "42"},
            )
            prebuilt_cxx_library(name="headers", header_only=True, header_dirs=[":package[generated]"])
            cpp_module(name="api", srcs=[":package[modules/api.cppm]"], deps=[":headers"])
            cpp_module_binary(name="app", srcs=["main.cc"], deps=[":api"])
            """,
        )
        self.write(
            "external/upstream/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(example NONE)
            if(EXISTS "${CMAKE_BINARY_DIR}/.cmake/api/v1/query/codemodel-v2")
              message(FATAL_ERROR "Unexpected audit")
            endif()
            if(NOT TEXT STREQUAL "two words;$HOME" OR NOT FETCHCONTENT_FULLY_DISCONNECTED)
              message(FATAL_ERROR "Incorrect recipe arguments")
            endif()
            configure_file(config.h.in config.h @ONLY)
            install(FILES "${CMAKE_CURRENT_BINARY_DIR}/config.h" DESTINATION generated)
            install(FILES api.cppm DESTINATION modules)
        """,
        )
        self.write("external/upstream/config.h.in", "#define LEVEL @LEVEL@")
        self.write(
            "external/upstream/api.cppm",
            """
            module;
            #include "config.h"
            export module api;
            export constexpr int answer = LEVEL;
        """,
        )
        self.write(
            "external/main.cc",
            """
            import api;
            int main(){return answer;}
        """,
        )
        self.assert_program("//external:app", 42)
        self.assertEqual(self.actions().count("cpp_recipe"), 1)
        self.assertTrue(
            any(a.startswith("cpp_compile root//external:api ") for a in self.actions())
        )
        self.replace("external/BUCK", '"LEVEL": "42"', '"LEVEL": "43"')
        self.assert_program("//external:app", 43)
        self.replace(
            "external/BUCK", '"LEVEL": "43"', '"CMAKE_CXX_COMPILER": "invalid"'
        )
        self.buck2("build", "//external:app", error="Invalid or reserved CMake option")

    def test_recipe_report(self):
        self.write(
            "ext/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cpp_recipe")
            cpp_recipe(name="data", script="build.sh", args=["one two", "$literal"], report="summary")
        """,
        )
        self.write(
            "ext/build.sh",
            """
            set -euo pipefail
            [[ $# == 2 && $1 == 'one two' && $2 == '$literal' ]]
            echo payload > "$CMK_PREFIX/data"
            echo '{"ok":true}' > "$CMK_REPORT"
        """,
        )
        self.assertEqual(self.read("//ext:data[summary]"), {"ok": True})
        self.assertEqual(
            [p.name for p in self.output("//ext:data").iterdir()], ["data"]
        )
        self.assertNotIn("cpp_recipe", self.actions())

    def test_recipe_configuration(self):
        self.replace(
            "buck/toolchains/BUCK",
            "default_toolchains(",
            """default_toolchains(cxx_flags=['-DRECIPE_LABEL="two words"'], """,
        )
        self.write(
            "pkg/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cpp_recipe")
            cpp_recipe(name="sdk", script="build.sh", sub_targets=["libvalue.a"],
                build_modifiers=["opt", "no_lto", "no_sanitize", "no_tests"],
                env={"LEVEL": select({"root//buck/config:compilation_mode[opt]": "7", "DEFAULT": "0"})})
            prebuilt_cxx_library(name="value", static_lib=":sdk[libvalue.a]", preferred_linkage="static")
            cxx_binary(name="app", srcs=["main.cc"], deps=[":value"])
            """,
        )
        self.write(
            "pkg/build.sh",
            """
            set -euo pipefail
            [[ ! -v CMK_SRC && $CMK_BUILD_TYPE == Release && $LEVEL == 7 ]]
            cat > value.cc <<'CPP'
            #if !defined(NDEBUG) || !defined(__PIC__) || !defined(_REENTRANT) || __has_feature(address_sanitizer)
            #error wrong configuration
            #endif
            static_assert(sizeof(RECIPE_LABEL) == sizeof("two words"));
            int value() { return LEVEL; }
            CPP
            printf '%s\\n' "$CXXFLAGS" > cxx.rsp
            "$CXX" @cxx.rsp -DLEVEL="$LEVEL" -c value.cc -o value.o
            "$NM" value.o | grep value
            "$AR" rcs "$CMK_PREFIX/libvalue.a" value.o
            """,
        )
        self.write("pkg/main.cc", "int value(); int main(){return value();}")
        flags = ("-m", "debug", "-m", "hardening_fast", *ASAN)
        self.assert_program("//pkg:app", 7, *flags)
        self.assertEqual(self.actions().count("cpp_recipe"), 1)
        self.assert_program("//pkg:app", 7, *RELEASE)
        self.assertNotIn("cpp_recipe", self.actions())
        self.assert_program("//pkg:app", 7, "-m", "debug")
        self.assertIn("cpp_recipe", self.actions())

    def test_recipe_errors(self):
        self.write(
            "pkg/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cpp_recipe")
            cpp_recipe(name="base", script="base.sh")
            cpp_recipe(name="collision", script="fail.sh", needs={"a-b": ":base", "a_b": ":base"})
            cpp_recipe(name="override", script="fail.sh", env={"CXX": "other"})
            cpp_recipe(name="fail", script="fail.sh")
            """,
        )
        self.write("pkg/base.sh", 'touch "$CMK_PREFIX/a"')
        self.write("pkg/fail.sh", "echo failed-build >&2; exit 7")
        self.buck2("build", "//pkg:collision", error="CMK_DEP_A_B_PREFIX")
        self.buck2("build", "//pkg:override", error="reserved recipe variable")
        self.buck2("build", "//pkg:fail", error="failed-build")
        self.write("pkg/fail.sh", 'touch "$CMK_PREFIX/.cmk-exports"')
        self.buck2("build", "//pkg:fail", error="No files installed")
        self.write("pkg/fail.sh", 'touch local; ln -s "$PWD/local" "$CMK_PREFIX/link"')
        self.buck2("build", "//pkg:fail", error="Invalid SDK symlink")

    def test_cmake_package(self):
        self.use_starter("--with-recipes")
        self.write(
            "third/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(name="build", src="src", audit=True, sub_targets=["lib/libone.a","lib/libtwo.so.1","include"], options={
                "LEVEL": select({"root//buck/config:compilation_mode[opt]": "8", "DEFAULT": "4"}),
            })
            prebuilt_cxx_library(name="one", static_lib=":build[lib/libone.a]", preferred_linkage="static", header_dirs=[":build[include]"])
            prebuilt_cxx_library(name="two", shared_lib=":build[lib/libtwo.so.1]", soname="libtwo.so.1", preferred_linkage="shared", header_dirs=[":build[include]"])
            cxx_binary(name="app", srcs=["main.cc"], deps=[":one", ":two"], runtime_dependency_handling="symlink")
            cxx_binary(name="peer", srcs=["peer.cc"], headers=[], deps=[":one"])
            """,
        )
        self.write(
            "third/src/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(libs LANGUAGES C CXX)
            configure_file(api.h.in api.h @ONLY)
            add_library(one STATIC one.cc)
            target_compile_options(one PRIVATE -Wall)
            add_library(two SHARED two.c)
            set_target_properties(two PROPERTIES SOVERSION 1 VERSION 1.2)
            install(FILES "${CMAKE_CURRENT_BINARY_DIR}/api.h" DESTINATION include)
            install(TARGETS one two)
            """,
        )
        self.write(
            "third/src/api.h.in",
            'int one(); extern "C" int two(); constexpr int level = @LEVEL@;',
        )
        self.write("third/src/one.cc", "int one() {return 32;}")
        self.write("third/src/two.c", "int two(void) {return 6;}")
        self.write(
            "third/main.cc", "#include <api.h>\nint main(){return one()+two()+level;}"
        )
        self.write("third/peer.cc", "#include <api.h>\nint main(){return one();}")
        for flags, value in [
            ((), 42),
            (RELEASE, 46),
            (ASAN, 42),
            (("-m", "fastbuild"), 42),
            (("-m", "system_runtime"), 42),
        ]:
            self.assert_program("//third:app", value, *flags)
            self.assertEqual(self.actions().count("cpp_recipe"), 1)
            self.assert_program("//third:peer", 32, *flags)
            self.assertNotIn("cpp_recipe", self.actions())
            audit = self.read("//third:build[audit]", *flags)
            self.assertEqual(audit["commands"], {"C": 1, "CXX": 1})
            self.assertEqual(audit["links"], 1)
            self.assertEqual(audit["mode"], "Release" if flags == RELEASE else "Debug")
            self.assertEqual(
                audit["settings"]["CXX"]["-stdlib"],
                "libstdc++" if "system_runtime" in flags else "libc++",
            )
            self.assertEqual(
                audit["settings"]["CXX"]["lto"], "thin" if flags == RELEASE else "off"
            )
            self.assertEqual(
                audit["settings"]["C"]["sanitizers"],
                ["address"] if flags == ASAN else [],
            )
        self.replace("third/src/one.cc", "32", "33")
        self.assert_program("//third:app", 43)
        self.assertNotIn("cxx_compile main.cc", self.actions())
        self.replace("third/src/api.h.in", "@LEVEL@", "7")
        self.assert_program("//third:app", 46)
        self.assertIn("cxx_compile main.cc", self.actions())

    def test_cmake_module_scanning(self):
        self.write(
            "scan/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(name="build", src="src", audit=True, sub_targets=["lib/libapi.a"])
            prebuilt_cxx_library(name="api", static_lib=":build[lib/libapi.a]", preferred_linkage="static")
            cxx_binary(name="app", srcs=["main.cc"], deps=[":api"])
            """,
        )
        self.write(
            "scan/src/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.28)
            project(api LANGUAGES CXX)
            add_library(api STATIC api.cc)
            install(TARGETS api)
            """,
        )
        self.write(
            "scan/src/api.cc",
            """
            import std;
            int answer() { return std::stoi("42"); }
            """,
        )
        self.write("scan/main.cc", "int answer(); int main(){return answer();}")
        self.assert_program("//scan:app", 42)
        self.assertEqual(self.actions().count("cpp_recipe"), 1)

    def test_cmake_install_conflicts(self):
        self.write(
            "pkg/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(name="build", src="src", audit=select({
                "root//buck/config:compilation_mode[opt]": False,
                "DEFAULT": True,
            }))
            """,
        )
        self.write("pkg/src/one.cc", "#error should fail before compiling")
        self.write(
            "pkg/src/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(lib LANGUAGES CXX)
            add_library(one STATIC one.cc)
            target_compile_options(one PRIVATE -fno-rtti)
            install(TARGETS one)
            """,
        )
        self.buck2("build", "//pkg:build", error="rtti conflicts with Buck2 toolchain")
        self.buck2(
            "build", "//pkg:build", *RELEASE, error="should fail before compiling"
        )
        self.replace("pkg/src/CMakeLists.txt", "-fno-rtti", "-march=native")
        self.buck2(
            "build", "//pkg:build", error="-march conflicts with Buck2 toolchain"
        )
        self.replace("pkg/src/CMakeLists.txt", "-march=native", "-fno-sanitize=all")
        self.buck2(
            "build",
            "//pkg:build",
            *ASAN,
            error="sanitizers conflicts with Buck2 toolchain",
        )

        self.replace("pkg/src/CMakeLists.txt", "one STATIC", "one SHARED")
        self.replace(
            "pkg/src/CMakeLists.txt",
            "target_compile_options(one PRIVATE -fno-sanitize=all)",
            "target_link_options(one PRIVATE -stdlib=libstdc++)",
        )
        self.buck2(
            "build", "//pkg:build", error="link: -stdlib conflicts with Buck2 toolchain"
        )

        self.replace(
            "pkg/src/CMakeLists.txt",
            "target_link_options(one PRIVATE -stdlib=libstdc++)",
            'set(CMAKE_SHARED_LINKER_FLAGS "")',
        )
        self.buck2(
            "build", "//pkg:build", error="link: --rtlib conflicts with Buck2 toolchain"
        )
        self.replace(
            "pkg/src/CMakeLists.txt",
            'set(CMAKE_SHARED_LINKER_FLAGS "")',
            'set(CMAKE_CXX_FLAGS "")',
        )
        self.buck2(
            "build", "//pkg:build", error="-stdlib conflicts with Buck2 toolchain"
        )

    def test_cmake_package_metadata(self):
        self.write(
            "pkg/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(name="build", src="src", pic=True, sub_targets=["lib/libone.a"])
            prebuilt_cxx_library(name="sdk", static_lib=":build[lib/libone.a]", preferred_linkage="static")
            cxx_library(name="wrapper", srcs=["wrapper.cc"], deps=[":sdk"], preferred_linkage="shared")
            cxx_binary(name="app", srcs=["main.cc"], deps=[":wrapper"], runtime_dependency_handling="symlink")
            """,
        )
        self.write(
            "pkg/src/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(one LANGUAGES CXX)
            add_library(one STATIC one.cc)
            install(TARGETS one)
            """,
        )
        self.write("pkg/src/one.cc", "int value = 8; int answer(){return value;}")
        self.write("pkg/wrapper.cc", "int answer(); int call(){return answer();}")
        self.write("pkg/main.cc", "int call(); int main(){return call();}")
        self.assert_program("//pkg:app", 8, *RELEASE)
        self.assertTrue(
            (self.output("//pkg:build", *RELEASE) / "lib/libone.a").is_file()
        )

    def test_install_prefix_dependencies(self):
        self.write(
            "external/BUCK",
            """
            load("//buck/recipes:defs.bzl", "cmake_package")
            cmake_package(name="support_build", src="support", sub_targets=["lib/libsupport.a"])
            cmake_package(name="sdk_build", src="sdk", sub_targets=["public","lib/libsdk.a"], needs={"support": ":support_build"})
            prebuilt_cxx_library(name="support", static_lib=":support_build[lib/libsupport.a]", preferred_linkage="static")
            prebuilt_cxx_library(name="sdk", static_lib=":sdk_build[lib/libsdk.a]", preferred_linkage="static",
                deps=[":support"], header_dirs=[":sdk_build[public]"], exported_preprocessor_flags=["-DSDK_ENABLED"])
            cxx_binary(name="app", srcs=["main.cc"], headers=[], deps=[":sdk"])
            """,
        )
        self.write(
            "external/support/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(support LANGUAGES C)
            add_library(support STATIC support.c)
            install(TARGETS support)
            install(FILES support.h DESTINATION include)
            """,
        )
        self.write("external/support/support.h", "int support(void);")
        self.write("external/support/support.c", "int support(void){return 17;}")
        self.write(
            "external/sdk/CMakeLists.txt",
            """
            cmake_minimum_required(VERSION 3.25)
            project(sdk LANGUAGES CXX)
            find_path(SUPPORT_INCLUDES support.h PATHS ${CMAKE_PREFIX_PATH} PATH_SUFFIXES include NO_DEFAULT_PATH REQUIRED)
            add_library(sdk STATIC sdk.cc)
            target_include_directories(sdk PRIVATE "${SUPPORT_INCLUDES}")
            install(TARGETS sdk)
            install(FILES sdk.h DESTINATION public)
            """,
        )
        self.write(
            "external/sdk/sdk.cc",
            """
            extern "C" {
            #include <support.h>
            }
            int sdk(){return support()+25;}
            """,
        )
        self.write("external/sdk/sdk.h", "#ifdef SDK_ENABLED\nint sdk();\n#endif")
        self.write(
            "external/main.cc",
            """
            #if __has_include(<support.h>)
            #error Private dependency leaked
            #endif
            #include <sdk.h>
            int main(){return sdk();}
            """,
        )
        self.assert_program("//external:app", 42)
        self.assertEqual(self.actions().count("cpp_recipe"), 2)
        sdk = self.output("//external:sdk_build")
        shutil.copytree(sdk, self.work / "external/preinstalled")
        for path in ["lib/libsdk.a", "public"]:
            self.replace(
                "external/BUCK", f'":sdk_build[{path}]"', f'"preinstalled/{path}"'
            )
        self.assert_program("//external:app", 42)
        self.assertNotIn("cpp_recipe", self.actions())
        self.replace(
            "external/BUCK",
            'sub_targets=["public","lib/libsdk.a"]',
            'sub_targets=["../bad"]',
        )
        self.buck2(
            "build", "//external:sdk_build", error="relative path under the SDK prefix"
        )

    def test_cmake_char_abi(self):
        self.write(
            "pkg/BUCK",
            """
            load("//buck/recipes:defs.bzl","cmake_package")
            cmake_package(name="build",src="upstream",audit=True)
        """,
        )
        cmake = "pkg/upstream/CMakeLists.txt"
        self.write(
            cmake,
            """
            cmake_minimum_required(VERSION 3.28)
            project(example LANGUAGES CXX)
            add_library(example STATIC example.cc)
            target_compile_options(example PRIVATE -fno-signed-char)
            install(TARGETS example ARCHIVE DESTINATION lib)
        """,
        )
        self.write("pkg/upstream/example.cc", "int value(){return (char)255;}")
        self.buck2(
            "build", "//pkg:build", error="unsigned-char conflicts with Buck2 toolchain"
        )
        self.replace(cmake, "-fno-signed-char", "-funsigned-char -fsigned-char")
        self.buck2("build", "//pkg:build")
