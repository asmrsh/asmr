#!/usr/bin/env python3
"""Exercise WAT builds with real WABT validation and Wasmtime execution."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


if len(sys.argv) < 2:
    raise SystemExit("usage: build-wasm.py /path/to/asmr")
ASMR = Path(sys.argv.pop(1)).resolve()


def executable(value):
    path = shutil.which(value)
    if not path:
        raise SystemExit(f"required executable not found: {value}")
    return str(Path(path).resolve())


COMPILER = executable(os.environ.get("ASMR_WAT2WASM", "wat2wasm"))
RUNTIME = executable(os.environ.get("ASMR_WASMTIME", "wasmtime"))
validator = Path(COMPILER).with_name("wasm-validate")
VALIDATOR = executable(str(validator) if validator.is_file() else "wasm-validate")
CORE = "wasm32-unknown-unknown"
WASI = "wasm32-wasip1"
ADD = '''(module
  (func (export "add") (param i32 i32) (result i32)
    local.get 0
    local.get 1
    i32.add))
'''
NATIVE = '''.text
.globl _start
_start:
    movl $17, %edi
    movl $60, %eax
    syscall
.section .note.GNU-stack,"",@progbits
'''
WASI_COMMAND = r'''(module
  (import "wasi_snapshot_preview1" "fd_write"
    (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "args_sizes_get"
    (func $args_sizes_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "args_get"
    (func $args_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit"
    (func $proc_exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 64) "hello wasm\n")
  (data (i32.const 80) "\n")
  (func $write (param $pointer i32) (param $length i32)
    i32.const 0
    local.get $pointer
    i32.store
    i32.const 4
    local.get $length
    i32.store
    i32.const 1
    i32.const 0
    i32.const 1
    i32.const 8
    call $fd_write
    drop)
  (func (export "_start")
    (local $argc i32) (local $index i32)
    (local $pointer i32) (local $length i32)
    i32.const 16
    i32.const 20
    call $args_sizes_get
    drop
    i32.const 256
    i32.const 4096
    call $args_get
    drop
    i32.const 64
    i32.const 11
    call $write
    i32.const 16
    i32.load
    local.set $argc
    i32.const 1
    local.set $index
    block $done
      loop $arguments
        local.get $index
        local.get $argc
        i32.ge_u
        br_if $done
        i32.const 256
        local.get $index
        i32.const 4
        i32.mul
        i32.add
        i32.load
        local.set $pointer
        i32.const 0
        local.set $length
        block $string_done
          loop $string_length
            local.get $pointer
            local.get $length
            i32.add
            i32.load8_u
            i32.eqz
            br_if $string_done
            local.get $length
            i32.const 1
            i32.add
            local.set $length
            br $string_length
          end
        end
        local.get $pointer
        local.get $length
        call $write
        i32.const 80
        i32.const 1
        call $write
        local.get $index
        i32.const 1
        i32.add
        local.set $index
        br $arguments
      end
    end
    i32.const 23
    call $proc_exit))
'''


class WasmBuildTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="asmr-wasm-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.env = os.environ | {
            "ASMR_WAT2WASM": COMPILER,
            "ASMR_WASMTIME": RUNTIME,
        }
        self.env.pop("ASMR_TARGET", None)

    def write(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data)
        return path

    def project(self, *, kind="lib", entry="src/main.wat", source=ADD,
                target=CORE, metadata="package"):
        wasi = target == WASI
        fields = ('arch = ["wasm32"]\n'
                  f'os = ["{"wasi" if wasi else "none"}"]\n'
                  f'abi = "{"wasip1" if wasi else "none"}"\n'
                  'assembler = "wat"\n')
        manifest = ('[package]\nname = "example"\nversion = "0.1.0"\n'
                    f'kind = "{kind}"\nentry = "{entry}"\n')
        if metadata == "package":
            manifest += fields
        else:
            manifest += ('arch = ["x86_64"]\nos = ["linux"]\n'
                         'abi = "sysv"\nassembler = "gas"\n\n[target]\n'
                         'arch = [ "wasm32" ]\n'
                         f'os = [ "{"wasi" if wasi else "none"}" ]\n'
                         f'abi = [ "{"wasip1" if wasi else "none"}" ]\n'
                         'assembler = [ "wat" ]\n')
        self.write("asmr.toml", manifest)
        self.write(entry, source)

    def command(self, *args, overrides=None):
        return subprocess.run([ASMR, *args], cwd=self.root,
                              env=self.env | (overrides or {}),
                              text=True, capture_output=True, timeout=30)

    def successful(self, *args, overrides=None):
        result = self.command(*args, overrides=overrides)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def output(self, target=CORE):
        return self.root / "build" / target / "example.wasm"

    def validate(self, path):
        result = subprocess.run([VALIDATOR, path], text=True,
                                capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def add_result(self, path, expected=42):
        self.validate(path)
        result = subprocess.run([RUNTIME, "run", "--invoke", "add", path, "20", "22"],
                                text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), str(expected), result)

    def test_package_metadata_builds_and_executes_core_module(self):
        self.project()
        self.successful("build")
        self.add_result(self.output())
        self.assertFalse((self.root / "build" / "example").exists())

    def test_target_array_metadata_overrides_package_metadata(self):
        for target in (CORE, WASI):
            with self.subTest(target=target):
                self.project(metadata="target", target=target)
                self.successful("build")
                self.add_result(self.output(target))

    def test_literal_entry_preserves_spaces(self):
        self.project(entry="include/example/module with spaces.wat")
        manifest = self.root / "asmr.toml"
        manifest.write_text(manifest.read_text().replace(
            'entry = "include/example/module with spaces.wat"',
            "entry = 'include/example/module with spaces.wat'"))
        self.successful("build")
        self.add_result(self.output())

    def test_literal_build_target_and_cli_environment_precedence(self):
        self.project()
        manifest = self.root / "asmr.toml"
        manifest.write_text(manifest.read_text() + f"\n[build]\ntarget = '{WASI}'\n")
        self.successful("build")
        self.add_result(self.output(WASI))
        self.successful("build", overrides={"ASMR_TARGET": CORE})
        self.add_result(self.output(CORE))
        self.successful("build", "--target", WASI, overrides={"ASMR_TARGET": CORE})
        self.add_result(self.output(WASI))

    def test_target_source_selection_and_native_coexistence(self):
        self.write("asmr.toml", '[package]\nname="example"\nversion="0.1.0"\n'
                   'kind="bin"\nentry="src/main.s"\nassembler="gas"\n')
        self.write("src/main.s", NATIVE)
        self.write("src/main.wat", "invalid WAT must not be selected")
        architecture = self.write("src/wasm32/main.wat", ADD.replace(
            "    i32.add))", "    i32.add\n    i32.const 1\n    i32.add))"))
        specific = self.write(f"src/{CORE}/main.wat", ADD)
        self.successful("build", "--target", CORE)
        self.add_result(self.output())
        specific.unlink()
        specific.parent.rmdir()
        self.successful("build", "--target", CORE)
        self.add_result(self.output(), 43)
        architecture.unlink()
        architecture.parent.rmdir()
        failed = self.command("build", "--target", CORE)
        self.assertNotEqual(failed.returncode, 0, failed)
        self.assertFalse(self.output().exists())
        self.successful("build", "--no-check")
        native = self.root / "build/example"
        self.assertEqual(native.read_bytes()[:4], b"\x7fELF")
        result = self.command("run", "--no-check")
        self.assertEqual(result.returncode, 17, result.stdout + result.stderr)

    def test_wasip1_stdout_exit_and_guest_option_arguments(self):
        self.project(kind="bin", target=WASI, source=WASI_COMMAND)
        guest = ("--target", "guest", "--release", "--no-check", "two words")
        expected = "hello wasm\n" + "\n".join(guest) + "\n"
        for options in ((), ("--target", WASI)):
            with self.subTest(options=options):
                result = self.command("run", *options, "--", *guest)
                self.assertEqual(result.returncode, 23, result.stdout + result.stderr)
                self.assertTrue(result.stdout.endswith(expected), result.stdout + result.stderr)
                self.validate(self.output(WASI))

    def test_invalid_wat_type_error_and_missing_compiler_remove_old_output(self):
        self.project()
        failures = (
            ("syntax", "(module (func", {}),
            ("type", '(module (func (result i32) f64.const 1))', {}),
            ("compiler", ADD, {"ASMR_WAT2WASM": str(self.root / "missing compiler")}),
        )
        for reason, source, overrides in failures:
            with self.subTest(reason=reason):
                self.write("src/main.wat", ADD)
                self.successful("build")
                self.assertTrue(self.output().is_file())
                self.write("src/main.wat", source)
                result = self.command("build", overrides=overrides)
                self.assertNotEqual(result.returncode, 0, result)
                self.assertIn("WAT compilation failed", result.stdout + result.stderr)
                self.assertFalse(self.output().exists())
                self.assertFalse(self.output().with_suffix(".wasm.tmp").exists())

    def test_missing_source_removes_old_output(self):
        self.project()
        self.successful("build")
        (self.root / "src/main.wat").unlink()
        result = self.command("build")
        self.assertNotEqual(result.returncode, 0, result)
        self.assertIn("WAT entry not found", result.stdout + result.stderr)
        self.assertFalse(self.output().exists())

    def test_run_rejects_library_before_starting_runtime(self):
        self.project()
        result = self.command("run", overrides={
            "ASMR_WASMTIME": str(self.root / "must not execute")})
        self.assertNotEqual(result.returncode, 0, result)
        self.assertIn("library", result.stdout + result.stderr)
        self.validate(self.output())


if __name__ == "__main__":
    unittest.main(verbosity=2)
