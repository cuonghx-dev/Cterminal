#!/usr/bin/env python3
"""
Archived tabs: hidden from the tab list, their terminals keep running, and they can be
reopened (unarchived) or closed.

Usage:
    CTER_TAG=<tag> python3 tests/test_archive_tab.py

Requirements:
    - cter must be running with the socket controller in `full` mode (a tagged build)
"""

import os
import random
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cter import cter, cterError

EXIT_TIMEOUT_S = 15.0


def marker_running(marker: str) -> bool:
    return subprocess.run(["pgrep", "-f", marker], capture_output=True).returncode == 0


def wait_for(predicate, timeout: float) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.1)
    return predicate()


def visible_ids(client: cter) -> list:
    return [t[1] for t in client.list_tabs()]


def archived_ids(client: cter) -> list:
    return [t[1] for t in client.list_archived_tabs()]


def new_tab_with_marker(client: cter):
    tab_id = client.new_tab()
    time.sleep(0.5)
    surface_id = client.list_surfaces(tab_id)[0][1]
    marker = f"sleep {random.randint(800000, 899999)}"
    client.send_surface(surface_id, marker + "\n")
    if not wait_for(lambda: marker_running(marker), 5.0):
        raise cterError(f"'{marker}' never started")
    return tab_id, surface_id, marker


def test_archive_keeps_running_and_unarchive_selects(client: cter) -> None:
    tab_id, _, marker = new_tab_with_marker(client)

    client.archive_tab(tab_id)
    time.sleep(0.3)
    assert tab_id not in visible_ids(client), "archived tab still in list_tabs"
    assert archived_ids(client)[:1] == [tab_id], "archived tab not first in list_archived_tabs"
    assert client.current_tab() != tab_id, "archived tab is still selected"
    time.sleep(1.0)
    assert marker_running(marker), "archiving ended the tab's process"

    client.unarchive_tab(tab_id)
    time.sleep(0.3)
    assert tab_id in visible_ids(client), "unarchived tab missing from list_tabs"
    assert tab_id not in archived_ids(client), "unarchived tab still archived"
    assert client.current_tab() == tab_id, "unarchived tab not selected"
    assert marker_running(marker), "unarchiving ended the tab's process"

    client.close_tab(tab_id)
    if not wait_for(lambda: not marker_running(marker), EXIT_TIMEOUT_S):
        raise AssertionError("process still running after close_tab")


def test_close_archived_tab_kills_processes(client: cter) -> None:
    tab_id, _, marker = new_tab_with_marker(client)
    client.archive_tab(tab_id)
    time.sleep(0.3)

    client.close_tab(tab_id)
    assert tab_id not in archived_ids(client), "closed tab still archived"
    if not wait_for(lambda: not marker_running(marker), EXIT_TIMEOUT_S):
        raise AssertionError("archived tab's process still running after close_tab")


def test_shell_exit_removes_archived_tab(client: cter) -> None:
    tab_id = client.new_tab()
    time.sleep(0.5)
    surface_id = client.list_surfaces(tab_id)[0][1]
    # The shell exits on its own after the tab is archived.
    client.send_surface(surface_id, "sleep 1; exit\n")
    client.archive_tab(tab_id)
    if not wait_for(lambda: tab_id not in archived_ids(client), 10.0):
        raise AssertionError("archived tab not removed after its shell exited")
    assert tab_id not in visible_ids(client), "exited tab reappeared in list_tabs"


def test_select_tab_unarchives(client: cter) -> None:
    tab_id = client.new_tab()
    time.sleep(0.3)
    client.archive_tab()
    time.sleep(0.3)
    assert tab_id in archived_ids(client), "archive_tab without args did not archive the current tab"

    client.select_tab(tab_id)
    time.sleep(0.3)
    assert tab_id in visible_ids(client), "select_tab did not unarchive"
    assert client.current_tab() == tab_id, "select_tab did not select the unarchived tab"
    client.close_tab(tab_id)


def run_tests() -> int:
    tests = [
        test_archive_keeps_running_and_unarchive_selects,
        test_close_archived_tab_kills_processes,
        test_shell_exit_removes_archived_tab,
        test_select_tab_unarchives,
    ]
    failures = 0
    with cter() as client:
        for test in tests:
            try:
                test(client)
                print(f"  {test.__name__}: PASS")
            except (AssertionError, cterError) as e:
                failures += 1
                print(f"  {test.__name__}: FAIL - {e}")
    print(f"\nPassed: {len(tests) - failures}/{len(tests)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(run_tests())
