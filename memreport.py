"""Where livescope's memory goes: a line in the journal for each feed, so the biggest one can be made smaller.

    sudo journalctl -u livescope | grep 'livescope: mem'

mark(name) after each feed starts logs how much the process grew while it started (most of it is reached within
minutes of a restart). Then every REPORT_S, one line per feed: an estimate of what each of its attributes holds,
largest first, and a total line comparing them with the process's memory (RSS). A big gap between the two means
the memory isn't in the feeds' data: memory that was freed but not handed back (many threads' malloc arenas), or
something a thread is holding while it works (indexing an hour of history, say).

Sizes are estimates: a big dict or list is measured on SAMPLE of its items and scaled up, so a report takes a few
milliseconds per feed, not a walk over millions of objects. Something two attributes share (airports.all and
by_id hold the same airports) is counted in both.
"""
import gc
import random
import sys
import threading
import time

FIRST_S, REPORT_S = 120, 600     # the first report once the feeds have had their first fetch
SAMPLE = 200
MIN_MB = 1.0          # attributes smaller than this are left out of the line
PARTS = {}            # name -> object, in the order they started
START = {"t": time.time(), "last": None}


def rss_mb():
    try:
        with open("/proc/self/status") as f:
            for line in f:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1]) / 1024
    except OSError:
        pass
    import resource
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return peak / (1 << 20) if sys.platform == "darwin" else peak / 1024


def say(msg):
    print(f"livescope: mem: {msg}", flush=True)


def deep(obj, seen, budget):
    """bytes held by obj and what it refers to (each object once), giving up past budget[0] objects"""
    stack, total = [obj], 0
    while stack and budget[0] > 0:
        o = stack.pop()
        if id(o) in seen or isinstance(o, (type, threading.Thread)) or callable(o) and not hasattr(o, "__dict__"):
            continue
        seen.add(id(o))
        budget[0] -= 1
        try:
            total += sys.getsizeof(o)
        except TypeError:
            continue
        if isinstance(o, dict):
            items = list(o.items())
            stack.extend(k for k, _ in items)
            stack.extend(v for _, v in items)
        elif isinstance(o, (list, tuple, set, frozenset)):
            stack.extend(list(o))
    return total                            # objects of our own classes are measured on their own (fields())


def size(value):
    """an estimate of what one attribute holds: a big container measured on a sample of its items"""
    for _ in range(3):                      # another thread may change it while we look
        try:
            if isinstance(value, dict) and len(value) > SAMPLE:
                items = list(value.items())
                pick = random.sample(items, SAMPLE)
                seen, budget = set(), [200000]
                part = sum(deep(k, seen, budget) + deep(v, seen, budget) for k, v in pick)
                return sys.getsizeof(value) + part * len(items) / SAMPLE, len(items)
            if isinstance(value, (list, set)) and len(value) > SAMPLE:
                items = list(value)
                part = sum(deep(x, set(), [20000]) for x in random.sample(items, SAMPLE))
                return sys.getsizeof(value) + part * len(items) / SAMPLE, len(items)
            n = len(value) if hasattr(value, "__len__") else None
            return deep(value, set(), [500000]), n
        except RuntimeError:                # "changed size during iteration"
            time.sleep(0.05)
    return 0, None


def ours(value):
    """an instance of one of livescope's own classes (not the standard library's)"""
    mod = getattr(type(value), "__module__", "") or ""
    return hasattr(value, "__dict__") and not isinstance(value, type) and mod.split(".")[0] not in sys.stdlib_module_names \
        and mod not in ("builtins", "scope.core")


def fields(obj, prefix, skip, depth=0):
    """(attribute path, value) for obj's data, going into the objects of our own classes it keeps (a feed's helpers),
    but not into another feed or anything already seen"""
    for attr, value in list(vars(obj).items()):
        if id(value) in skip or callable(value) or isinstance(value, (threading.Event, threading.Thread)) \
                or type(value).__name__ in ("lock", "RLock", "Condition"):
            continue
        if ours(value):
            if depth < 2:
                skip.add(id(value))
                yield from fields(value, f"{prefix}{attr}.", skip, depth + 1)
            continue
        yield prefix + attr, value


def report():
    total = 0.0
    for name, obj in PARTS.items():
        attrs = []
        skip = {id(o) for o in PARTS.values()}
        for attr, value in fields(obj, "", skip):
            b, n = size(value)
            total += b
            if b >= MIN_MB * (1 << 20):
                attrs.append((b, attr, n))
        attrs.sort(reverse=True)
        sub = sum(b for b, _, _ in attrs)
        say(f"{name} {sub / (1 << 20):.0f} MB: " + (", ".join(
            f"{a} {b / (1 << 20):.0f} MB" + (f" ({n} items)" if n is not None else "") for b, a, n in attrs) or "nothing over 1 MB"))
    gc_counts = gc.get_count()
    say(f"total: feeds ~{total / (1 << 20):.0f} MB, process {rss_mb():.0f} MB, {threading.active_count()} threads, "
        f"{sys.getallocatedblocks()} python blocks, gc {gc_counts}, up {(time.time() - START['t']) / 3600:.1f} h")


def mark(name, obj=None):
    """after a feed starts: how much the process grew meanwhile; obj is the feed to include in the reports"""
    now = rss_mb()
    last = START["last"] if START["last"] is not None else now
    say(f"{name} started: process {now:.0f} MB (+{now - last:.0f})")
    START["last"] = now
    if obj is not None:
        PARTS[name] = obj


def run():
    time.sleep(FIRST_S)
    while True:
        try:
            report()
        except Exception as e:  # noqa: BLE001 - a report must never take the site down
            say(f"report failed: {type(e).__name__}: {e}")
        time.sleep(REPORT_S)


def start():
    threading.Thread(target=run, name="livescope-memreport", daemon=True).start()
