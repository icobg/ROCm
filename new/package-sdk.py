#!/usr/bin/env python3
"""Create Slackware packages from the pinned TheRock native package manifest."""

import argparse
import csv
import filecmp
from graphlib import TopologicalSorter
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap


PROJECT = Path(__file__).resolve().parent
PACKAGE_NAMES = {
    "amdrocm-ccl-devel": "amdrocm-ccl-dev",
    "amdrocm-threads": "amdrocm-thread",
}


def package_name(upstream_name, packages):
    base = upstream_name.removesuffix("-devel")
    if upstream_name in PACKAGE_NAMES:
        return PACKAGE_NAMES[upstream_name]
    return PACKAGE_NAMES.get(base, base) if base in packages else upstream_name


def artifact_roots(artifacts, artifact, subdir, target):
    for component in subdir["Components"]:
        for variant in ("generic", target):
            artifact_dir = artifacts / f"{artifact}_{component}_{variant}"
            manifest = artifact_dir / "artifact_manifest.txt"
            if not manifest.is_file():
                continue
            for entry in manifest.read_text(encoding="utf-8").splitlines():
                relative = Path(entry)
                if subdir["Name"].lower() in (part.lower() for part in relative.parts):
                    root = artifact_dir / relative
                    if root.is_dir():
                        yield root


def package_plans(source, artifacts, target):
    with (PROJECT / "config/rocm-packages.tsv").open(encoding="utf-8") as catalog:
        descriptions = {
            entry["package"]: entry["components"]
            for entry in csv.DictReader(catalog, delimiter="\t")
        }
    manifest = source / "build_tools/packaging/linux/package.json"
    native = {
        entry["Package"]: entry
        for entry in json.loads(manifest.read_text(encoding="utf-8"))
        if entry.get("Artifactory") and not entry["Package"].endswith("-test")
    }
    required = set(descriptions)
    roots_by_package = {name: set() for name in descriptions}
    requirements = {}
    selected_projects = set()
    for upstream_name, entry in native.items():
        name = package_name(upstream_name, native)
        descriptions.setdefault(name, entry["Description_Short"])
        dependencies = {
            package_name(requirement.split()[0], native)
            for requirement in entry.get("RPMRequires", [])
            if requirement.startswith("amdrocm-")
        }
        requirements.setdefault(name, set()).update(dependencies - {name})
        for artifact in entry["Artifactory"]:
            for subdir in artifact["Artifact_Subdir"]:
                owner = "amdrocm-blas" if subdir["Name"] == "hipSPARSELt" else name
                roots = set(artifact_roots(artifacts, artifact["Artifact"], subdir, target))
                roots_by_package.setdefault(owner, set()).update(roots)
                if roots:
                    selected_projects.add(subdir["Name"])
    missing = sorted(name for name in required if not roots_by_package[name])
    if missing:
        raise ValueError(f"No artifacts for required packages: {', '.join(missing)}")
    if "hipSPARSELt" not in selected_projects:
        descriptions["amdrocm-blas"] = descriptions["amdrocm-blas"].removesuffix(", hipSPARSELt")
    descriptions["amdrocm-profiler"] = ", ".join(
        name for name in ("rocprofiler-systems", "rocprofiler-compute")
        if name in selected_projects
    )
    return descriptions, roots_by_package, requirements


def package_payload(name, roots, ownership, requirements):
    files = {}
    for root in sorted(roots):
        for directory, subdirs, filenames in os.walk(root):
            directory = Path(directory)
            # Walk real directories and archive directory symlinks as files.
            links = [subdir for subdir in subdirs if (directory / subdir).is_symlink()]
            subdirs[:] = sorted(set(subdirs) - set(links))
            for filename in sorted(filenames + links):
                source = directory / filename
                relative = source.relative_to(root)
                if relative not in ownership:
                    ownership[relative] = (name, source)
                    files[relative] = source
                    continue
                previous_name, previous = ownership[relative]
                if source.is_symlink() and previous.is_symlink():
                    identical = source.readlink() == previous.readlink()
                else:
                    identical = (
                        not source.is_symlink()
                        and not previous.is_symlink()
                        and filecmp.cmp(source, previous, shallow=False)
                    )
                if not identical:
                    raise ValueError(
                        f"Conflicting payload {relative}: {previous_name} ({previous}) "
                        f"and {name} ({source})"
                    )
                if previous_name != name:
                    requirements[name].add(previous_name)
    return files


