"""Read-only macOS counters for the release check. CPU energy excludes display and battery losses."""

from contextlib import closing
import ctypes as c
import os
import select
import statistics


class _Usage(c.Structure):
    # Darwin sys/resource.h, rusage_info_v6. V6 fixes the layout and size.
    # Reserve the full trailing space even on SDKs with fewer named counters.
    _fields_ = [("uuid", c.c_uint8 * 16)] + [(name, c.c_uint64) for name in """
        user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size
        resident_size phys_footprint proc_start_abstime proc_exit_abstime
        child_user_time child_system_time child_pkg_idle_wkups child_interrupt_wkups
        child_pageins child_elapsed_abstime diskio_bytesread diskio_byteswritten
        qos_default qos_maintenance qos_background qos_utility qos_legacy
        qos_user_initiated qos_user_interactive billed_system_time serviced_system_time
        logical_writes lifetime_max_phys_footprint instructions cycles billed_energy
        serviced_energy interval_max_phys_footprint runnable_time flags user_ptime
        system_ptime pinstructions pcycles energy_nj
    """.split()] + [("unused", c.c_uint64 * 15)]


class _Timebase(c.Structure):
    _fields_ = [("numer", c.c_uint32), ("denom", c.c_uint32)]


_lib = c.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
_lib.proc_pid_rusage.argtypes = [c.c_int, c.c_int, c.POINTER(_Usage)]
_lib.proc_pidpath.argtypes = [c.c_int, c.c_void_p, c.c_uint32]
_lib.proc_listchildpids.argtypes = [c.c_int, c.c_void_p, c.c_int]
_lib.mach_absolute_time.restype = _lib.mach_continuous_time.restype = c.c_uint64
_base = _Timebase()
if _lib.mach_timebase_info(c.byref(_base)) or not _base.numer or not _base.denom:
    raise RuntimeError("mach_timebase_info failed")
_TICK = _base.numer / _base.denom / 1e9
_COUNTERS = ("user_time", "system_time", "child_user_time", "child_system_time",
             "energy_nj", "interrupt_wkups", "pkg_idle_wkups", "logical_writes",
             "diskio_bytesread", "diskio_byteswritten")


def path_for(pid):
    buf = c.create_string_buffer(4096)
    if _lib.proc_pidpath(pid, buf, len(buf)) <= 0:
        raise RuntimeError(f"Cannot read path of PID {pid}: {os.strerror(c.get_errno())}")
    return os.fsdecode(buf.value)


def children(pid):
    """Direct child PIDs only. Never inspect command lines or environments."""
    buf = (c.c_int * 1024)()
    count = _lib.proc_listchildpids(pid, buf, c.sizeof(buf))
    if not 0 <= count < len(buf):
        raise RuntimeError(f"Incomplete direct children for PID {pid}")
    return buf[:count]


def _read(pid, previous):
    row = _Usage()
    if _lib.proc_pid_rusage(pid, 6, c.byref(row)) != 0:
        raise RuntimeError(f"Cannot read rusage v6 of PID {pid}: {os.strerror(c.get_errno())}")
    if not row.proc_start_abstime or row.proc_exit_abstime or not row.resident_size or not row.phys_footprint:
        raise RuntimeError(f"Missing live process metrics for PID {pid}")
    if previous is not None:
        if (row.proc_start_abstime != previous.proc_start_abstime or
                bytes(row.uuid) != bytes(previous.uuid)):
            raise RuntimeError(f"PID {pid} changed during measurement")
        for name in _COUNTERS:
            if getattr(row, name) < getattr(previous, name):
                raise RuntimeError(f"PID {pid} counter reset: {name}")
    return row


