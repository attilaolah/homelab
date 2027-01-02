"""Exercise Task with a simulated inventory and fake Clan commands.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import json
import os
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

ROOT = Path(__file__).resolve().parents[1]
MACHINES = {"acer": "192.0.2.1", "rosa": "192.0.2.2", "unio": "192.0.2.3"}


@pytest.fixture
def task_env(tmp_path: Path) -> dict[str, str]:
    """Prepare a real helper with fake Clan and a small inventory.

    Returns:
        Environment for the task CLI.

    """
    inventory = tmp_path / "machines.json"
    inventory.write_text(json.dumps(MACHINES), encoding="utf-8")
    helper = tmp_path / "update-machines"
    template = (ROOT / "overlays/update_machines/update.sh").read_text(encoding="utf-8")
    template = template.replace("@machinesJson@", str(inventory))
    template = template.replace("@orderedMachinesEscaped@", "acer rosa unio")
    helper.write_text(template, encoding="utf-8")
    helper.chmod(0o755)
    clan = tmp_path / "clan"
    shutil.copy(ROOT / "tests/fixtures/task_clan.sh", clan)
    clan.chmod(0o755)
    ssh = tmp_path / "ssh"
    shutil.copy(ROOT / "tests/fixtures/update_ssh.sh", ssh)
    ssh.chmod(0o755)
    log = tmp_path / "clan.log"
    log.touch()
    return {
        **os.environ,
        "UPDATE_MACHINES": str(helper),
        "PATH": f"{tmp_path}{os.pathsep}{os.environ['PATH']}",
        "FAKE_CLAN_LOG": str(log),
    }


def _run(env: dict[str, str], *args: str) -> tuple[int, str]:
    task = shutil.which("task", path=env["PATH"])
    assert task is not None
    child = PopenSpawn(
        [task, *args],
        cwd=str(ROOT),
        env=env,
        encoding="utf-8",
        timeout=60,
    )
    try:
        child.sendeof()
        child.expect(pexpect.EOF)
        output = child.before
        assert isinstance(output, str)
        return child.proc.wait(timeout=60), output
    finally:
        if child.proc.poll() is None:
            child.proc.kill()
            child.proc.wait(timeout=60)


def _commands(env: dict[str, str]) -> list[str]:
    return Path(env["FAKE_CLAN_LOG"]).read_text(encoding="utf-8").splitlines()


@pytest.mark.parametrize(
    ("args", "machines"),
    [
        (("update", "--", "rosa", "unio"), ("rosa", "unio")),
        (("--silent", "update", "--", "rosa"), ("rosa",)),
        (("update", "--", "unio", "acer"), ("unio", "acer")),
        (("update",), ("acer", "rosa", "unio")),
    ],
)
def test_update_selection(
    task_env: dict[str, str],
    args: tuple[str, ...],
    machines: tuple[str, ...],
) -> None:
    """Build all selected machines before updating them in the requested order."""
    status, output = _run(task_env, *args)
    assert status == 0, output
    assert _commands(task_env) == [
        *(f"machines build --no-link {machine}" for machine in machines),
        *(f"machines update {machine} --build-host localhost" for machine in machines),
    ]


def test_unknown_host_fails_before_builds(
    task_env: dict[str, str],
) -> None:
    """Reject an unknown host without running any Clan commands."""
    status, output = _run(task_env, "update", "--", "acer", "unknown")
    assert status != 0
    assert "Unknown machine: unknown" in output
    assert _commands(task_env) == []


def test_invalid_shell_syntax_is_not_executed(
    task_env: dict[str, str],
    tmp_path: Path,
) -> None:
    """Do not interpolate a host argument as shell code."""
    marker = tmp_path / "marker"
    status, output = _run(task_env, "update", "--", f"$(touch {marker})")
    assert status != 0, output
    assert not marker.exists()
    assert _commands(task_env) == []


def test_host_arguments_are_passed_verbatim(
    task_env: dict[str, str],
    tmp_path: Path,
) -> None:
    """Keep each native Task argument intact, including shell syntax."""
    recorder = tmp_path / "helper with spaces"
    recorder.write_text(
        '#!/usr/bin/env bash\nprintf "%s\\0" "$@" > "$ARGV_LOG"\n',
        encoding="utf-8",
    )
    recorder.chmod(0o755)
    log = tmp_path / "arguments"
    env = {**task_env, "UPDATE_MACHINES": str(recorder), "ARGV_LOG": str(log)}
    hosts = (
        "rosa",
        "with spaces",
        "",
        "a'b",
        'a"b',
        "line\nbreak",
        "$(false)",
        "--reboot",
    )
    status, output = _run(env, "update", "--", *hosts)
    assert status == 0, output
    assert log.read_bytes().split(b"\0") == [
        arg.encode() for arg in ("update", "--", *hosts, "")
    ]


def test_host_template_cannot_execute_shell(
    task_env: dict[str, str],
    tmp_path: Path,
) -> None:
    """A host containing template syntax must not execute a template function."""
    marker = tmp_path / "host-template-marker"
    status, output = _run(task_env, "update", "--", f'{{{{sh "touch {marker}"}}}}')
    assert status != 0, output
    assert not marker.exists()
    assert _commands(task_env) == []


def test_template_like_host_is_rejected(task_env: dict[str, str]) -> None:
    """A template-like host must not cause any fleet operation."""
    status, output = _run(task_env, "update", "--", "{{.FOO}}")
    assert status != 0, output
    assert _commands(task_env) == []


def test_reboot_shortcut_validates_selection(task_env: dict[str, str]) -> None:
    """The reboot shortcut also passes all names to the helper before building."""
    status, output = _run(task_env, "update:reboot", "--", "rosa", "unknown")
    assert status != 0
    assert "Unknown machine: unknown" in output
    assert _commands(task_env) == []


def test_reboot_shortcut_updates_only_selected_host(task_env: dict[str, str]) -> None:
    """The reboot shortcut builds and updates the requested host only."""
    status, output = _run(task_env, "update:reboot", "--", "rosa")
    assert status == 0, output
    assert "rosa is back up and healthy" in output
    assert _commands(task_env) == [
        "machines build --no-link rosa",
        "machines update rosa --build-host localhost",
    ]


@pytest.mark.parametrize("task_name", ["update", "update:reboot"])
def test_assignment_only_invocations_are_forwarded(
    task_env: dict[str, str],
    task_name: str,
) -> None:
    """Task variable assignments without hosts retain their original meaning."""
    status, output = _run(task_env, task_name, "FOO=bar", "BAR=baz")
    assert status == 0, output
    assert _commands(task_env) == [
        *(f"machines build --no-link {machine}" for machine in MACHINES),
        *(f"machines update {machine} --build-host localhost" for machine in MACHINES),
    ]


def test_assignment_value_is_not_executed(
    task_env: dict[str, str],
    tmp_path: Path,
) -> None:
    """Shell syntax in an unrelated Task variable stays literal."""
    marker = tmp_path / "marker"
    status, output = _run(task_env, "update", f"FOO=$(touch {marker})")
    assert status == 0, output
    assert not marker.exists()


@pytest.mark.parametrize("task_name", ["update", "update:reboot"])
@pytest.mark.parametrize("variable", ["CLI_ARGS", "CLI_ARGS_LIST", "ARGS"])
def test_assignment_cannot_override_host_arguments(
    task_env: dict[str, str],
    tmp_path: Path,
    task_name: str,
    variable: str,
) -> None:
    """Assignments must not inject shell code into Task's host arguments."""
    marker = tmp_path / "marker"
    status, output = _run(task_env, task_name, f"{variable}=$(touch {marker})")
    assert not marker.exists()
    if variable == "CLI_ARGS_LIST":
        assert status != 0, output
        assert _commands(task_env) == []
    else:
        assert status == 0, output


def test_cli_args_assignment_defaults_to_fleet(
    task_env: dict[str, str],
) -> None:
    """A CLI_ARGS assignment is not a host selection."""
    status, output = _run(task_env, "update", "CLI_ARGS=unknown")
    assert status == 0, output
    assert _commands(task_env) == [
        *(f"machines build --no-link {machine}" for machine in MACHINES),
        *(f"machines update {machine} --build-host localhost" for machine in MACHINES),
    ]


@pytest.mark.parametrize("args", [(), ("--list",), ("ping", "--", "unknown")])
def test_other_task_usage(task_env: dict[str, str], args: tuple[str, ...]) -> None:
    """Default, list and non-update task invocations retain Task behavior."""
    status, output = _run(task_env, *args)
    if args and args[0] == "ping":
        assert status != 0
        assert "Unknown machine: unknown" in output
    else:
        assert status == 0, output
        assert "update" in output
    assert _commands(task_env) == []
