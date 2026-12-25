"""Run the repository's end-to-end suite, tools/e2e.py, on the Rattle program, or on the Blood one.

  python3 -I e2e.py PROGRAM HOOKS_PROGRAM [--control]

Nothing in the suite changes but the two programs. Two of its checks can't hold: there is no panic hook,
because the Rattle program is proved never to panic, and Blood's has no such line. Those must fail, and every other check must pass.
--control runs the suite on the Zig programs of tools/build.sh, which must pass all of it.
"""
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
NO_PANIC = {"a failed safety check prints the panic line and exits 0", "golden match end to end: state-internal-panic"}


def main():
    arguments = [a for a in sys.argv[1:] if a != "--control"]
    control = "--control" in sys.argv
    sys.argv = sys.argv[:1]
    spec = importlib.util.spec_from_file_location("suite", os.path.join(ROOT, "tools", "e2e.py"))
    suite = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(suite)
    if not control:
        suite.RELEASE, suite.HOOKS = map(os.path.abspath, arguments)
    try:
        suite.main()
    except SystemExit as end:
        if end.code not in (0, 1, None):
            raise
    failed = {failure.split(": ")[0] if not failure.startswith("golden match") else ": ".join(failure.split(": ")[:2])
              for failure in suite.failures}
    expected = set() if control else NO_PANIC
    print(f"{suite.count} checks, {len(suite.failures)} failed; expected to fail: {len(expected)}")
    good = failed == expected and suite.count > 200
    print("as expected" if good else f"NOT AS EXPECTED: {sorted(failed ^ expected)}")
    sys.exit(not good)


if __name__ == "__main__":
    main()
