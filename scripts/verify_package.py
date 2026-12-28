"""Exercise an actual Phoenix application with both source and installed Hex packages."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from prepare_sdk import ROOT, SDK, SDK_NAME, STATIC, contents, require, sdk_contents, write_sources

APP = "avatcado_phoenix"
VERSION = "0.1.0"
NAME = f"{APP}-{VERSION}.tar"
DEPS = {"avatcado": "~> 0.1.0", "ecto": "~> 3.13", "plug": "~> 1.20 and >= 1.20.6"}


def extract(path, destination):
    outer = contents(path.read_bytes())
    require(set(outer) == {"VERSION", "CHECKSUM", "metadata.config", "contents.tar.gz"}, "Invalid Hex package")
    metadata = outer["metadata.config"]
    compressed = outer["contents.tar.gz"]
    digest = hashlib.sha256(outer["VERSION"] + metadata + compressed).hexdigest().upper()
    require(outer["VERSION"] == b"3" and outer["CHECKSUM"] == digest.encode(), "Invalid Hex checksum")
    for field, value in (("app", APP), ("name", APP), ("version", VERSION)):
        require(f'{{<<"{field}">>,<<"{value}">>}}.'.encode() in metadata.splitlines(), "Invalid Hex metadata")
    deps = metadata.split(b'{<<"requirements">>,', 1)[1]
    require(deps.count(b'{<<"repository">>,<<"hexpm">>}') == len(DEPS), "Unexpected Hex repository")
    require(deps.count(b'{<<"optional">>,false}') == len(DEPS), "Missing SDK dependency")
    for field, expected in (("app", DEPS.keys()), ("name", DEPS.keys()), ("requirement", DEPS.values())):
        observed = re.findall(rf'\{{<<"{field}">>,<<"([^"]+)">>\}}', deps.decode())
        require(observed == list(expected), "Unexpected dependencies")
    files = contents(compressed)
    expected = STATIC | {str(item.relative_to(ROOT)) for item in (ROOT / "lib").rglob("*.ex")}
    require(set(files) == expected, "Unexpected package contents")
    for name in expected:
        require((ROOT / name).read_bytes() == files[name], "Package differs from source")
    write_sources(files, destination)


def documented_examples(root):
    readme = (root / "README.md").read_text()
    checkout = root / "examples/checkout"
    for name in ("config/runtime.exs", "lib/registration.ex"):
        require((checkout / name).read_text().strip() in readme, "Example in README has drifted")
    snippets = re.findall(r"\x60{3}elixir\n(.*?)\n\x60{3}", readme, flags=re.DOTALL)
    require(len(snippets) == 5, "Missing documented examples")
    endpoint = (checkout / "lib/endpoint.ex").read_text()
    require(all(snippets[index] in endpoint for index in (1, 2, 4)), "Endpoint example has drifted")


def validate_results(report):
    fixture = json.loads((ROOT / "tests/fixtures/contract-v1.json").read_text())
    cases = {item["id"] for item in fixture["cases"]}
    callbacks = {event["headers"]["x-avatcado-delivery-id"] for item in fixture["cases"]
                 for event in item.get("callbacks", [])}
    require(len(cases) == 53 and len(callbacks) == 5, "Invalid contract")
    summary = re.search(r"(?:Result: (\d+) passed|(\d+) tests, 0 failures)\s*\Z", report)
    require(summary and int(summary[1] or summary[2]) >= 87, "Incomplete suite")
    require(not re.search(r"\b(?:skipped|excluded|pending|invalidated)\b", report, re.I), "Skipped test")
    for name in (
        "mismatched identifiers and countries never decide registration",
        "officially normalized identifiers still match local changes",
        "inconsistent cache metadata leaves the changeset untouched",
        "a format error for another number leaves the input unchanged",
        "local and remote options never expose sensitive settings",
        "a router alias cannot bypass the webhook plug",
        "rejected requests cannot keep a previous verified event",
        "webhook setup rejects paths that a router can collapse",
        "all four event shapes arrive before JSON parsing and duplicates have no second effect",
        "overlapping requests use their own test client",
    ):
        require(len(re.findall(rf"\* test {re.escape(name)} \([0-9.]+ms\)", report)) == 1, f"Missing test {name}")
    for group, expected in (("contract", cases), ("callback", callbacks)):
        observed = re.findall(rf"\* test {group} (\S+) \([0-9.]+ms\)", report)
        require(len(observed) == len(expected) and set(observed) == expected, f"Incomplete {group} suite")
    print(summary[0].strip())



def mix(root, *args, fail_closed=False, check_runtime=False):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("AVATCADO_", "MIX_BUILD", "MIX_DEPS", "HEX_IGNORE_"))}
    env.update(MIX_ENV="test", HEX_OFFLINE="1", MIX_BUILD_PATH=str(root / "_build" / "test"))
    if check_runtime:
        env.update(AVATCADO_API_KEY="avat_test_sdk_fixture", AVATCADO_WEBHOOK_SECRET="synthetic-webhook-key-v1")
    result = subprocess.run(["mix", *args], cwd=root, env=env, text=True, capture_output=True, timeout=300)
    if fail_closed:
        require(result.returncode == 1 and "Phoenix gateway checks failed" in result.stderr, "Unsafe gateway")
    elif result.returncode:
        print(result.stdout, result.stderr)
        raise RuntimeError(f"Failed to run mix {args[0]}")
    return result.stdout


def exercise(root):
    app = root / "examples/checkout"
    mix(app, "deps.get", "--check-locked")
    mix(app, "hex.audit", "--check-unused-ignores")
    mix(app, "compile", "--warnings-as-errors")
    validate_results(mix(app, "test", "--trace", "--no-color", "--warnings-as-errors"))
    demo = mix(app, "run", "--no-compile", "demo.exs")
    expected = ("valid -> 200 verified\ninvalid -> 422 unregistered\nmalformed -> 422 correct_format\n"
                "unavailable -> 503 retry_later\nstale -> 200 review\ncallback -> recorded\ncallback -> duplicate")
    require(demo.strip() == expected, "Unexpected checkout example output")
    check = mix(app, "run", "--no-compile", "--no-start", "check_runtime.exs", check_runtime=True)
    require(check.strip() == "Runtime configuration verified", "Runtime configuration did not execute")
    mix(app, "run", "--no-compile", "-r", "../../scripts/gateway.exs", "-e",
        "Avatcado.Phoenix.Gateway.run!()", fail_closed=True)


def check_plug_locks(manifest, locks):
    pins = re.findall(r'^[ ]*\{:plug, "== (\d+\.\d+\.\d+)", override: true\},$', manifest, re.M)
    require(len(pins) == 1, "Expected one exact Plug version in examples/checkout/mix.exs")
    for line in ("1.7", "1.8"):
        locked = re.findall(r'^  "plug": \{:hex, :plug, "([^"]+)",', locks.get(line, ""), re.M)
        require(locked == pins, f"Plug differs in mix-{line}.lock. Run PHOENIX_LINE={line} mix deps.update plug")


def verify(out):
    app = ROOT / "examples/checkout"
    check_plug_locks((app / "mix.exs").read_text(),
                     {line: (app / f"mix-{line}.lock").read_text() for line in ("1.7", "1.8")})
    sdk_files = sdk_contents((SDK / SDK_NAME).read_bytes())
    for name, value in sdk_files.items():
        require((SDK / "avatcado" / name).read_bytes() == value, "SDK differs from the verified artifact")
    documented_examples(ROOT)
    mix(ROOT, "format", "--check-formatted")
    exercise(ROOT)
    with tempfile.TemporaryDirectory(prefix="avatcado-phoenix-") as directory:
        folder = Path(directory).resolve()
        require(not folder.is_relative_to(ROOT), "Consumer must be outside the source checkout")
        package = folder / NAME
        mix(ROOT, "hex.build", "--output", str(package))
        again = folder / "second.tar"
        mix(ROOT, "hex.build", "--output", str(again))
        require(package.read_bytes() == again.read_bytes(), "Package is not reproducible")
        root = folder / "consumer"
        extract(package, root)
        write_sources(sdk_files, root / ".build/sdk/avatcado")
        shutil.copytree(ROOT / "examples", root / "examples",
                        ignore=shutil.ignore_patterns("_build", "deps", ".build", "erl_crash.dump"))
        shutil.copytree(ROOT / "tests", root / "tests")
        (root / "scripts").mkdir()
        shutil.copyfile(ROOT / "scripts/gateway.exs", root / "scripts/gateway.exs")
        exercise(root)
        mix(root / "examples/checkout", "run", "--no-compile", "-e",
            f'~c"{VERSION}" = Application.spec(:avatcado_phoenix, :vsn)')
        digest = hashlib.sha256(package.read_bytes()).hexdigest()
        if out:
            out.mkdir(parents=True, exist_ok=False)
            shutil.copyfile(package, out / NAME)
        print(f"Verified {NAME} SHA-256 {digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="Export the verified package to a new directory")
    verify(parser.parse_args().out)
