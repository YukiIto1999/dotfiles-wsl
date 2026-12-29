"""One snapshot. PSI describes the tasks that waited, not who caused the wait."""
import re
import sys
from pathlib import Path


def read(path):
    try:
        return path.read_text(encoding="ascii")
    except (OSError, UnicodeError):
        return ""


def pressure(text, kind):
    for line in text.splitlines():
        fields = line.split()
        if fields[:1] == [kind]:
            for field in fields[1:]:
                if re.fullmatch(r"avg60=[0-9]{1,3}(?:\.[0-9]{1,2})?", field):
                    value = float(field[6:])
                    if value <= 100:
                        return value
    return None


def counter(text, name, suffix=""):
    match = re.search(rf"^{name}\s+([0-9]{{1,20}}){suffix}$", text, re.MULTILINE)
    return int(match[1]) if match else None


def mib(value, *, unit=1):
    return "unknown" if value is None else str(value * unit // 2**20)


def usage(group, resource):
    current = read(group / f"{resource}.current").strip()
    limit = read(group / f"{resource}.max").strip()
    used = mib(int(current)) if current.isdecimal() else "unknown"
    maximum = mib(int(limit)) if limit.isdecimal() else "max" if limit == "max" else "unknown"
    return f"{used}/{maximum} MiB"


def report(name, root, *, host=False):
    def psi(resource):
        return read(root / "pressure" / resource if host else root / f"{resource}.pressure")

    cpu = psi("cpu")
    some = pressure(cpu, "some")
    memory = pressure(psi("memory"), "full")
    io = pressure(psi("io"), "full")

    def percent(value):
        return "unknown" if value is None else f"{value:.2f}%"

    wait = f"CPU some {percent(some)}"
    if host:
        # Host CPU full is undefined. MemAvailable includes reclaimable pages.
        info = read(root / "meminfo")
        available = counter(info, "MemAvailable:", r" kB")
        total = counter(info, "SwapTotal:", r" kB")
        free = counter(info, "SwapFree:", r" kB")
        used = total - free if None not in (total, free) and total >= free else None
        size = f"available {mib(available, unit=1024)} MiB"
        swap = f"{mib(used, unit=1024)}/{mib(total, unit=1024)} MiB"
        kills = counter(read(root / "vmstat"), "oom_kill")
    else:
        wait += f" full {percent(pressure(cpu, 'full'))}"
        size = f"memory {usage(root, 'memory')}"
        swap = usage(root, "memory.swap")
        kills = counter(read(root / "memory.events"), "oom_kill")

    wait += f", memory full {percent(memory)}, I/O full {percent(io)}"
    counts = f"{size}, swap {swap}, oom_kill cumulative {kills if kills is not None else 'unknown'}"
    actions = []
    if memory is not None and memory >= 10:
        actions.append("inspect memory with systemd-cgtop -m")
    if io is not None and io >= 10:
        actions.append("inspect I/O with systemd-cgtop -i")
    if "unknown" in wait or "unknown" in counts:
        actions.append(f"check counters under {root}")
    print(f"{'WARN' if actions else 'INFO'}  {name} PSI avg60: {wait}\n      {counts}")
    if actions:
        print("      -> " + "; ".join(actions))


if __name__ == "__main__":
    agents, support = sys.argv[1:]
    groups = Path("/sys/fs/cgroup/user.slice")
    report("WSL", Path("/proc"), host=True)
    report("user.slice", groups)
    if agents:
        report("agents.slice", Path("/sys/fs/cgroup" + agents))
    else:
        print("WARN  agents.slice unknown\n      -> check systemctl --user status agents.slice")
    report(support, groups / support)
