"""Build the two browser demos. Optionally serve the static files on loopback."""
import argparse
import functools
import http.server
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "target" / "web"
TARGET = "wasm32-unknown-unknown"


def build():
    env = os.environ.copy()
    # Windows sccache can exceed CreateProcess's command line limit for web-sys.
    if sys.platform == "win32" and Path(env.get("RUSTC_WRAPPER", "sccache")).stem == "sccache":
        env["RUSTC_WRAPPER"] = ""
    if sys.platform == "win32":
        env["PATH"] = str(Path.home() / ".cargo" / "bin") + os.pathsep + env["PATH"]
    cargo = shutil.which("cargo", path=env["PATH"])
    if not cargo:
        sys.exit("Install Rust with rustup and add the wasm32-unknown-unknown target.")
    lock = (ROOT / "Cargo.lock").read_text(encoding="utf-8")
    version = re.search(r'name = "wasm-bindgen"\nversion = "([^"]+)"', lock)[1]
    search = str(ROOT / "target" / "web-tools") + os.pathsep + env["PATH"]
    bindgen = shutil.which("wasm-bindgen", path=search)
    if not bindgen or subprocess.check_output([bindgen, "--version"], text=True).split()[-1] != version:
        sys.exit(f"Install the matching CLI with cargo install wasm-bindgen-cli --version {version} --locked")
    subprocess.run([cargo, "build", "--locked", "--release", "--target", TARGET,
                    "--target-dir", ROOT / "target", "-p", "showcase",
                    "--bin", "showcase", "--bin", "templates"], cwd=ROOT, env=env, check=True)
    for name in ("templates", "showcase"):
        wasm = ROOT / "target" / TARGET / "release" / (name + ".wasm")
        subprocess.run([bindgen, "--target", "web", "--out-dir", OUT / name, wasm], check=True)
    shutil.copyfile(ROOT / "examples" / "showcase" / "web" / "index.html", OUT / "index.html")
    for folder in ("crates/rust-glass/fonts", "examples/showcase/web/fonts"):
        for license_file in (ROOT / folder).glob("*-OFL.txt"):
            shutil.copy(license_file, OUT)
    print(f"Built {OUT}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serve", action="store_true", help="serve after building")
    parser.add_argument("--port", type=int, default=8080)
    args = parser.parse_args()
    build()
    if args.serve:
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(OUT))
        with http.server.ThreadingHTTPServer(("127.0.0.1", args.port), handler) as server:
            print(f"Gallery    http://127.0.0.1:{args.port}/")
            print(f"Compact    http://127.0.0.1:{args.port}/#compact")
            print(f"Showcase   http://127.0.0.1:{args.port}/?app=showcase")
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
