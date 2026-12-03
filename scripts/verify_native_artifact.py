#!/usr/bin/env python3
"""Check an installed/extracted Linux helper without executing target code."""
import argparse
import hashlib
import json
import os
import pathlib
import re
import subprocess

# Explicit ELF machine/class expectations for ordinary Linux Rust targets.
MACHINES = {"x86_64": (62, 2), "i686": (3, 1), "aarch64": (183, 2),
            "arm": (40, 1), "armv7": (40, 1), "armv5te": (40, 1),
            "thumbv7neon": (40, 1), "riscv64gc": (243, 2)}


def inspect(path, target, loader=None, abi=5, mix_target="host"):
    path = pathlib.Path(path)
    data = path.read_bytes()
    arch = target.split("-", 1)[0]
    if "linux" not in target.split("-") or arch not in MACHINES:
        raise ValueError("unrecognized Linux Rust target; extend the verified target map")
    if len(data) < 64 or data[:4] != b"\x7fELF" or data[5] != 1:
        raise ValueError("expected a little-endian ELF executable")
    machine, elf_class = MACHINES[arch]
    if data[4] != elf_class or int.from_bytes(data[18:20], "little") != machine:
        raise ValueError("ELF architecture does not match explicit Rust target")
    if not os.access(path, os.X_OK):
        raise ValueError("helper is not executable")
    program = subprocess.check_output(["readelf", "-lW", str(path)], text=True)
    dynamic = subprocess.check_output(["readelf", "-dW", str(path)], text=True)
    match = re.search(r"Requesting program interpreter: ([^\]]+)\]", program)
    actual_loader = match[1] if match else "static"
    if loader is not None and loader != actual_loader:
        raise ValueError(f"loader mismatch: expected {loader}, got {actual_loader}")
    manifest_path = path.with_name("zwrap_port.manifest")
    # The manifest is produced by Mix and checked by grizzly.check_build. Read
    # it as data, without booting any release or opening a serial connection.
    expression = '''[path, target] = System.argv(); target = String.to_atom(target);
    %{target: rust, core_abi: abi, sha256: hash, environment: :prod, mix_target: ^target} =
      :erlang.binary_to_term(File.read!(path), [:safe]);
    IO.puts([rust, "\\n", to_string(abi), "\\n", hash])'''
    recorded = subprocess.check_output(["elixir", "-e", expression, str(manifest_path), mix_target],
                                       text=True).splitlines()
    digest = hashlib.sha256(data).hexdigest()
    if recorded != [target, str(abi), digest]:
        raise ValueError("helper does not match production target/ABI/hash manifest")
    return {"path": str(path.resolve()), "target": target, "abi": abi,
            "sha256": digest, "elf_machine": machine, "elf_class": elf_class,
            "loader": actual_loader, "needed": re.findall(r"Shared library: \[([^\]]+)\]", dynamic)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=pathlib.Path)
    parser.add_argument("--target", required=True)
    parser.add_argument("--loader", required=True,
                        help="exact target ELF interpreter (or 'static'); obtain from selected system/toolchain")
    parser.add_argument("--abi", type=int, default=5)
    parser.add_argument("--mix-target", default="host")
    args = parser.parse_args()
    try:
        print(json.dumps(inspect(args.helper, args.target, args.loader, args.abi, args.mix_target), indent=2))
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"Artifact verification failed: {exc}\n")
