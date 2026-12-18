import json
import subprocess

from workspace import RELEASE


class Checks:
    def test_native_format(self):
        self.write(
            "style/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            genrule(name="generated", out="generated.h", cmd="echo 'int    x;' > $OUT")
            cpp_module_binary(name="lib", headers=["a.h",":generated"])
            """,
        )
        self.write("style/a.h", "int     f();")
        self.write("style/src/unit.cppm", "int main() {}\nint *x;")
        self.write("style/.clang-format", "BasedOnStyle: LLVM")
        target = "//style:lib"
        fmt = target + "[fmt]"
        report = self.read(fmt)
        self.assertEqual(report["data"]["status"], "failure")
        self.assertEqual([f["source"] for f in report["findings"]], ["style/a.h"])
        self.assertIn("+int f();", report["findings"][0]["diff"])
        self.assertCountEqual(
            self.actions(),
            ["cpp_fmt a.h", "cpp_fmt src/unit.cppm", "cpp_check_report fmt"],
        )
        self.buck2("run", fmt, "--", "--diff", error="+int f();")
        self.assertEqual(self.actions(), [])
        self.assertEqual((self.work / "style/a.h").read_text(), "int     f();\n")
        self.buck2("build", target)
        self.assertFalse(any(a.startswith("cpp_fmt") for a in self.actions()))
        self.buck2(
            "build",
            target,
            "--enable-optional-validations",
            "cpp_fmt",
            error="needs formatting",
        )
        self.write("style/a.h", "int f();")
        self.buck2("run", fmt)
        self.assertCountEqual(self.actions(), ["cpp_fmt a.h", "cpp_check_report fmt"])
        self.buck2("build", target, "--enable-optional-validations", "cpp_fmt")
        self.write("style/.clang-format", "BasedOnStyle: Google")
        self.buck2("run", fmt + "[src/unit.cppm]", error="needs formatting")
        self.assertEqual(self.actions(), ["cpp_fmt src/unit.cppm"])
        self.buck2("build", fmt)
        self.buck2("build", fmt, *RELEASE)
        self.assertFalse(any(a.startswith("cpp_fmt ") for a in self.actions()))

    def test_shared_format_config(self):
        self.replace(".buckconfig", "[cells]", "[cells]\napi = api")
        self.replace(
            ".buckconfig",
            "target_platform_detector_spec = ",
            "target_platform_detector_spec = target:api//...->prelude//platforms:default ",
        )
        self.write("config/BUCK", 'export_file(name="style",visibility=["PUBLIC"])')
        self.write("config/style", "BasedOnStyle: Google")
        self.replace(
            "PACKAGE", "cpp_config()", 'cpp_config(format_config="//config:style")'
        )
        self.write(
            "api/BUCK",
            'load("@rules_cpp//:defs.bzl","cpp_module_binary")\ncpp_module_binary(name="lib")',
        )
        self.write("api/main.cc", "int main() {}")
        self.write("api/only.hpp", "int* ptr;")
        self.buck2("run", "api//:lib[fmt]")
        self.write("config/style", "BasedOnStyle: LLVM")
        self.buck2("run", "api//:lib[fmt]", error="only.hpp needs formatting")

    def test_starter_check_policy(self):
        self.use_starter()
        self.write("app/main.cc", "int *ptr = 0;\nint main() {}")
        app = "//app:app"
        self.buck2("run", app + "[check-all]")
        self.write("buck/config/.clang-tidy", "Checks: '-*,modernize-use-nullptr'")
        self.buck2("run", app + "[check-all]", error="use nullptr")
        self.assert_units([], [])
        self.assertTrue(any(a.startswith("cpp_tidy ") for a in self.actions()))
        self.assertNotIn("cpp_fmt main.cc", self.actions())
        self.write("buck/config/.clang-format", "BasedOnStyle: Google")
        self.buck2("run", app + "[check-all]", error="needs formatting")
        self.assertIn("cpp_fmt main.cc", self.actions())
        self.assertFalse(any(a.startswith("cpp_tidy ") for a in self.actions()))
        self.write("app/override", "BasedOnStyle: LLVM")
        self.replace(
            "app/BUCK", 'name = "app"', 'name = "app", format_config = "override"'
        )
        self.buck2("run", app + "[fmt]")

    def test_native_lint(self):
        self.write(
            "mini/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            cpp_module_binary(name="app", preprocessor_flags=["-DMODE=1"])
            """,
        )
        self.write("mini/.clang-tidy", "Checks: '-*,modernize-use-nullptr'")
        self.write("mini/a.h", "#define A 1")
        self.write("mini/unused.h", "#define UNUSED 1")
        self.write("mini/analyzer.h", "#define UNUSED_BY_COMPILER 1")
        self.write(
            "mini/a.cc",
            """
            #include "a.h"
            #ifdef __clang_analyzer__
            #include "analyzer.h"
            #endif
            #if MODE != 1
            #error missing target options
            #endif
            int *ptr = 0;
            int a() { return A; }
            """,
        )
        self.write("mini/util.cppm", "int value() { return 1; }")
        self.write("mini/main.cc", "int value();\nint main() { return value(); }")
        target = "//mini:app"
        lint = target + "[lint]"
        self.assertFalse((self.work / ".git").exists())

        def check(*expected, flags=()):
            report = self.read(lint, *flags)
            actions = self.actions()
            actual = [a.split(" ", 2)[2] for a in actions if a.startswith("cpp_tidy ")]
            self.assertCountEqual(actual, expected, actions)
            self.assertFalse(
                any(a.startswith(("cpp_fmt ", "cxx_link_executable")) for a in actions)
            )
            return report

        sources = ["util.cppm", "main.cc", "a.cc"]
        report = check(*sources)
        self.assertIn("modernize-use-nullptr", report["data"]["message"])
        self.assertIn("ReplacementText:", report["findings"][0]["fixes"])
        self.assertIn("mini/a.cc", report["findings"][0]["digests"])
        self.assert_units(sources, [])
        self.assertEqual(report, check())
        self.buck2("run", lint + "[a.cc]", error="modernize-use-nullptr")
        self.assertEqual(self.actions(), [])
        self.replace("mini/unused.h", "1", "2")
        check()
        self.replace("mini/analyzer.h", "1", "2")
        check("a.cc")
        self.assert_units([], [])
        self.replace("mini/a.h", "1", "2")
        check("a.cc")
        self.replace("mini/util.cppm", "return 1", "return 2")
        check("util.cppm")
        self.write("mini/.clang-format", "BasedOnStyle: Google")
        check()
        check(*sources, flags=RELEASE)
        self.buck2("build", target)
        self.assertFalse(any(a.startswith("cpp_tidy ") for a in self.actions()))
        self.buck2(
            "build",
            target,
            "--enable-optional-validations",
            "cpp_lint",
            error="modernize-use-nullptr",
        )
        self.write("mini/.clang-tidy", "Checks: '-*,modernize-use-auto'")
        self.assertEqual(check(*sources)["data"]["status"], "success")
        self.assert_units([], [])
        self.buck2("build", target, "--enable-optional-validations", "cpp_lint")
        self.buck2("run", target + "[check-all]", error="needs formatting")

    def test_check_bxl(self):
        self.use_starter()
        self.assertFalse((self.work / ".git").exists())
        self.write("math/other.h", "int    other();")
        checker = self.checker()

        def check(*args, code=0):
            result = subprocess.run(
                [checker, *args],
                cwd=self.work,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(result.returncode, code, result.stdout + result.stderr)
            return json.loads(result.stdout)

        self.write(
            "alias/BUCK",
            'alias(name="wrapped",actual="//math:math")',
        )
        self.assertEqual(
            check("lint", "--json", "--deps", "//alias:wrapped")["diagnostics"],
            check("lint", "--json", "//math:math")["diagnostics"],
        )
        self.assertEqual(check("fmt", "--json", "//app:app")["diagnostics"], [])
        result = check("fmt", "--json", "--deps", "--diff", "//app:app", code=1)
        self.assertEqual(len(result["targets"]), 2)
        self.assertIn("+int other();", result["diagnostics"][0]["message"])
        self.assertEqual(
            result, check("fmt", "--json", "--diff", "//app:app", "//math:math", code=1)
        )
        self.write("app/.clang-tidy", "Checks: '-*,modernize-use-nullptr'")
        self.write(
            "app/main.cc",
            """
            import math;
            #ifdef NDEBUG
            int *ptr = 0;
            #endif
            int main() { return square(4) != 16; }
            """,
        )
        self.assertFalse(check("lint", "--json", "//app:app")["diagnostics"])
        release = check("all", "--json", *RELEASE, "//...", code=1)
        self.assertEqual({d["kind"] for d in release["diagnostics"]}, {"fmt", "lint"})
        self.assertIn("modernize-use-nullptr", str(release))
        self.assertEqual(release, check("all", "--json", *RELEASE, "//...", code=1))

    def test_check_fixes(self):
        self.write(
            "work/BUCK",
            """
            load("@rules_cpp//:defs.bzl","cpp_module_binary")
            cpp_module_binary(name="lib")
            """,
        )
        self.write(
            "work/.clang-tidy",
            "Checks: '-*,modernize-use-nullptr'\nHeaderFilterRegex: '.*'",
        )
        self.write("work/shared.h", "inline int *f() { return 0; }")
        self.write("work/a.cc", '#include "shared.h"\nint *a = 0;')
        self.write("work/b.cc", '#include "shared.h"\nint *b = 0;')
        self.write("work/unused.h", "int     unused();")
        checker = self.checker()

        def fix(kind):
            result = subprocess.run(
                [checker, kind, "--fix", "--json", "//work:lib"],
                cwd=self.work,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(json.loads(result.stdout)["diagnostics"], [])

        self.read("//work:lib[check-all]")
        fix("lint")
        for path in ["work/a.cc", "work/b.cc", "work/shared.h"]:
            self.assertIn("nullptr", (self.work / path).read_text())
        self.assertIn("     ", (self.work / "work/unused.h").read_text())
        fix("fmt")
        self.assertEqual((self.work / "work/unused.h").read_text(), "int unused();\n")
        self.buck2("run", "//work:lib[check-all]")
        self.assertFalse(
            any(a.startswith(("cpp_tidy ", "cpp_fmt ")) for a in self.actions())
        )

    def test_ide_root_cell(self):
        self.use_starter()
        self.replace(".buckconfig", "root = .", "app_root = .")
        self.replace(".buckconfig", "target:root//", "target:app_root//")
        prepared = self.ide("prepare", "--file", "app/main.cc")
        self.assertEqual(
            prepared,
            self.ide("prepare", "--target", "app_root//app:app", "--file", "main.cc"),
        )
        self.assertEqual(
            json.loads(prepared.read_text())[0]["file"], str(self.work / "app/main.cc")
        )

    def test_report_inputs(self):
        self.use_starter()
        app = "//app:app"
        self.buck2("build", app, app + "[impact]")
        self.replace(
            "buck/rules_cpp/checks.py", "def impact(", "# Report edit\ndef impact("
        )
        self.buck2("build", app)
        self.assert_units([], [])
        report = self.read(app + "[impact]")
        self.assertIn("math", report["importers"])
        self.assertEqual(self.actions(), ["cpp_impact"])

    def test_bxl(self):
        self.use_starter()
        app = ("--target", "root//app:app")
        prepared = self.ide("prepare", "--file", "app/main.cc")
        self.assertEqual(len(json.loads(prepared.read_text())), 1)
        self.assertNotIn("cxx_link_executable", self.buck2("log", "what-ran"))
        self.assertNotIn("cpp_compile root//app:app main.cc", self.actions())
        debug = self.compdb("//app:app")
        release = self.compdb("//app:app", *RELEASE)
        for entries, optimized in [(debug, False), (release, True)]:
            self.assertEqual(len(entries), 2)
            for entry in entries:
                self.assertEqual("-DNDEBUG" in self.arguments(entry), optimized)
        self.assertIn(
            "math", json.loads(self.ide("impact", *app).read_text())["importers"]
        )
        self.write(
            "app/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary")
            genrule(name="gen", out="run.cc", cmd="cp $(location :input) $OUT")
            export_file(name="input", src="main.cc")
            cpp_module_binary(name="app", srcs=[":gen"], deps=["//math:math"])
        """,
        )
        self.replace(
            "app/BUCK",
            'export_file(name="input", src="main.cc")',
            'export_file(name="input", src="main.cc")\ncpp_module_binary(name="other", srcs=["main.cc"], deps=["//math:math"])',
        )
        self.buck2(
            "bxl",
            "rules_cpp//tools:ide.bxl:prepare",
            "--",
            "--file",
            "app/main.cc",
            error="Specify --target",
        )
        generated = self.ide("prepare", *app, "--file", "run.cc")
        self.assertIn("run.cc", generated.read_text())

    def test_prepare(self):
        self.write(
            "client/BUCK",
            """
            load("@rules_cpp//:defs.bzl", "cpp_module_binary", "cpp_module")
            cpp_module(name="core",srcs=["core.cppm"])
            genrule(name="generated",out="generated.cc",cmd='echo "import core;" > "$OUT" && echo "int main(){return value;}" >> "$OUT"')
            cpp_module_binary(name="app",srcs=[":generated","unused.cc"], deps=[":core"])
            cpp_module_binary(name="other",srcs=[":generated"],deps=[":core"],preprocessor_flags=["-DOTHER"])
        """,
        )
        self.write(
            "client/core.cppm", "export module core; export constexpr int value=1;"
        )
        self.write("client/unused.cc", "int unused() {return invalid;}")
        for name, flags in [("app", ()), ("other", RELEASE)]:
            db = self.read(f"//client:{name}[prepare][generated.cc]", *flags)
            self.assertEqual(len(db), 1)
            args = db[0]["arguments"]
            self.assertEqual("-DOTHER" in args, name == "other")
            self.assertFalse(
                any(
                    a.startswith(
                        (
                            "cxx_link_executable",
                            "cpp_compile root//client:" + name + " generated.cc",
                        )
                    )
                    for a in self.actions()
                )
            )
            subprocess.run(
                [a for a in args if a != "-c"] + ["-fsyntax-only"],
                cwd=self.work,
                check=True,
            )

    def test_unit_outputs(self):
        self.write(
            "client/BUCK",
            'load("@rules_cpp//:defs.bzl", "cpp_module")\ncpp_module(name="app",module="core")',
        )
        self.write("client/src/core.cppm", "export module core;\nexport import :part;")
        self.write(
            "client/part.cc", "export module core:part; export int n(){return 1;}"
        )
        self.write("client/unused.cc", "module core:unused;")
        self.write("client/main.cc", "import core;\nint main(){return n();}")
        target = "//client:app"
        self.assertTrue(self.output(target + "[bmi][src/core.cppm]").is_file())
        commands = self.actions()
        self.assertNotIn("cxx_link_executable", self.buck2("log", "what-ran"))
        self.assertFalse(
            any(
                a.startswith("cpp_compile ") and a.endswith(("unused.cc", "main.cc"))
                for a in commands
            )
        )
        for suffix in ["[bmi][part.cc]", "[object][unused.cc]", "[object][main.cc]"]:
            self.assertTrue(self.output(target + suffix).is_file())
        self.buck2("build", target + "[bmi][unused.cc]", error="does not emit a BMI")

    def test_validation(self):
        self.use_starter()
        self.checker()
        self.write(
            "BUCK",
            """
            genrule(name="check", srcs=["checker"], out="check", executable=True,
                    cmd="cp $SRCS $OUT && chmod +x $OUT", visibility=["PUBLIC"])
        """,
        )
        self.replace(
            "app/BUCK", 'name = "app"', 'name = "app", module_checker="//:check"'
        )
        args = ("--target", "root//app:app")
        result = self.ide("modules", *args)
        self.assertEqual(json.loads(result.read_text())["data"]["status"], "success")
        self.assertFalse(any(a.startswith("cpp_compile") for a in self.actions()))
        self.buck2("build", "//app")
        self.assertNotIn("cpp_module_validation", self.actions())
        self.write("math/extra.cppm", "export module math:extra;")
        self.buck2("build", "//app", error="unexported-interface-partition")
        self.replace(
            "math/math.cppm",
            "export module math;",
            "export module math;\nexport import :extra;",
        )
        self.buck2("build", "//app")

        self.replace("app/BUCK", '"//math:math"', '"//math:math", "rules_cpp//:std"')
        self.write("app/main.cc", "import std;\nimport missing;\nint main(){}")
        self.buck2("build", "//app:app[module-check]", error="missing-provider")

    def test_fix_git_cell(self):
        self.use_starter()
        repo = self.work
        self.write(
            "math/math.cppm",
            "export module math;\nexport int    square(int n){return n*n;}",
        )
        revision = self.git_commit(repo, "math")
        self.use_starter()
        self.git_cell("calc", repo, revision)
        self.replace("app/BUCK", "//math:math", "calc//math:math")
        self.write("app/main.cc", "import math;\nint    main(){return square(4)!=16;}")
        result = subprocess.run(
            [self.checker(), "fmt", "--deps", "--fix", "--json", "//app:app"],
            cwd=self.work,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("int main()", (self.work / "app/main.cc").read_text())
        (diagnostic,) = json.loads(result.stdout)["diagnostics"]
        self.assertIn("math.cppm", diagnostic["message"])
