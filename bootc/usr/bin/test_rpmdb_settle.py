#!/usr/bin/python3
"""Focused integration tests for rpmdb-settle."""

import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest


SCRIPT = pathlib.Path(__file__).with_name("rpmdb-settle")


class RpmdbSettleTest(unittest.TestCase):
    def test_replaces_wal_database_and_preserves_aliases_and_lock(self):
        with tempfile.TemporaryDirectory() as root:
            rpm_dir = pathlib.Path(root, "usr/share/rpm")
            rpm_dir.mkdir(parents=True)
            database = rpm_dir / "rpmdb.sqlite"
            conn = sqlite3.connect(database)
            reader = None
            try:
                conn.execute("PRAGMA journal_mode=WAL")
                conn.execute("CREATE TABLE packages (name TEXT)")
                conn.execute("INSERT INTO packages VALUES ('test-package')")
                conn.commit()
                reader = sqlite3.connect(database)
                reader.execute("BEGIN")
                reader.execute("SELECT name FROM packages").fetchone()
                conn.close()
                self.assertTrue((rpm_dir / "rpmdb.sqlite-wal").exists())

                lock = rpm_dir / ".rpm.lock"
                lock.touch()
                journal = rpm_dir / "rpmdb.sqlite-journal"
                journal.touch()
                alias_dir = pathlib.Path(root, "var/lib/rpm")
                alias_dir.mkdir(parents=True)
                os.symlink(database, alias_dir / "rpmdb.sqlite")
                original_inode = database.stat().st_ino
                environment = os.environ | {"RPMDB_SETTLE_ROOT": root}

                result = subprocess.run([sys.executable, str(SCRIPT)], env=environment, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotEqual(database.stat().st_ino, original_inode)
                self.assertTrue((alias_dir / "rpmdb.sqlite").is_symlink())
                self.assertTrue(lock.exists())
                self.assertFalse(journal.exists())
                self.assertFalse((rpm_dir / "rpmdb.sqlite-wal").exists())
            finally:
                conn.close()
                if reader is not None:
                    reader.close()

            with sqlite3.connect(database) as conn:
                self.assertEqual(conn.execute("SELECT name FROM packages").fetchone()[0], "test-package")

            before_check = database.stat()
            result = subprocess.run([sys.executable, str(SCRIPT), "--check-only"], env=environment, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            after_check = database.stat()
            self.assertEqual(after_check.st_ino, before_check.st_ino)
            self.assertEqual(after_check.st_mtime_ns, before_check.st_mtime_ns)
            self.assertTrue(lock.exists())

    def test_waits_for_posix_rpm_lock(self):
        with tempfile.TemporaryDirectory() as root:
            rpm_dir = pathlib.Path(root, "usr/share/rpm")
            rpm_dir.mkdir(parents=True)
            database = rpm_dir / "rpmdb.sqlite"
            with sqlite3.connect(database) as conn:
                conn.execute("CREATE TABLE packages (name TEXT)")

            holder = subprocess.Popen(
                [
                    sys.executable,
                    "-c",
                    "import fcntl, os, sys; "
                    "fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600); "
                    "fcntl.lockf(fd, fcntl.LOCK_EX); "
                    "sys.stdout.write('locked\\n'); sys.stdout.flush(); "
                    "sys.stdin.read(1)",
                    str(rpm_dir / ".rpm.lock"),
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                text=True,
            )
            try:
                self.assertEqual(holder.stdout.readline(), "locked\n")
                environment = os.environ | {"RPMDB_SETTLE_ROOT": root}
                settle = subprocess.Popen([sys.executable, str(SCRIPT)], env=environment)

                # A completed settle while the holder has not released its lock
                # means it did not participate in RPM's POSIX lock protocol.
                deadline = time.monotonic() + 1
                while settle.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertIsNone(settle.poll())

                holder.stdin.write("x")
                holder.stdin.flush()
                holder.wait(timeout=5)
                self.assertEqual(settle.wait(timeout=5), 0)
            finally:
                if holder.poll() is None:
                    holder.terminate()
                    holder.wait(timeout=5)
                holder.stdin.close()
                holder.stdout.close()


if __name__ == "__main__":
    unittest.main()
