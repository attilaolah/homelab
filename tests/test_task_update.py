"""Exercise the installed task CLI wrapper with a simulated inventory.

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
    wrapper = tmp_path / "task"
    installed_wrapper = os.environ.get("TASK_WRAPPER_UNDER_TEST")
    if installed_wrapper:
        wrapper.symlink_to(installed_wrapper)
    else:
        task = shutil.which("task")
        assert task is not None
        template = (ROOT / "scripts/task.sh").read_text(encoding="utf-8")
        wrapper.write_text(template.replace("@task@", task), encoding="utf-8")
        wrapper.chmod(0o755)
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
        (("update", "rosa"), ("rosa",)),
        (("update", "acer", "unio"), ("acer", "unio")),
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


@pytest.mark.parametrize(
    "args",
    [("update", "acer", "unknown"), ("update", "--", "acer", "unknown")],
)
def test_unknown_host_fails_before_builds(
    task_env: dict[str, str],
    args: tuple[str, ...],
) -> None:
    """Reject an unknown host without running any Clan commands."""
    status, output = _run(task_env, *args)
    assert status != 0
    assert "Unknown machine: unknown" in output
    assert _commands(task_env) == []


def test_invalid_shell_syntax_is_not_executed(
    task_env: dict[str, str],
    tmp_path: Path,
) -> None:
    """Do not interpolate a positional host as shell code."""
    marker = tmp_path / "marker"
    status, output = _run(task_env, "update", f"$(touch {marker})")
    assert status != 0
    assert "Invalid machine name" in output
    assert not marker.exists()
    assert _commands(task_env) == []


def test_reboot_shortcut_validates_selection(task_env: dict[str, str]) -> None:
    """The reboot shortcut also passes all names to the helper before building."""
    status, output = _run(task_env, "update:reboot", "rosa", "unknown")
    assert status != 0
    assert "Unknown machine: unknown" in output
    assert _commands(task_env) == []


def test_reboot_shortcut_updates_only_selected_host(task_env: dict[str, str]) -> None:
    """The reboot shortcut builds and updates the requested host only."""
    status, output = _run(task_env, "update:reboot", "rosa")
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


@pytest.mark.parametrize("args", [("rosa", "FOO=bar"), ("FOO=bar", "rosa")])
def test_assignments_cannot_be_mixed_with_hosts(
    task_env: dict[str, str],
    args: tuple[str, ...],
) -> None:
    """Reject mixed assignment and host arguments before any builds."""
    status, output = _run(task_env, "update", *args)
    assert status != 0
    assert "Invalid machine name" in output
    assert _commands(task_env) == []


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
@pytest.mark.parametrize("variable", ["CLI_ARGS", "ARGS"])
def test_assignment_cannot_override_host_arguments(
    task_env: dict[str, str],
    tmp_path: Path,
    task_name: str,
    variable: str,
) -> None:
    """Assignments must not inject shell code into Task's host arguments."""
    marker = tmp_path / "marker"
    status, output = _run(task_env, task_name, f"{variable}=$(touch {marker})")
    if variable == "CLI_ARGS":
        assert status != 0, output
        assert _commands(task_env) == []
    else:
        assert status == 0, output
    assert not marker.exists()


@pytest.mark.parametrize("args", [("CLI_ARGS=rosa",), ("rosa", "CLI_ARGS=unknown")])
def test_cli_args_assignment_cannot_bypass_selection(
    task_env: dict[str, str],
    args: tuple[str, ...],
) -> None:
    """Do not let a variable masquerade as a validated host selection."""
    status, output = _run(task_env, "update", *args)
    assert status != 0
    assert "CLI_ARGS assignment is not allowed" in output
    assert _commands(task_env) == []


def test_ambiguous_mixed_tasks_fail_safely(task_env: dict[str, str]) -> None:
    """A task name following an update is treated as a host and validated."""
    status, output = _run(task_env, "update", "rosa", "ping")
    assert status != 0
    assert "Unknown machine: ping" in output
    assert _commands(task_env) == []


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


@pytest.mark.parametrize("option", ["--taskfile", "--dir"])
def test_alternate_taskfile_is_not_rewritten(
    task_env: dict[str, str],
    tmp_path: Path,
    option: str,
) -> None:
    """A custom Taskfile retains ordinary multi-task semantics."""
    taskfile = tmp_path / "Taskfile.yml"
    taskfile.write_text(
        'version: "3"\ntasks:\n  update:\n    cmds: ["echo update-task"]\n  rosa:\n    cmds: ["echo rosa-task"]\n',
        encoding="utf-8",
    )
    value = str(taskfile if option == "--taskfile" else tmp_path)
    status, output = _run(task_env, option, value, "update", "rosa")
    assert status == 0, output
    assert "update-task" in output
    assert "rosa-task" in output
    assert _commands(task_env) == []
