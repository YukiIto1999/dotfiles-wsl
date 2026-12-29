import io
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import pressure


class PressureTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def snapshot(self, **options):
        with redirect_stdout(io.StringIO()) as out:
            pressure.report("sample", self.root, **options)
        return out.getvalue()

    def test_io_stalls_despite_low_memory_pressure(self):
        for resource, value in (("cpu", "5.70"), ("memory", "0.83"), ("io", "42.05")):
            (self.root / f"{resource}.pressure").write_text(
                f"some avg60=64.00\nfull avg10=0.00 avg60={value} avg300=0.00\n"
            )
        for key, value in (("memory.current", 2**30), ("memory.max", "max"),
                           ("memory.swap.current", 2**29), ("memory.swap.max", 2**30),
                           ("memory.events", "oom 2\noom_kill 1\noom_group_kill 0\n")):
            (self.root / key).write_text(str(value))
        result = self.snapshot()
        self.assertIn("WARN", result)
        self.assertIn("CPU some 64.00% full 5.70%", result)
        self.assertIn("memory full 0.83%, I/O full 42.05%", result)
        self.assertIn("inspect I/O", result)
        self.assertNotIn("inspect memory", result)
        self.assertIn("memory 1024/max MiB, swap 512/1024 MiB, oom_kill cumulative 1", result)

        (self.root / "io.pressure").write_text("full avg60=0.00\n")
        self.assertNotIn("WARN", self.snapshot())  # Historical kills and CPU some alone are not incidents.
        (self.root / "memory.pressure").write_text("full avg60=10.00\n")
        self.assertIn("inspect memory", self.snapshot())

    def test_unknown_is_not_zero_or_unlimited(self):
        (self.root / "memory.pressure").write_text("some avg60=1.23\nfull avg60=nan\n")
        result = self.snapshot()
        self.assertIn("WARN", result)
        self.assertIn("memory full unknown, I/O full unknown", result)
        self.assertIn("swap unknown/unknown MiB, oom_kill cumulative unknown", result)
        self.assertNotIn("0.00%", result)

    def test_host_swap_and_cpu_some(self):
        (self.root / "pressure").mkdir()
        (self.root / "pressure/cpu").write_text("some avg60=11.11\nfull avg60=0.00\n")
        (self.root / "meminfo").write_text("MemAvailable: 2048 kB\nSwapTotal: 4096 kB\nSwapFree: 1024 kB\n")
        (self.root / "vmstat").write_text("oom_kill 0\n")
        host = self.snapshot(host=True)
        self.assertIn("CPU some 11.11%, memory full unknown", host)
        self.assertIn("available 2 MiB, swap 3/4 MiB, oom_kill cumulative 0", host)