def write_slack_desc(path, name, components, version):
    prefix = f"{name}:"
    body = textwrap.wrap(components, width=78 - len(prefix) - 1)
    lines = [f"{name} (ROCm {version})", "", *body, "", "https://github.com/ROCm/TheRock"]
    if len(lines) > 11:
        raise ValueError(f"Description for {name} exceeds 11 lines")
    lines.extend([""] * (11 - len(lines)))
    path.write_text(
        "".join(f"{prefix} {line}\n" if line else f"{prefix}\n" for line in lines),
        encoding="utf-8",
    )


def create_package(args, name, components, dependencies, files, temporary_output):
    release = f"1_{args.target.replace('-', '_')}condor"
    archive = temporary_output / f"{name}-{args.version}-x86_64-{release}.txz"
    with tempfile.TemporaryDirectory(prefix=".slackware-", dir=args.artifacts.parent) as temp:
        root = Path(temp)
        for relative, source in files.items():
            destination = root / args.prefix / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            if source.is_symlink():
                destination.symlink_to(source.readlink())
            else:
                os.link(source, destination)
        if name == "amdrocm-base":
            activation = root / args.prefix / "activate.sh"
            with activation.open("xb") as script:
                script.write((PROJECT / "activate.sh").read_bytes())
            activation.chmod(0o644)
        metadata = root / "install"
        metadata.mkdir()
        write_slack_desc(metadata / "slack-desc", name, components, args.version)
        if dependencies:
            (metadata / "slack-required").write_text(
                "".join(f"{dependency}\n" for dependency in sorted(dependencies)),
                encoding="utf-8",
            )
        subprocess.run(
            ["tar", "-C", root, "--owner=0", "--group=0", "--numeric-owner",
             "-cJf", archive, Path(args.prefix).parts[0], "install"],
            check=True,
        )
    return archive


def installation_order(requirements):
    """Keep mutually dependent packages together and order their groups."""
    reachable = {}
    for package in requirements:
        seen = {package}
        pending = [package]
        while pending:
            unseen = requirements[pending.pop()] - seen
            seen.update(unseen)
            pending.extend(unseen)
        reachable[package] = seen

    groups = {}
    group_for = {}
    for package in requirements:
        if package in group_for:
            continue
        members = [
            member for member in requirements
            if member in reachable[package] and package in reachable[member]
        ]
        groups[package] = members
        group_for.update(dict.fromkeys(members, package))

    priority = {package: index for index, package in enumerate(requirements)}
    group_requirements = {
        group: sorted(
            {
                group_for[dependency]
                for member in members for dependency in requirements[member]
                if group_for[dependency] != group
            },
            key=priority.__getitem__,
        )
        for group, members in groups.items()
    }
    return [
        package
        for group in TopologicalSorter(group_requirements).static_order()
        for package in groups[group]
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("prefix", type=Path)
    parser.add_argument("version")
    parser.add_argument("target")
    args = parser.parse_args()
    if not args.prefix.parts or args.prefix.is_absolute() or ".." in args.prefix.parts:
        parser.error("prefix must be a non-empty path relative to the package root")

    descriptions, roots_by_package, requirements = package_plans(
        args.source, args.artifacts, args.target
    )
    ownership = {}
    payloads = {}
    for name, roots in roots_by_package.items():
        if roots:
            files = package_payload(name, roots, ownership, requirements.setdefault(name, set()))
            if not files:
                raise ValueError(f"No unique payload files for {name}")
            payloads[name] = files
    for relative in ownership:
        if any(parent in ownership for parent in relative.parents):
            raise ValueError(f"Payload uses both a directory and a file at a parent of {relative}")
    dependencies = {
        name: required & payloads.keys()
        for name, required in requirements.items()
        if name in payloads
    }
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".therock-packages-", dir=args.output) as temp:
        archives = [
            create_package(
                args, name, descriptions[name], dependencies[name], payloads[name], Path(temp),
            )
            for name in installation_order(dependencies)
        ]
        order_file = Path(temp) / f"install-order-{args.version}-{args.target}.txt"
        order_file.write_text(
            "".join(f"{archive.name}\n" for archive in archives), encoding="utf-8"
        )
        for archive in archives:
            destination = args.output / archive.name
            archive.replace(destination)
            print(destination)
        order_file.replace(args.output / order_file.name)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
