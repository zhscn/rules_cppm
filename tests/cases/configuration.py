import json
import shutil
from pathlib import Path

from workspace import ASAN, RELEASE, ROOT


class Configuration:
    def test_toolchain_distribution(self):
        self.use_starter("--with-recipes")
        self.replace(
            ".buckconfig.local",
            f"llvm_prefix = {self.prefix}",
            "llvm_prefix = /unused-prefix",
        )
        self.replace(
            "buck/toolchains/BUCK",
            "default_toolchains(recipe_toolchain",
            'default_toolchains(distribution=":sdk", recipe_toolchain',
        )
        # A tiny SDK keeps this test offline even when LLVM lives under /usr.
        with (self.work / "buck/toolchains/BUCK").open("a") as file:
            file.write("""
genrule(
    name = "sdk",
    out = "llvm",
    srcs = ["sdk.sh", "version"],
    cmd = 'bash "$SRCDIR/sdk.sh" "$OUT" "$SRCDIR/version"',
)
""")
        self.write("buck/toolchains/version", "41")
        self.write(
            "buck/toolchains/sdk.sh",
            r"""
            set -eu
            mkdir -p "$1/bin"
            for tool in clang clang++ clang-scan-deps llvm-ar llvm-nm llvm-ranlib llvm-dwp; do
                printf '#!/bin/sh\nexec "%s/bin/%s" "$@"\n' "@PREFIX@" "$tool" > "$1/bin/$tool"
                chmod +x "$1/bin/$tool"
            done
            cp "$2" "$1/version"
            """.replace("@PREFIX@", self.prefix),
        )
        self.write(
            "check/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")
            load("//buck/recipes:defs.bzl", "cpp_recipe")
            cpp_recipe(name="probe", script="probe.sh")
            cpp_module(name="value", srcs=["value.cppm"], deps=["rules_cpp//:std"])
            cpp_module_binary(name="app", srcs=["main.cc"], deps=[":value"])
            """,
        )
        self.write(
            "check/probe.sh",
            """
            set -eu
            for tool in "$CC" "$CXX" "$AR" "$NM" "$RANLIB"; do
                test -x "$tool"
                test "${tool%/*}" = "${CC%/*}"
            done
            cp "${CC%/*}/../version" "$CMK_PREFIX/version"
            """,
        )
        self.write(
            "check/value.cppm",
            "export module value;\nimport std;\nexport int value() { return std::vector<int>{42}.front(); }",
        )
        self.write("check/main.cc", "import value;\nint main() { return value(); }")
        report = json.loads(self.buck2("run", "toolchains//:doctor"))
        root = Path(report["prefix"])
        self.assertTrue(str(root).startswith("buck-out/"))
        self.assertEqual(report["scanner"], str(root / "bin/clang-scan-deps"))
        self.assertEqual(report["tools"]["archiver"], [str(root / "bin/llvm-ar")])
        self.assertEqual((self.output("//check:probe") / "version").read_text(), "41\n")
        target = "//check:app"
        self.assert_program(target, 42)
        self.assert_program(target, 42)
        self.assertEqual(self.actions(), [])
        self.output("//check:app[dwp]", "-m", "split_dwarf")
        # Only a sibling of bin/ changes. The driver's resource files are inputs too.
        self.write("buck/toolchains/version", "42")
        self.assert_program(target, 42)
        actions = self.actions()
        for category in ["cpp_scan", "cpp_std", "cpp_compile", "cxx_link_executable"]:
            self.assertTrue(any(a.startswith(category) for a in actions), actions)
        self.assertEqual((self.output("//check:probe") / "version").read_text(), "42\n")
        self.replace(
            "buck/toolchains/BUCK",
            'distribution=":sdk"',
            'prefix="/usr", distribution=":sdk"',
        )
        self.buck2("build", target, error="Specify either prefix or distribution")

    def test_header_flags_stay_local(self):
        self.write(
            "ctx/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")
            cxx_library(name="headers", exported_preprocessor_flags=["-D_GLIBCXX_USE_CXX11_ABI=0"])
            cpp_module(name="lib", srcs=["lib.cppm"])
            cpp_module_binary(name="app", srcs=["main.cc"], deps=[":lib"])
        """,
        )
        self.write(
            "ctx/lib.cppm",
            """
            export module lib;
            #ifdef _GLIBCXX_USE_CXX11_ABI
            #error consumer flag leaked into the provider
            #endif
            export int value(){return 12;}
        """,
        )
        self.write(
            "ctx/main.cc",
            """
            import lib;
            #ifdef _GLIBCXX_USE_CXX11_ABI
            static_assert(_GLIBCXX_USE_CXX11_ABI == 0);
            int main(){return value()+1;}
            #else
            int main(){return value();}
            #endif
        """,
        )
        self.assert_program("//ctx:app", 12)
        self.replace("ctx/BUCK", 'deps=[":lib"]', 'deps=[":lib", ":headers"]')
        self.assert_program("//ctx:app", 13)
        self.assert_units(["main.cc"], ["main.cc"])
        for entry in self.compdb("//ctx:app"):
            self.assertEqual(
                "-D_GLIBCXX_USE_CXX11_ABI=0" in self.arguments(entry),
                entry["file"].endswith("main.cc"),
            )

    def test_coherent_variants(self):
        self.write(
            "variants/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")
            cpp_module(name="leaf", srcs=["leaf.cppm"], deps=["rules_cpp//:std.compat"])
            cpp_module(name="mid", srcs=["mid.cppm"], deps=[":leaf"])
            cpp_module_binary(name="a", srcs=["a.cc"], deps=[":mid"])
            cpp_module_binary(name="b", srcs=["b.cc"], deps=[":mid"])
        """,
        )
        self.write(
            "variants/leaf.cppm",
            """
            export module leaf;
            import std.compat;
            #ifndef _REENTRANT
            #error Expected -pthread on module providers
            #endif
            #ifndef __cpp_rtti
            export int value(){return 42;}
            #else
            export int value(){return 41;}
            #endif
        """,
        )
        self.write(
            "variants/mid.cppm",
            "export module mid;\nimport leaf;\nexport int get(){return value();}",
        )
        for name in ["a", "b"]:
            self.write(
                f"variants/{name}.cc",
                f"import mid;\nint main(){{return get();}} // {name}",
            )
        roots = ["//variants:a", "//variants:a?no_rtti", "//variants:b?no_rtti"]
        self.buck2("build", *roots)
        actions = self.actions()
        for kind, expected in [
            ("cpp_std", 4),
            ("cpp_scan", 7),
            ("cpp_compile", 7),
            ("cxx_link_executable", 3),
        ]:
            self.assertEqual(
                sum(a.split()[0] == kind for a in actions), expected, actions
            )
        for target, expected in zip(roots, [41, 42, 42]):
            self.assert_program(target, expected)
        self.write(
            "variants/leaf.cppm",
            (self.work / "variants/leaf.cppm").read_text().replace("42", "43"),
        )
        self.buck2("build", *roots)
        changed = self.actions()
        self.assertFalse(any(a.startswith("cpp_std") for a in changed))
        for target, expected in zip(roots, [41, 43, 43]):
            self.assert_program(target, expected)

    def test_clang_import_diagnostic(self):
        self.write(
            "edge/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")
            cpp_module(name="a", srcs=["a.cppm"], compiler_flags=["-fno-rtti"])
            cpp_module(name="b", srcs=["b.cppm"])
            cpp_module_binary(name="app", srcs=["main.cc"], deps=[":a", ":b"])
        """,
        )
        self.write("edge/a.cppm", "export module a;")
        self.write("edge/b.cppm", "export module b;")
        self.write("edge/main.cc", "import b;\nint main(){}")
        self.assert_program("//edge:app", 0)
        for imports in ["import a;\nimport b;", "import b;\nimport a;"]:
            self.write("edge/main.cc", imports + "\nint main(){}")
            plan = self.read("//edge:app[plan]")["main.cc"]
            self.assertCountEqual(plan["imports"], ["a", "b"])
            self.buck2("build", "//edge:app", error="-Wmodule-file-config-mismatch")

    def test_project_config(self):
        self.replace(
            "PACKAGE",
            "cpp_config()",
            'cpp_config(defaults=["production", "llvm_runtime"], aliases={"production": ["release", "no_rtti"]})',
        )
        self.write(
            "demo/BUCK",
            'load("@rules_cpp//:defs.bzl", "cpp_module_binary")\ncpp_module_binary(name="app")',
        )
        self.write("demo/main.cc", "int main(){}")
        self.replace(
            "buck/toolchains/BUCK",
            "default_toolchains(",
            'default_toolchains(standard = "26", ',
        )

        def arguments(*args):
            (entry,) = self.read("//demo:app[compilation-database]", *args)
            return entry["arguments"]

        hardening = "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_"
        production = arguments()
        self.assertIn("-std=c++26", production)
        self.assertIn("-fno-rtti", production)
        self.assertNotIn("-fno-rtti", arguments("-m", "rtti"))
        self.assertIn(hardening + "FAST", production)
        self.write(
            "demo/PACKAGE",
            """
            load("@prelude//cfg/modifier:set_cfg_modifiers.bzl", "set_cfg_modifiers")
            load("//buck/config:defs.bzl", "cpp_aliases")
            set_cfg_modifiers(cpp_aliases().debug)
            """,
        )
        debug = arguments()
        self.assertIn("-fno-rtti", debug)
        self.assertIn(hardening + "DEBUG", debug)
        prod = arguments("-m", "production")
        self.assertIn("-fno-rtti", prod)
        self.assertIn(hardening + "FAST", prod)

    def test_package_entry_points(self):
        self.use_starter()
        self.write(
            "math/PACKAGE",
            """
            load("@prelude//cfg/modifier:set_cfg_modifiers.bzl", "set_cfg_modifiers")
            load("//buck/config:defs.bzl", "cpp_aliases")
            set_cfg_modifiers(cpp_aliases().release)
        """,
        )

        def configured(root, *args):
            return self.buck2("cquery", f'filter("math:math", deps({root}))', *args)

        def command(root, *args):
            db = self.compdb(root, *args)
            return next(
                self.arguments(e) for e in db if e["file"].endswith("math.cppm")
            )

        lib, app = "//math:math", "//app:app"
        self.assertNotEqual(configured(lib), configured(app))
        self.assertEqual(configured(lib), configured(app, *RELEASE))
        self.buck2("build", lib, app)
        self.assertEqual(
            sum(a.startswith("cpp_compile root//math:math ") for a in self.actions()), 2
        )
        self.assertIn("-DNDEBUG", command(lib))
        self.assertNotIn("-DNDEBUG", command(app))
        self.assertNotIn("-DNDEBUG", command(lib, "-m", "debug"))
        self.assertIn("-DNDEBUG", command(app, *RELEASE))
        selector = lib + "[bmi][math.cppm]"
        self.assertNotEqual(self.output(selector), self.output(selector, "-m", "debug"))

    def test_runtime(self):
        # Also exercise libstdc++ on hosts that do not provide its module sources.
        self.write(
            "runtime/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            cpp_module_binary(name = "app", compiler_flags = ["-Werror"])
            """,
        )
        self.write(
            "runtime/main.cc",
            """
            #include <stdexcept>
            #include <string>
            void raise(std::string);
            int main() {
              try { raise("cross-unit exception"); }
              catch (const std::runtime_error& e) {
                if (std::string(e.what()) != "cross-unit exception") return 1;
            #ifdef _LIBCPP_VERSION
                return 10;
            #else
                return 20;
            #endif
              }
              return 2;
            }
            """,
        )
        self.write(
            "runtime/raise.cc",
            """
            #include <stdexcept>
            #include <string>
            void raise(std::string msg) { throw std::runtime_error(msg); }
            """,
        )
        for flags, stdlib, linker, rtlib in (
            ((), "libc++", "lld", "compiler-rt"),
            (("-m", "system_runtime"), "libstdc++", "ld", "libgcc"),
            (("-m", "libstdcxx"), "libstdc++", "lld", "compiler-rt"),
        ):
            with self.subTest(flags=flags):
                self.assert_program(
                    "//runtime:app", 10 if stdlib == "libc++" else 20, *flags
                )
                exe = self.output("//runtime:app", *flags)
                link = (exe.parent / (exe.name + ".cxx_link_argsfile")).read_text()
                for option in (
                    "-fuse-ld=" + linker,
                    "--rtlib=" + rtlib,
                    "--unwindlib=libgcc",
                ):
                    self.assertIn(option, link)
                for entry in self.read("//runtime:app[compilation-database]", *flags):
                    args = entry["arguments"]
                    self.assertEqual(args.count("-stdlib=" + stdlib), 1)
                    self.assertFalse(
                        any(
                            a.startswith(("-fuse-ld=", "--rtlib=", "--unwindlib="))
                            for a in args
                        )
                    )
                    self.assertEqual(
                        any("_LIBCPP_HARDENING_MODE" in a for a in args),
                        stdlib == "libc++",
                    )

    def test_modifiers(self):
        self.write(
            "client/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            cpp_module_binary(name = "app", deps=["rules_cpp//:std.compat"])
            """,
        )
        self.write(
            "client/main.cc",
            """
            import std.compat;
            int main() { return std::array{1, 2}.front() != 1; }
            """,
        )
        app = "//client:app"
        self.buck2("build", app, app + "?hardening_fast", app + "?release+asan")
        log = self.buck2("log", "what-ran")
        for name in ("std", "std.compat"):
            commands = [
                line for line in log.splitlines() if f"(cpp_std {name})" in line
            ]
            self.assertEqual(len(commands), 3, commands)
            for command in commands:
                self.assertIn("-stdlib=libc++", command)
                self.assertNotIn("-fuse-ld=", command)
            asan = [cmd for cmd in commands if "-fsanitize=address" in cmd]
            self.assertEqual(len(asan), 1, commands)
            self.assertIn("-flto=thin", asan[0])
            self.assertIn(
                "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST", asan[0]
            )
            self.assertEqual(
                sum("_LIBCPP_HARDENING_MODE_DEBUG" in cmd for cmd in commands), 1
            )

        def modules(*flags):
            (entry,) = self.read(app + "[compilation-database]", *flags)
            result = {}
            for arg in entry["arguments"]:
                if arg.startswith("-fmodule-file="):
                    _, name, path = arg.split("=", 2)
                    result[name] = path
            return result

        debug = modules()
        fast = modules("-m", "hardening_fast")
        self.assertEqual(debug.keys(), {"std", "std.compat"})
        for name in debug:
            self.assertNotEqual(debug[name], fast[name])
        self.buck2("run", app, *RELEASE, *ASAN)
        self.assertFalse(self.actions())
        self.buck2("run", app)
        self.assertFalse(self.actions())

    def test_independent_toolchain(self):
        # An existing workspace supplies only its toolchains and a project platform.
        # A library's PACKAGE must leave these choices to the consuming workspace.
        self.use_starter()
        library = self.work
        revision = self.git_commit(library, "math library")
        self.use_starter()
        self.git_cell("calc", library, revision)
        self.replace(
            ".buckconfig",
            "target_platform_detector_spec = ",
            "target_platform_detector_spec = target:calc//...->prelude//platforms:default ",
        )
        self.replace("app/BUCK", "//math:math", "calc//math:math")
        (self.work / "PACKAGE").unlink()
        shutil.rmtree(self.work / "buck/config")
        (self.work / "buck/toolchains/defs.bzl").unlink()
        self.write(
            "buck/toolchains/BUCK",
            """
            load("@prelude//toolchains:cxx.bzl", "system_cxx_toolchain")
            load("@prelude//tests:test_toolchain.bzl", "noop_test_toolchain")
            load("@prelude//toolchains:remote_test_execution.bzl", "remote_test_execution_toolchain")
            load("@prelude//toolchains:genrule.bzl", "system_genrule_toolchain")
            load("@prelude//toolchains:python.bzl", "system_python_bootstrap_toolchain")
            load("@rules_cpp//:toolchain.bzl", "module_toolchain")

            constraint(name="stage", values=["edit", "ship"], default="edit", visibility=["PUBLIC"])
            platform(name="ship", constraint_values=[":stage[ship]"], visibility=["PUBLIC"])
            system_genrule_toolchain(name="genrule", visibility=["PUBLIC"])
            system_python_bootstrap_toolchain(name="python_bootstrap", visibility=["PUBLIC"])
            noop_test_toolchain(name="test", visibility=["PUBLIC"])
            remote_test_execution_toolchain(name="remote_test_execution", visibility=["PUBLIC"])
            prefix = read_root_config("rules_cpp", "llvm_prefix")
            system_cxx_toolchain(
                name="cxx", compiler_type="clang",
                compiler=prefix+"/bin/clang", cxx_compiler=prefix+"/bin/clang++",
                linker=prefix+"/bin/clang++", archiver=prefix+"/bin/llvm-ar",
                cxx_flags=["-std=c++23", "-stdlib=libc++"] + select({
                    ":stage[ship]": ["-DSHIP"], "DEFAULT": [],
                }),
                link_flags=["-stdlib=libc++"], visibility=["PUBLIC"],
            )
            module_toolchain(name="modules", prefix=prefix, test_constraints=[":stage[edit]"])
            """,
        )
        app, lib = "//app:app", "calc//math:math"
        ship = ("--target-platforms", "toolchains//:ship")
        for flags in ((), ship):
            self.buck2("run", app, *flags)
            db = self.compdb(app, *flags)
            self.assertEqual(len(db), 2)
            for entry in db:
                args = self.arguments(entry)
                self.assertEqual("-DSHIP" in args, bool(flags))
                self.assertEqual(
                    "-DCPP_TEST=1" in args,
                    not flags and entry["file"].endswith("math.cppm"),
                )
                self.assertFalse(any("_LIBCPP_HARDENING_MODE" in arg for arg in args))
        self.buck2("test", lib)
        with self.assertRaisesRegex(AssertionError, "NO TESTS RAN"):
            self.buck2("test", lib, *ship)
        self.replace("buck/toolchains/BUCK", ', test_constraints=[":stage[edit]"]', "")
        self.buck2("test", lib, *ship)

    def test_prelude_toolchain(self):
        # Supply flags only to Prelude. Consumers must read its configured provider.
        self.write(
            "buck/toolchains/BUCK",
            """
            load("@prelude//toolchains:cxx.bzl", "system_cxx_toolchain")
            load("@prelude//toolchains:python.bzl", "system_python_bootstrap_toolchain")
            load("@prelude//toolchains:genrule.bzl", "system_genrule_toolchain")
            load("@rules_cpp//:toolchain.bzl", "module_toolchain")
            load("@root//buck/recipes:toolchain.bzl", "recipe_toolchain")
            load(":doctor.bzl", "toolchain_doctor")
            system_python_bootstrap_toolchain(name="python_bootstrap", visibility=["PUBLIC"])
            system_genrule_toolchain(name="genrule", visibility=["PUBLIC"])
            prefix = read_root_config("rules_cpp", "llvm_prefix")
            bindir = prefix + "/bin/"
            system_cxx_toolchain(
                name="cxx", compiler_type="clang",
                compiler=bindir+"clang", cxx_compiler=bindir+"clang++",
                linker=bindir+"clang++", archiver=bindir+"llvm-ar",
                nm=bindir+"llvm-nm", ranlib=bindir+"llvm-ranlib",
                c_flags=["-DFROM_C"],
                cxx_flags=["-std=c++23", "-stdlib=libc++", "-DFROM_CXX=42"],
                link_flags=["-stdlib=libc++", "-Wl,--as-needed"],
                visibility=["PUBLIC"],
            )
            module_toolchain(name="modules", prefix=prefix)
            toolchain_doctor()
            recipe_toolchain(
                name="recipes", prefix=prefix, standard="23", compilation_mode="dbg",
                visibility=["PUBLIC"],
            )
        """,
        )
        self.write(
            "client/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            load("//buck/recipes:defs.bzl", "cpp_recipe")
            cpp_module_binary(name="app", deps=["rules_cpp//:std"])
            cpp_recipe(name="pkg", script="build.sh")
        """,
        )
        self.write(
            "client/main.cc",
            """
            import std;
            int main(){ return std::array{FROM_CXX}.front(); }
        """,
        )
        self.write(
            "client/build.sh",
            """
            set -eu
            [[ $CFLAGS == *-DFROM_C* && $CXXFLAGS == *-DFROM_CXX=42* ]]
            [[ $LDFLAGS == *-Wl,--as-needed* ]]
            [[ $AR == */llvm-ar && $RANLIB == */llvm-ranlib && $NM == */llvm-nm ]]
            echo "$CMK_BUILD_TYPE" > "$CMK_PREFIX/result"
            cp "$CMK_TOOLCHAIN_FILE" "$CMK_PREFIX/sdk.cmake"
        """,
        )
        self.assert_program("//client:app", 42)
        self.assertIn("-DFROM_CXX=42", dict(self.commands())["cpp_std std"])
        report = json.loads(self.buck2("run", "toolchains//:doctor"))
        self.assertIn("-DFROM_CXX=42", report["module_flags"])
        self.assertIn("-Wl,--as-needed", report["link_flags"])
        package = self.output("//client:pkg")
        self.assertEqual((package / "result").read_text().strip(), "Debug")
        self.assertIn("CMAKE_CXX_STANDARD 23", (package / "sdk.cmake").read_text())
        self.replace("buck/toolchains/BUCK", 'standard="23", ', "")
        self.replace(
            "buck/toolchains/BUCK",
            'compilation_mode="dbg"',
            'compilation_mode="Profile"',
        )
        package = self.output("//client:pkg")
        self.assertEqual((package / "result").read_text().strip(), "Profile")
        self.assertNotIn("CMAKE_CXX_STANDARD", (package / "sdk.cmake").read_text())

    def test_toolchain_prefix(self):
        self.write(
            "local/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            cxx_library(name="base", srcs=["base.cc"])
            cpp_module_binary(name="app", srcs=["main.cc"], deps=[":base"])
        """,
        )
        self.write("local/base.cc", "int value(){return 42;}")
        self.write("local/main.cc", "int value(); int main(){return value();}")
        self.assert_program("//local:app", 42)
        updated = self.work / "alternate-llvm"
        updated.symlink_to(self.prefix, target_is_directory=True)
        self.replace(
            ".buckconfig.local",
            f"llvm_prefix = {self.prefix}",
            f"llvm_prefix = {updated}",
        )
        self.assert_program("//local:app", 42)
        self.assert_units(["main.cc"], ["main.cc"])
        self.assertIn("cxx_compile base.cc", self.actions())
        self.assertIn("cxx_link_executable", self.actions())

    def test_doctor(self):
        shutil.copy(ROOT / "buck2", self.work / "buck2")
        report = json.loads(self.buck2("run", "toolchains//:doctor", *RELEASE))
        self.assertEqual(report["compiler"], [self.prefix + "/bin/clang++"])
        self.assertEqual(report["tools"]["archiver"], [self.prefix + "/bin/llvm-ar"])
        self.assertEqual(report["mode"], "opt")
        self.assertEqual(report["pic_behavior"], "module-pic")
        self.assertTrue(report["buck2_pin"]["digest"])
        self.assertTrue(report["target"])
        self.assertIn("-lc++", report["link"]["runtime"])
        self.assertNotIn("cmake_version", report)
        self.assertEqual(report["errors"], [])
        self.assertFalse(
            any(
                action.startswith(("cpp_scan", "cpp_compile", "cpp_recipe"))
                for action in self.actions()
            )
        )
        plain = "toolchains//:doctor"
        defaults = json.loads(self.buck2("run", plain))
        self.assertNotIn("cmake_version", defaults)
        self.assertEqual(defaults["pic_behavior"], "module-pic")
        bindir = self.work / "missing/bin"
        bindir.mkdir(parents=True)
        self.replace(
            ".buckconfig.local",
            f"llvm_prefix = {self.prefix}",
            f"llvm_prefix = {bindir.parent}",
        )
        self.buck2("run", plain, error="Set llvm_prefix")
        for tool in ("clang++", "llvm-ar"):
            (bindir / tool).symlink_to(Path(self.prefix) / "bin" / tool)
        self.write("missing/bin/clang-scan-deps", "#!/bin/sh\necho LLVM version 1.0.0")
        (bindir / "clang-scan-deps").chmod(0o755)
        self.buck2("run", plain, error="Compiler and scanner versions differ")

    def test_recipe_audit_settings(self):
        import runpy

        settings = runpy.run_path(str(ROOT / "buck/recipes/audit.py"))["settings"]
        vectors = [
            (["-fno-signed-char"], "unsigned-char", True),
            (["-funsigned-char"], "unsigned-char", True),
            (["-funsigned-char", "-fsigned-char"], "unsigned-char", False),
            (["-fno-signed-char", "-fno-unsigned-char"], "unsigned-char", False),
            (["-fpack-struct"], "pack-struct", "1"),
            (["-fpack-struct=2", "-fno-pack-struct"], "pack-struct", "default"),
            (["-U_GLIBCXX_DEBUG"], "_GLIBCXX_DEBUG", None),
            (["-D_GLIBCXX_DEBUG", "-U", "_GLIBCXX_DEBUG"], "_GLIBCXX_DEBUG", None),
            (["-U_GLIBCXX_DEBUG", "-D", "_GLIBCXX_DEBUG=1"], "_GLIBCXX_DEBUG", "1"),
        ]
        for flags, key, expected in vectors:
            with self.subTest(flags=flags):
                actual = settings(flags, True)
                if expected is None:
                    self.assertNotIn(key, actual)
                else:
                    self.assertEqual(actual[key], expected)
