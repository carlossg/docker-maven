import contextlib
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import base_image_platforms as selector


def index(*platforms, media_type=None):
    return {
        "schemaVersion": 2,
        "mediaType": media_type or "application/vnd.oci.image.index.v1+json",
        "manifests": [
            {
                "mediaType": "application/vnd.oci.image.manifest.v1+json",
                "digest": "sha256:" + "a" * 64,
                "platform": dict(
                    zip(("os", "architecture", "variant"), platform.split("/"))
                ),
            }
            for platform in platforms
        ],
    }


class BaseImagePlatformsTests(unittest.TestCase):
    def setUp(self):
        self.diagnostics = io.StringIO()
        self.stderr = contextlib.redirect_stderr(self.diagnostics)
        self.stderr.__enter__()
        self.addCleanup(self.stderr.__exit__, None, None, None)

    def registry(self, responses):
        def run(command, **kwargs):
            image = command[-1]
            response = responses[image]
            if isinstance(response, Exception):
                raise response
            return subprocess.CompletedProcess(command, 0, json.dumps(response))

        return patch.object(selector.subprocess, "run", side_effect=run)

    def test_dual_arch_indexes_and_attestations(self):
        responses = {
            "maven:3": index("linux/amd64", "linux/arm64/v8", "unknown/unknown"),
            "java:17": index(
                "linux/amd64",
                "linux/arm64",
                "unknown/unknown",
                media_type="application/vnd.docker.distribution.manifest.list.v2+json",
            ),
        }
        with self.registry(responses):
            self.assertEqual(
                selector.select_platforms(
                    "FROM maven:3 AS maven_upstream\nFROM java:17\n"
                ),
                "linux/amd64,linux/arm64",
            )

    def test_amd64_only_runtime_or_secondary_stage(self):
        for limited in ("maven:3", "java:17"):
            with (
                self.subTest(limited=limited),
                self.registry(
                    {
                        image: index("linux/amd64")
                        if image == limited
                        else index("linux/amd64", "linux/arm64")
                        for image in ("maven:3", "java:17")
                    }
                ),
            ):
                self.assertEqual(
                    selector.select_platforms(
                        "FROM maven:3 AS maven_upstream\nFROM java:17\n"
                    ),
                    "linux/amd64",
                )
                self.assertIn(
                    f"Omitting linux/arm64: {limited}", self.diagnostics.getvalue()
                )

    def test_requires_amd64(self):
        with self.registry({"java:17": index("linux/arm64")}):
            with self.assertRaisesRegex(ValueError, "required platform linux/amd64"):
                selector.select_platforms("FROM java:17\n")

    def test_registry_errors_never_become_platform_fallbacks(self):
        for error in (
            subprocess.CalledProcessError(1, ["docker"], stderr="unauthorized"),
            subprocess.TimeoutExpired(["docker"], 120),
            FileNotFoundError("docker"),
        ):
            with self.subTest(error=error), self.registry({"java:17": error}):
                with self.assertRaisesRegex(ValueError, "Registry inspection failed"):
                    selector.select_platforms("FROM java:17\n")

    def test_malformed_registry_responses_fail(self):
        responses = (
            {},
            {"schemaVersion": 1, "mediaType": next(iter(selector.INDEX_TYPES))},
            {"schemaVersion": 2, "mediaType": "unexpected"},
            {"schemaVersion": 2, "mediaType": []},
            {
                "schemaVersion": 2,
                "mediaType": next(iter(selector.INDEX_TYPES)),
                "manifests": [],
            },
            index("unknown/unknown"),
            {**index("linux/amd64"), "manifests": [{}]},
            index("linux"),
            {**index("linux/amd64"), "manifests": [None]},
            {
                "schemaVersion": 2,
                "mediaType": "application/vnd.oci.image.manifest.v1+json",
                "config": {},
            },
        )
        for response in responses:
            with self.subTest(response=response), self.registry({"java:17": response}):
                with self.assertRaises(ValueError):
                    selector.select_platforms("FROM java:17\n")
        for output in ("not json", "[]", "null"):
            with patch.object(
                selector.subprocess,
                "run",
                return_value=subprocess.CompletedProcess(["docker"], 0, output),
            ):
                with self.assertRaises(ValueError):
                    selector.select_platforms("FROM java:17\n")

    def test_single_manifests_use_registry_config_without_layers(self):
        for media_type in selector.MANIFEST_TYPES:
            manifest = {
                "schemaVersion": 2,
                "mediaType": media_type,
                "config": {
                    "mediaType": "application/vnd.oci.image.config.v1+json",
                    "digest": "sha256:" + "b" * 64,
                },
            }
            config = {"os": "linux", "architecture": "amd64"}
            with (
                self.subTest(media_type=media_type),
                patch.object(
                    selector.subprocess,
                    "run",
                    side_effect=[
                        subprocess.CompletedProcess(
                            ["docker"], 0, json.dumps(manifest)
                        ),
                        subprocess.CompletedProcess(["docker"], 0, json.dumps(config)),
                    ],
                ) as run,
            ):
                self.assertEqual(
                    selector.select_platforms("FROM java:17\n"), "linux/amd64"
                )
                self.assertEqual(
                    run.call_args.args[0],
                    [
                        "docker",
                        "buildx",
                        "imagetools",
                        "inspect",
                        "--format",
                        "{{json .Image}}",
                        "java:17",
                    ],
                )

    def test_nondefault_arm_variant_does_not_claim_arm64_v8_support(self):
        with self.registry({"java:17": index("linux/amd64", "linux/arm64/v9")}):
            self.assertEqual(selector.select_platforms("FROM java:17\n"), "linux/amd64")

    def test_literal_stages_aliases_continuations_and_instage_args(self):
        self.assertEqual(
            selector.external_bases(
                "# comment\nFROM\tmaven:3 AS maven_upstream\n"
                "ARG MAVEN_VERSION=3\nFROM java:17 AS builder\n"
                "COPY --from=maven_upstream /maven /maven\n"
                "FROM builder\nCOPY --from=0 /entrypoint /entrypoint\n"
                "FROM java:17\nCOPY \\\n"
                "    --from=builder /maven /maven\n"
            ),
            ["maven:3", "java:17"],
        )

    def test_unsupported_or_ambiguous_dockerfiles_fail(self):
        for text in (
            "",
            "RUN echo no-base",
            "FROM",
            "FROM java:17 trailing words",
            "ARG JAVA=java:17\nFROM ${JAVA}",
            "FROM --platform=$BUILDPLATFORM java:17",
            "FROM java:17 AS builder\nFROM java:11 AS builder",
            "FROM scratch",
            "FROM java:17\nCOPY --from=other:17 /a /a",
            "FROM java:17\nCOPY --from=$STAGE /a /a",
            "FROM java:17\nCOPY --from 0 /a /a",
            "FROM java:17\\",
            "FROM java:17 AS builder\nCOPY --from=builder --from=other:17 /a /a",
            "FROM java:17 AS builder\nCOPY --from=builder /a /a",
            "RUN echo invalid\nFROM java:17",
            "FROM java:17\nRUN --mount=from=other:17 echo mounted",
            "FROM java:17\nRUN <<EOF\nFROM fake\nEOF",
            "# escape=`\nFROM java:17",
        ):
            with self.subTest(text=text):
                with self.assertRaises(ValueError):
                    selector.external_bases(text)

    def test_all_current_linux_dockerfiles_are_supported(self):
        root = Path(__file__).resolve().parent.parent
        for dockerfile in root.glob("*/Dockerfile"):
            directory = dockerfile.parent.name
            if (
                directory == "tests"
                or "windows" in directory
                or "nanoserver" in directory
            ):
                continue
            with self.subTest(directory=directory):
                self.assertTrue(selector.external_bases(dockerfile.read_text()))