def _summary(pid, rows, elapsed, forks):
    # Zero delta is valid for an idle process. No energy measured even at
    # startup means this host did not provide usable CPU energy telemetry.
    if rows[-1].energy_nj == 0:
        raise RuntimeError(f"Missing CPU energy counter for PID {pid}")

    def delta(name):
        return getattr(rows[-1], name) - getattr(rows[0], name)

    rss = [r.resident_size for r in rows]
    footprint = [r.phys_footprint for r in rows]
    pct = 100 * _TICK / elapsed
    return {
        "pid": pid, "seconds": elapsed, "samples": len(rows),
        "rss_growth_bytes": max(0, statistics.median(rss[-10:]) - statistics.median(rss[:10])),
        "footprint_growth_bytes": max(0, statistics.median(footprint[-10:]) - statistics.median(footprint[:10])),
        "write_intervals": sum(a.logical_writes < b.logical_writes for a, b in zip(rows, rows[1:])),
        "cpu_pct": (delta("user_time") + delta("system_time")) * pct,
        # Darwin bills reaped children separately. The resident CLI is sampled directly.
        "child_cpu_pct": (delta("child_user_time") + delta("child_system_time")) * pct,
        "power_mw": delta("energy_nj") / (1e6 * elapsed),
        "wakeups_per_sec": delta("interrupt_wkups") / elapsed,
        "idle_wakeups_per_sec": delta("pkg_idle_wkups") / elapsed,
        "logical_write_bytes": delta("logical_writes"),
        "disk_read_bytes": delta("diskio_bytesread"),
        "disk_write_bytes": delta("diskio_byteswritten"),
        "rss_median_bytes": statistics.median(rss), "rss_peak_bytes": max(rss),
        "footprint_median_bytes": statistics.median(footprint), "footprint_peak_bytes": max(footprint),
        # A burst may be coalesced by kqueue. Count events, not inferred exact process totals.
        "fork_count": forks, "forks_per_sec": forks / elapsed,
    }


def sample(pids, seconds=65):
    """Sample one live candidate group at 1 Hz. Any discontinuity invalidates the entire run."""
    pids = dict(pids)
    if (set(pids) != {"app", "codex", "helper"} or
            any(type(pid) is not int or not 0 < pid < 2**31 for pid in pids.values()) or
            len(set(pids.values())) != 3 or type(seconds) is not int or seconds < 1):
        raise RuntimeError("Expected three distinct process IDs and a positive whole-second interval")
    rows = {role: [] for role in pids}
    forks = dict.fromkeys(pids.values(), 0)
    watch = select.KQ_NOTE_EXIT | select.KQ_NOTE_EXEC | select.KQ_NOTE_FORK
    changes = [select.kevent(pid, filter=select.KQ_FILTER_PROC,
                             flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR, fflags=watch)
               for pid in pids.values()]

    with closing(select.kqueue()) as queue:
        def collect(timeout, registrations=None):
            try:
                events = queue.control(registrations, len(pids), timeout)
            except OSError as exc:
                raise RuntimeError(f"Cannot monitor release processes: {exc}") from exc
            for event in events:
                if (event.flags & (select.KQ_EV_ERROR | select.KQ_EV_EOF) or
                        event.fflags & (select.KQ_NOTE_EXIT | select.KQ_NOTE_EXEC)):
                    raise RuntimeError(f"PID {event.ident} exited, exec'd or lost its monitor")
                if event.fflags & select.KQ_NOTE_FORK:
                    forks[event.ident] += 1

        collect(0, changes)
        start = _lib.mach_absolute_time()
        continuous = _lib.mach_continuous_time()
        for index in range(seconds + 1):
            elapsed = (_lib.mach_absolute_time() - start) * _TICK
            while elapsed < index:
                collect(index - elapsed)
                elapsed = (_lib.mach_absolute_time() - start) * _TICK
            # The absolute clock pauses during sleep. A large missed deadline also
            # invalidates the test if the host continued running while the sampler stalled.
            wall = (_lib.mach_continuous_time() - continuous) * _TICK
            if abs(wall - elapsed) > 0.05 or elapsed - index > 0.5:
                raise RuntimeError("Host slept or release sampling was interrupted")
            if pids["codex"] not in children(pids["app"]):
                raise RuntimeError("Codex is no longer a direct child of the candidate app")
            for role, pid in pids.items():
                history = rows[role]
                history.append(_read(pid, history[-1] if history else None))
        collect(0)

    return {role: _summary(pid, rows[role], elapsed, forks[pid]) for role, pid in pids.items()}
