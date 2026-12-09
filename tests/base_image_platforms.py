#!/usr/bin/env python3
"""Select the common requested platforms of every external Dockerfile FROM.

Repository Dockerfiles use literal, unflagged FROM instructions, optionally with
named stages. Interpolated/flagged FROM, external COPY, mounts and heredocs are
rejected rather than guessing their platform requirements. In-stage ARGs do not
affect FROM resolution. Registry inspection fetches manifests/configs, not layers.

Run: python3 tests/base_image_platforms.py <directory>/Dockerfile
Stdout is a GitHub Actions output; diagnostics go to stderr.
"""

import json
from pathlib import Path
import re
import subprocess
import sys


INDEX_TYPES = {
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
}
MANIFEST_TYPES = {
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json",
}
CONFIG_TYPES = {
    "application/vnd.oci.image.config.v1+json",
    "application/vnd.docker.container.image.v1+json",
}
REQUESTED = ("linux/amd64", "linux/arm64")


def external_bases(text):
    bases = []
    stages = {}
    stage_count = 0
    pending = ""
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            if re.match(r"#\s*escape\s*=", line, re.I):
                raise ValueError("Dockerfile escape directives are unsupported")
            continue
        pending += line
        if pending.endswith("\\"):
            pending = pending[:-1] + " "
            continue
        parts = pending.split(maxsplit=1)
        instruction = parts[0].upper()
        arguments = parts[1] if len(parts) == 2 else ""
        pending = ""
        if stage_count == 0 and instruction not in {"ARG", "FROM"}:
            raise ValueError(f"Instruction before first FROM: {instruction}")
        if instruction in {"RUN", "COPY", "ADD"} and (
            "<<" in arguments or "--mount" in arguments
        ):
            raise ValueError("Dockerfile mounts and heredocs are unsupported")
        if instruction == "FROM":
            match = re.fullmatch(
                r"([a-zA-Z0-9][a-zA-Z0-9._:/@+-]*)(?:\s+AS\s+([a-zA-Z][\w.-]*))?",
                arguments.strip(),
                re.I,
            )
            if not match:
                raise ValueError(f"Unsupported or malformed FROM: {arguments}")
            image, alias = match.groups()
            if image.lower() == "scratch":
                raise ValueError("FROM scratch is unsupported")
            if image.lower() not in stages and image not in bases:
                bases.append(image)
            if alias:
                if alias.lower() in stages:
                    raise ValueError(f"Duplicate Dockerfile stage: {alias}")
                stages[alias.lower()] = stage_count
            stage_count += 1
        elif instruction == "COPY" and "--from" in arguments:
            matches = re.findall(r"(?:^|\s)--from=(\S+)", arguments)
            if len(matches) != 1 or arguments.count("--from") != 1:
                raise ValueError(f"Unsupported COPY source: {arguments}")
            source = matches[0]
            if not (
                source.lower() in stages and stages[source.lower()] < stage_count - 1
            ) and not (source.isdigit() and int(source) < stage_count - 1):
                raise ValueError(
                    f"Unsupported external or unresolved COPY source: {source}"
                )
    if pending or not bases:
        raise ValueError("Incomplete Dockerfile or no external FROM found")
    return bases


def inspect_json(image, *options):
    try:
        result = subprocess.run(
            ["docker", "buildx", "imagetools", "inspect", *options, image],
            check=True,
            capture_output=True,
            text=True,
            timeout=120,
        )
    except subprocess.CalledProcessError as error:
        raise ValueError(
            f"Registry inspection failed for {image}: {(error.stderr or '').strip()}"
        ) from error
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ValueError(f"Registry inspection failed for {image}: {error}") from error
    try:
        value = json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ValueError(f"Invalid registry JSON for {image}") from error
    if not isinstance(value, dict):
        raise ValueError(f"Expected a registry JSON object for {image}")
    return value


def platform_name(platform):
    if not isinstance(platform, dict) or not all(
        isinstance(platform.get(key), str) and platform[key]
        for key in ("os", "architecture")
    ):
        raise ValueError(f"Missing or malformed platform: {platform!r}")
    os_name, arch = platform["os"], platform["architecture"]
    variant = platform.get("variant", "")
    if not isinstance(variant, str):
        raise ValueError(f"Malformed platform variant: {variant!r}")
    if (os_name, arch) == ("unknown", "unknown"):
        return None
    # Docker's linux/arm64 request defaults to the v8 variant.
    suffix = (
        f"/{variant}" if variant and not (arch == "arm64" and variant == "v8") else ""
    )
    return f"{os_name}/{arch}{suffix}"


def image_platforms(image):
    manifest = inspect_json(image, "--raw")
    media_type = manifest.get("mediaType")
    if manifest.get("schemaVersion") != 2 or not isinstance(media_type, str):
        raise ValueError(f"Unsupported manifest schema for {image}")
    if media_type in INDEX_TYPES:
        entries = manifest.get("manifests")
        if not isinstance(entries, list) or not entries:
            raise ValueError(f"Empty or malformed manifest index for {image}")
        platforms = set()
        for entry in entries:
            if not valid_descriptor(entry, MANIFEST_TYPES):
                raise ValueError(f"Unsupported manifest descriptor for {image}")
            platform = platform_name(entry.get("platform"))
            if platform:
                platforms.add(platform)
    elif media_type in MANIFEST_TYPES:
        if not valid_descriptor(manifest.get("config"), CONFIG_TYPES):
            raise ValueError(
                f"Missing or malformed image config descriptor for {image}"
            )
        platform = platform_name(inspect_json(image, "--format", "{{json .Image}}"))
        platforms = {platform} if platform else set()
    else:
        raise ValueError(f"Unsupported manifest media type for {image}: {media_type!r}")
    if not platforms:
        raise ValueError(f"No runnable platforms found for {image}")
    return platforms


def valid_descriptor(descriptor, media_types):
    return (
        isinstance(descriptor, dict)
        and isinstance(descriptor.get("mediaType"), str)
        and descriptor["mediaType"] in media_types
        and isinstance(descriptor.get("digest"), str)
        and re.fullmatch(r"[a-z0-9]+:[0-9a-f]+", descriptor["digest"]) is not None
    )


def select_platforms(text):
    selected = set(REQUESTED)
    for image in external_bases(text):
        platforms = image_platforms(image)
        print(f"{image}: {', '.join(sorted(platforms))}", file=sys.stderr)
        if "linux/amd64" not in platforms:
            raise ValueError(f"{image} does not support required platform linux/amd64")
        if "linux/arm64" not in platforms:
            print(
                f"Omitting linux/arm64: {image} has no matching platform",
                file=sys.stderr,
            )
        selected.intersection_update(platforms)
    result = ",".join(platform for platform in REQUESTED if platform in selected)
    print(f"Selected platforms: {result}", file=sys.stderr)
    return result


def main():
    if len(sys.argv) != 2:
        raise ValueError("Usage: base_image_platforms.py <directory>/Dockerfile")
    platforms = select_platforms(Path(sys.argv[1]).read_text())
    print(f"platforms={platforms}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        print(f"Platform selection failed: {error}", file=sys.stderr)
        sys.exit(1)
