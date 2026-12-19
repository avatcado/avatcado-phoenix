"""Install the exact reviewed SDK from Hex or an approved source revision."""
import argparse
import hashlib
import io
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SDK = ROOT / ".build/sdk"
VERSION = "0.1.0"
SDK_REVISION = "05bb7335cb7d79dae9031139a658ad691c07d97c"
SDK_NAME = f"avatcado-{VERSION}.tar"
SDK_SHA = "34b2a8df5f306c6755c4bf7e8a4bdbe0e72ce3d1ac5fb537dea68b7c3aab88a9"
ORIGIN = "https://github.com/avatcado/avatcado-elixir"
STATIC = {"README.md", "CHANGELOG.md", "LICENSE", "SECURITY.md", "mix.exs"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_version(version):
    require(isinstance(version, str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) and
            version == VERSION, "Expected the exact stable Elixir SDK version")


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True, timeout=30).strip()


def check_checkout(repo, revision):
    require(re.fullmatch(r"[0-9a-f]{40}", revision), "Expected a full SDK commit ID")
    require(revision == SDK_REVISION, "Unapproved SDK revision")
    require(git(repo, "remote", "get-url", "origin") in (ORIGIN, ORIGIN + ".git"), "Unexpected SDK origin")
    require(git(repo, "rev-parse", "HEAD") == revision, "Unexpected SDK revision")


def contents(data, source=False):
    files = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as archive:
        for entry in archive:
            if source and entry.isdir():
                continue
            require(entry.isfile() and entry.name not in files and entry.size < 2**20, "Unexpected archive member")
            files[entry.name] = archive.extractfile(entry).read()
    return files


def write_sources(files, root):
    require(STATIC <= files.keys(), "Missing project files")
    root.mkdir(parents=True, exist_ok=False)
    for name, value in files.items():
        require(name in STATIC or re.fullmatch(r"lib/(?:[a-z0-9_]+/)*[a-z0-9_]+\.ex", name),
                "Unexpected project file")
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(value)


def sdk_contents(package):
    require(isinstance(package, bytes) and hashlib.sha256(package).hexdigest() == SDK_SHA,
            "Missing or unapproved SDK package")
    outer = contents(package)
    metadata = outer["metadata.config"]
    require(b'{<<"name">>,<<"avatcado">>}.' in metadata.splitlines(), "Unexpected SDK name")
    versions = re.findall(rb'^\{<<"version">>,<<"([^"]+)">>\}\.$', metadata, flags=re.MULTILINE)
    require(len(versions) == 1, "Missing SDK version")
    check_version(versions[0].decode())
    return contents(outer["contents.tar.gz"])


def prepare(checkout):
    check_version(VERSION)
    revision = os.environ.get("AVATCADO_ELIXIR_REVISION", "")
    with tempfile.TemporaryDirectory(prefix="avatcado-phoenix-sdk-") as directory:
        folder = Path(directory)
        artifact = folder / SDK_NAME
        if revision:
            repo = checkout or ROOT / ".build/elixir"
            check_checkout(repo, revision)
            # Archive the exact commit so untracked files and local edits cannot enter the package.
            exported = subprocess.check_output(["git", "-C", str(repo), "archive", "--format=tar",
                                                revision, "--", "lib", *sorted(STATIC)], timeout=30)
            source = folder / "source"
            write_sources(contents(exported, source=True), source)
            subprocess.run(["mix", "hex.build", "--output", str(artifact)], cwd=source, check=True,
                           timeout=120, env={**os.environ, "HEX_OFFLINE": "1", "MIX_ENV": "prod"})
        else:
            require(checkout is None, "A local checkout requires a pinned SDK revision")
            subprocess.run(["mix", "hex.package", "fetch", "avatcado", VERSION, "--repo", "hexpm",
                            "--output", str(artifact)], cwd=folder, check=True, timeout=120)
        package = artifact.read_bytes()
        files = sdk_contents(package)
        SDK.mkdir(parents=True, exist_ok=False)
        write_sources(files, SDK / "avatcado")
        (SDK / SDK_NAME).write_bytes(package)
        print(f"Verified {SDK_NAME} SHA-256 {SDK_SHA}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, help="Local official repository at AVATCADO_ELIXIR_REVISION")
    prepare(parser.parse_args().checkout)
