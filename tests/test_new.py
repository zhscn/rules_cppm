import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import new


class Starter(unittest.TestCase):
    def test_existing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            user = root / "BUCK"
            user.write_text("keep")
            with self.assertRaisesRegex(ValueError, "new or empty"):
                new.create(root)
            self.assertEqual(user.read_text(), "keep")

    def test_native(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "native"
            new.create(dest)
            for name in (".clang-format", ".clang-tidy"):
                self.assertEqual((dest / name).read_bytes(), (new.ROOT / name).read_bytes())
            launcher = dest / "buck2"
            self.assertTrue(launcher.stat().st_mode & 0o111)
            self.assertEqual(launcher.read_bytes(), (new.ROOT / "buck2").read_bytes())
            self.assertFalse((dest / "vendor").exists())
            for package, source in [("math", "math.cppm"), ("app", "main.cc")]:
                self.assertTrue((dest / package / source).is_file())
                self.assertNotIn("srcs", (dest / package / "BUCK").read_text())
            self.assertFalse((dest / "buck/recipes").exists())
            self.assertFalse((dest / "buck/gcc_modules").exists())
            self.assertFalse(list((dest / "buck/rules_cpp").glob("gcc.*")))
            for name in ("defs.bzl", "native.bzl", "toolchain.bzl"):
                self.assertTrue((dest / "buck/rules_cpp" / name).is_file())
            for package in ("config", "toolchains"):
                for name in ("BUCK", "defs.bzl"):
                    self.assertTrue((dest / "buck" / package / name).is_file())
                self.assertFalse((dest / "buck/rules_cpp" / package).exists())
            self.assertFalse(list((dest / "buck/rules_cpp").rglob("__pycache__")))
            self.assertIn(
                "default_toolchains()", (dest / "buck/toolchains/BUCK").read_text()
            )
            config = (dest / ".buckconfig").read_text()
            self.assertIn("toolchains = buck/toolchains", config)
            self.assertIn("rules_cpp = buck/rules_cpp", config)

    def test_recipes(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "demo"
            new.create(dest, with_recipes=True)
            for name in (
                "BUCK",
                "defs.bzl",
                "sdk.bzl",
                "toolchain.bzl",
                "recipe.py",
                "install.sh",
                "audit.py",
            ):
                self.assertTrue((dest / "buck/recipes" / name).is_file())

    def test_gcc_extension(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "demo"
            new.create(dest, with_gcc=True)
            self.assertFalse((dest / "buck/recipes").exists())
            self.assertIn(
                "gcc_toolchains()", (dest / "buck/toolchains/BUCK").read_text()
            )
            for name in ("BUCK", "defs.bzl"):
                self.assertTrue((dest / "buck/gcc_modules" / name).is_file())
